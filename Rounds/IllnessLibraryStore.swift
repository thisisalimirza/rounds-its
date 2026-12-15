//
//  IllnessLibraryStore.swift
//  Rounds
//
//  Makes Illness Scripts feel instant. The browsable catalog and every script
//  the user has opened are cached locally on device (persisted to disk), so
//  reopening a script is immediate with no network. Only the first time a
//  condition is needed anywhere does it hit the server (which itself serves
//  from the global shared cache when possible).
//

import Foundation
import Observation
import Supabase

/// Deterministic normalization that mirrors the edge function's key, so a
/// locally-cached script matches what the server stored.
enum IllnessKey {
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let mapped = String(folded.map { ch -> Character in
            if ch == " " { return " " }
            if ch.isASCII && (ch.isLetter || ch.isNumber) { return ch }
            return " "
        })
        return mapped.split(separator: " ").joined(separator: " ")
    }
}

@MainActor
@Observable
final class IllnessLibraryStore {
    static let shared = IllnessLibraryStore()

    /// The global browsable library (summaries), most-missed first.
    private(set) var catalog: [IllnessScriptSummary] = []
    private(set) var isRefreshingCatalog = false
    private(set) var isSyncing = false

    /// Full scripts cached by normalized key (input key and canonical key both).
    private var scripts: [String: IllnessScript] = [:]

    /// Conditions the user manually saved to "My Illness Scripts" (display names,
    /// most recently added first). Missed conditions are added automatically at
    /// the view layer; these are the deliberate saves.
    private(set) var savedConditions: [String] = []

    private let cursorKey = "illnessLibrary.syncCursor"
    private let syncAtKey = "illnessLibrary.lastSyncAt"
    private var savedURL: URL { dir.appendingPathComponent("saved.json") }
    private var aliasesURL: URL { dir.appendingPathComponent("aliases.json") }

    /// `illness_aliases`: normalized alias key → condition key, the same map
    /// the web's library search uses ("mi" → "myocardial infarction").
    private(set) var aliases: [String: String] = [:]

    /// Lowercased search text per condition key, built on first search and
    /// dropped whenever a script or the catalog changes.
    private var searchTextCache: [String: String] = [:]

    private let dir: URL
    private let catalogURL: URL
    private let scriptsURL: URL

    private init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        dir = base.appendingPathComponent("IllnessLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        catalogURL = dir.appendingPathComponent("catalog.json")
        scriptsURL = dir.appendingPathComponent("scripts.json")
        load()
    }

    var count: Int { catalog.count }

    // MARK: - My Illness Scripts (manual saves)

    func isSaved(_ condition: String) -> Bool {
        let k = IllnessKey.normalize(condition)
        return savedConditions.contains { IllnessKey.normalize($0) == k }
    }

    func addToMyScripts(_ condition: String) {
        let name = condition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isSaved(name) else { return }
        savedConditions.insert(name, at: 0)
        persistSaved()
    }

    func removeFromMyScripts(_ condition: String) {
        let k = IllnessKey.normalize(condition)
        savedConditions.removeAll { IllnessKey.normalize($0) == k }
        persistSaved()
    }

    /// Fetch the latest global catalog (cheap select) and the alias map.
    /// Falls back to the cache on failure. The whole A–Z list, as on the web
    /// (`getAllIllnessScripts`); 300 rows used to cut it short.
    func refreshCatalog() async {
        if isRefreshingCatalog { return }
        isRefreshingCatalog = true
        defer { isRefreshingCatalog = false }
        do {
            let fresh = try await AccountManager.shared.fetchIllnessLibrary(limit: 5000)
            catalog = fresh
            searchTextCache = [:]
            persistCatalog()
        } catch {
            print("⚠️ refreshCatalog: \(error.localizedDescription)")
        }
        await refreshAliases()
    }

    private struct AliasRow: Decodable, Sendable {
        let alias_key: String
        let condition_key: String
    }

    /// Mirrors the web's `getIllnessAliases`. Best effort: no aliases just
    /// means name-only matching for abbreviations.
    private func refreshAliases() async {
        do {
            let rows: [AliasRow] = try await AccountManager.shared.supabase
                .from("illness_aliases")
                .select("alias_key, condition_key")
                .limit(20000)
                .execute()
                .value
            var map: [String: String] = [:]
            for row in rows {
                let alias = row.alias_key.trimmingCharacters(in: .whitespaces)
                let key = row.condition_key.trimmingCharacters(in: .whitespaces)
                if !alias.isEmpty && !key.isEmpty { map[alias] = key }
            }
            aliases = map
            if let data = try? JSONEncoder().encode(map) { try? data.write(to: aliasesURL) }
        } catch {
            print("⚠️ refreshAliases: \(error.localizedDescription)")
        }
    }

    /// The full script for a catalog row, if it's on the device.
    func cachedScript(for summary: IllnessScriptSummary) -> IllnessScript? {
        scripts[summary.conditionKey] ?? scripts[IllnessKey.normalize(summary.condition)]
    }

    /// Every searchable field of a row, lowercased: the web's
    /// `illnessScriptSearchText`. Uses the full script when it's on the device
    /// (it is once the background sync has run) and the summary otherwise.
    func searchText(for summary: IllnessScriptSummary) -> String {
        if let hit = searchTextCache[summary.conditionKey] { return hit }
        let text = IllnessScriptSearch.searchText(summary: summary, script: cachedScript(for: summary))
        searchTextCache[summary.conditionKey] = text
        return text
    }

    /// A locally-cached script for a condition, if we already have it (instant).
    func cachedScript(for condition: String) -> IllnessScript? {
        scripts[IllnessKey.normalize(condition)]
    }

    /// Incrementally mirror the global library onto the device so ANY script
    /// opens instantly and search can read every field. Downloads only
    /// current-schema scripts updated since the last sync (first run pulls
    /// everything, paginated). Free for everyone, as on the web; throttled.
    func syncFullLibrary(force: Bool = false) async {
        guard !isSyncing else { return }
        let lastAt = (UserDefaults.standard.object(forKey: syncAtKey) as? Date) ?? .distantPast
        if !force && Date().timeIntervalSince(lastAt) < 1800 { return }   // ≤ every 30 min

        isSyncing = true
        defer { isSyncing = false }

        var cursor = UserDefaults.standard.string(forKey: cursorKey)
        let pageSize = 200
        do {
            while true {
                let batch = try await AccountManager.shared.fetchFullIllnessScripts(since: cursor, limit: pageSize)
                if batch.isEmpty { break }
                for full in batch {
                    scripts[full.conditionKey] = full.script
                    if let i = catalog.firstIndex(where: { $0.conditionKey == full.conditionKey }) {
                        catalog[i] = IllnessScriptSummary(condition: full.condition, conditionKey: full.conditionKey,
                                                          system: full.system, oneLiner: full.definition,
                                                          missCount: catalog[i].missCount)
                    } else {
                        catalog.append(full.summary)
                    }
                    cursor = full.updatedAt
                }
                searchTextCache = [:]
                persistScripts(); persistCatalog()
                if let cursor { UserDefaults.standard.set(cursor, forKey: cursorKey) }
                if batch.count < pageSize { break }
            }
            UserDefaults.standard.set(Date(), forKey: syncAtKey)
        } catch {
            print("⚠️ syncFullLibrary: \(error.localizedDescription)")
        }
    }

    /// Get a script — instant from local cache, otherwise fetch (server resolves
    /// aliases/typos + global cache), then cache locally under input + canonical.
    func script(for condition: String, reason: String = "review") async throws -> IllnessScript {
        let inputKey = IllnessKey.normalize(condition)
        if let cached = scripts[inputKey] { return cached }

        // A background download: it keeps going if the player leaves the
        // app, and lands in the cache (opening offline next time) either way.
        // The downloader saves it (remember) before handing it back.
        return try await IllnessScriptDownloader.shared.fetch(condition: condition, reason: reason)
    }

    /// Saves a downloaded script under the name asked for and its canonical
    /// name, and adds it to the library list if it's new.
    func remember(_ fetched: IllnessScript, requestedAs condition: String) {
        let inputKey = IllnessKey.normalize(condition)
        let canonicalKey = IllnessKey.normalize(fetched.condition)

        scripts[inputKey] = fetched
        scripts[canonicalKey] = fetched
        searchTextCache = [:]
        persistScripts()

        // Reflect newly-generated conditions in the catalog immediately.
        if !catalog.contains(where: { $0.conditionKey == canonicalKey }) {
            catalog.insert(IllnessScriptSummary(condition: fetched.condition, conditionKey: canonicalKey,
                                                system: fetched.system, oneLiner: fetched.definition, missCount: 0),
                           at: 0)
            persistCatalog()
        }
    }

    // MARK: - Persistence

    private func persistCatalog() {
        if let data = try? JSONEncoder().encode(catalog) { try? data.write(to: catalogURL) }
    }
    private func persistScripts() {
        if let data = try? JSONEncoder().encode(scripts) { try? data.write(to: scriptsURL) }
    }
    private func persistSaved() {
        if let data = try? JSONEncoder().encode(savedConditions) { try? data.write(to: savedURL) }
    }
    private func load() {
        if let d = try? Data(contentsOf: catalogURL),
           let c = try? JSONDecoder().decode([IllnessScriptSummary].self, from: d) { catalog = c }
        if let d = try? Data(contentsOf: scriptsURL),
           let s = try? JSONDecoder().decode([String: IllnessScript].self, from: d) { scripts = s }
        if let d = try? Data(contentsOf: savedURL),
           let s = try? JSONDecoder().decode([String].self, from: d) { savedConditions = s }
        if let d = try? Data(contentsOf: aliasesURL),
           let a = try? JSONDecoder().decode([String: String].self, from: d) { aliases = a }
    }
}

// MARK: - Search (a port of the web's lib/illness-script-search.ts)

/// The same rules as the web library, so a search finds the same scripts on
/// both apps: every typed word must appear somewhere in the script (name,
/// specialty, one-liner, predisposing, presentation, pathophysiology,
/// diagnostics, management or pivots), and a known name or alias is always a
/// hit even when the words don't line up ("MI" → Myocardial infarction).
enum IllnessScriptSearch {
    static func tokens(_ query: String) -> [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// `illnessScriptSearchText`.
    static func searchText(summary: IllnessScriptSummary, script: IllnessScript?) -> String {
        var parts: [String] = [summary.condition, summary.conditionKey, summary.system ?? "", summary.oneLiner ?? ""]
        if let s = script {
            parts += [s.condition, s.system, s.definition]
            parts += s.predisposing + s.presentation + s.pathophysiology + s.diagnostics + s.management
            parts += s.pivots.flatMap { [$0.condition, $0.distinguisher] }
        }
        return parts
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
            .lowercased()
    }

    /// `filterIllnessScripts`: every token appears in the search text.
    static func matches(_ text: String, tokens: [String]) -> Bool {
        tokens.allSatisfy { text.contains($0) }
    }

    /// `scriptNamedByQuery`: the row whose name or key is the query, or whose
    /// known alias is. Partial word hits don't count here.
    static func named(_ query: String, in catalog: [IllnessScriptSummary], aliases: [String: String]) -> IllnessScriptSummary? {
        let key = IllnessKey.normalize(query)
        guard !key.isEmpty else { return nil }
        func same(_ s: IllnessScriptSummary, _ k: String) -> Bool {
            s.conditionKey == k || IllnessKey.normalize(s.conditionKey) == k || IllnessKey.normalize(s.condition) == k
        }
        if let hit = catalog.first(where: { same($0, key) }) { return hit }
        guard let target = aliases[key] else { return nil }
        let targetKey = IllnessKey.normalize(target)
        return catalog.first { $0.conditionKey == target || same($0, targetKey) }
    }

    /// `findMatchSnippet`: a short piece of the script around the first word
    /// of the query, so a result shows why it matched.
    static func snippet(_ script: IllnessScript?, query: String) -> String? {
        guard let script, let token = tokens(query).first else { return nil }
        let chunks: [String] = [script.definition]
            + script.predisposing + script.presentation + script.pathophysiology
            + script.diagnostics + script.management
            + script.pivots.map { "\($0.condition): \($0.distinguisher)" }
        for chunk in chunks where !chunk.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let range = chunk.range(of: token, options: .caseInsensitive) else { continue }
            let start = chunk.index(range.lowerBound, offsetBy: -40, limitedBy: chunk.startIndex) ?? chunk.startIndex
            let end = chunk.index(range.upperBound, offsetBy: 48, limitedBy: chunk.endIndex) ?? chunk.endIndex
            var out = String(chunk[start..<end]).trimmingCharacters(in: .whitespaces)
            if start > chunk.startIndex { out = "…" + out }
            if end < chunk.endIndex { out += "…" }
            return out
        }
        return nil
    }
}

/// Played / missed per condition, from this player's own case history: the
/// web's `getScriptStatus`. Any win counts as played.
enum IllnessScriptStatus {
    case played, missed

    static func key(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).joined(separator: " ")
    }

    static func map(from plays: [(diagnosis: String, won: Bool)]) -> [String: IllnessScriptStatus] {
        var out: [String: IllnessScriptStatus] = [:]
        for play in plays {
            let k = key(play.diagnosis)
            if play.won || out[k] == .played { out[k] = .played } else { out[k] = .missed }
        }
        return out
    }
}
