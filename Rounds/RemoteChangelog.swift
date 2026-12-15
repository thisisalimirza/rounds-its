//
//  RemoteChangelog.swift
//  Rounds
//
//  What's New written in the web admin (Admin → What's New), read from
//  `public.changelog_entries`, the same rows as getrounds.app/whats-new.
//  Behind `app_config.enable_ios_remote_whats_new` (off by default).
//
//  Order of trust: the server, then the last server copy on disk, then the
//  notes compiled into the app (`AppChangelog`).
//
//  Each published row is one feature on the sheet. The sheet shows the newest
//  version that is not newer than this app, with every row for that version.
//  Notes written ahead of a release stay hidden until the phone has it.
//
//  Server contract: rounds-web/docs/server-driven.md (`changelog_entries`).
//  anon and authenticated can select rows whose `published_at` is set.
//

import Foundation
import Supabase

nonisolated struct RemoteChangelogEntry: Codable, Equatable, Sendable {
    let version: String
    let title: String
    let body: String
    let publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case version, title, body
        case publishedAt = "published_at"
    }
}

@MainActor
final class RemoteChangelog {
    static let shared = RemoteChangelog()

    /// How long launch waits for the server before using the disk copy.
    private let timeout: Duration = .seconds(4)

    private let cacheURL: URL = {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory,
                                                 in: .userDomainMask,
                                                 appropriateFor: nil,
                                                 create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("whats_new_remote.v1.json")
    }()

    private init() {}

    /// The server's notes for this app version, or the disk copy when the
    /// server can't be reached. Nil means use the compiled notes.
    func latest(appVersion: String) async -> WhatsNewData? {
        if let fresh = await fetchWithTimeout() {
            // A successful read replaces the copy, even when it is empty, so
            // a note unpublished on the web disappears from phones too.
            if let data = try? JSONEncoder().encode(fresh) {
                try? data.write(to: cacheURL, options: [.atomic])
            }
            return Self.notes(from: fresh, appVersion: appVersion)
        }
        return Self.notes(from: cached(), appVersion: appVersion)
    }

    private func cached() -> [RemoteChangelogEntry] {
        guard let data = try? Data(contentsOf: cacheURL) else { return [] }
        return (try? JSONDecoder().decode([RemoteChangelogEntry].self, from: data)) ?? []
    }

    private func fetchWithTimeout() async -> [RemoteChangelogEntry]? {
        let timeout = self.timeout
        return await withTaskGroup(of: [RemoteChangelogEntry]?.self) { group in
            group.addTask { await self.fetch() }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func fetch() async -> [RemoteChangelogEntry]? {
        do {
            return try await AccountManager.shared.supabase
                .from("changelog_entries")
                .select("version,title,body,published_at")
                .not("published_at", operator: .is, value: "null")
                .order("published_at", ascending: false)
                .limit(40)
                .execute()
                .value
        } catch {
            print("⚠️ What's New refresh failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Pure rules (tested in RemoteChangelogTests)

    /// Icons for the rows, in turn. The admin has no icon field.
    nonisolated static let icons = ["sparkles", "star.fill", "bolt.fill", "wand.and.stars", "checkmark.seal.fill"]

    /// The newest version not newer than `appVersion`, with all of its rows in
    /// the order they were published. Rows with no version or title are
    /// skipped. Nil when nothing qualifies.
    nonisolated static func notes(from entries: [RemoteChangelogEntry], appVersion: String) -> WhatsNewData? {
        let usable = entries.filter {
            !$0.version.trimmingCharacters(in: .whitespaces).isEmpty
                && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !WhatsNewManager.compareVersions(appVersion, isLessThan: $0.version)
        }
        guard let newest = usable.max(by: { WhatsNewManager.compareVersions($0.version, isLessThan: $1.version) }) else {
            return nil
        }
        let rows = usable
            .filter { sameVersion($0.version, newest.version) }
            .sorted { ($0.publishedAt ?? "") < ($1.publishedAt ?? "") }
        let features = rows.enumerated().map { index, row in
            WhatsNewFeature(
                icon: icons[index % icons.count],
                title: row.title.trimmingCharacters(in: .whitespacesAndNewlines),
                description: plainText(fromMarkdown: row.body)
            )
        }
        return WhatsNewData(
            version: newest.version.trimmingCharacters(in: .whitespaces),
            lastUpdated: rows.last?.publishedAt ?? "",
            showToVersionsBelow: newest.version,
            title: "What's New in Rounds",
            features: features,
            footer: "Thanks for using Rounds!",
            dismissButtonText: "Let's Go!"
        )
    }

    /// "1.6" and "1.6.0" are the same release.
    nonisolated static func sameVersion(_ a: String, _ b: String) -> Bool {
        !WhatsNewManager.compareVersions(a, isLessThan: b) && !WhatsNewManager.compareVersions(b, isLessThan: a)
    }

    /// The web's subset (`lib/admin/markdown.ts`): paragraphs, `-`/`*` lists,
    /// `**bold**` and links. Lists become bullets; bold and links are left for
    /// the row's inline markdown rendering.
    nonisolated static func plainText(fromMarkdown source: String) -> String {
        source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    return "• " + trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                }
                return trimmed
            }
            .joined(separator: "\n")
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
