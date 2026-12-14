//
//  PlayEventRecorder.swift
//  Rounds
//
//  Gameplay telemetry: every step of every attempt, written to the same
//  `public.play_events` table the web writes (rounds-web lib/telemetry.ts),
//  with the same event names, the same payload keys and the same row shape.
//  Only `platform` ('ios') and `app_version` differ.
//
//  The Reasoning Fingerprint and Rounds Rx are built from these rows
//  (`my_reasoning_attempts`), so a case played on the phone has to look
//  exactly like a case played on the web.
//
//  How it is delivered, like the web:
//   - Rows queue on disk first, so a dead network or a killed app never slows
//     play or loses data.
//   - Each row carries a client-generated id. play_events grants INSERT only
//     (no SELECT), so an upsert is impossible; a retried batch that already
//     landed comes back as a duplicate key and counts as delivered.
//   - A finished or abandoned attempt flushes at once; everything else waits a
//     few seconds and goes in one batch.
//
//  DEBUG builds talk to the production database. So in DEBUG nothing is sent
//  unless the app is launched with `-sendPlayEvents`: rows are printed and
//  appended to `play_events_debug.jsonl` in the app's Documents folder
//  instead. Release builds send, unless `app_config.ios_play_events` is false.
//

import Foundation
import CryptoKit
import PostHog
import Supabase

// MARK: - Attempt

/// One play of one case (or one Connections board / one DDx round). Create
/// it when the play starts; every event carries its id, a step index and the
/// time since the previous step. Mirrors the web's `Attempt` class.
@MainActor
final class PlayAttempt {
    let id: UUID
    /// Nil for modes that are not a case (Connections, DDx).
    let caseID: UUID?
    let mode: String
    let difficulty: Int?
    let category: String?

    private(set) var isEnded = false
    private var step = 0
    private let startedAt = Date()
    private var lastAt = Date()

    init(id: UUID = UUID(), caseID: UUID?, mode: String, difficulty: Int? = nil, category: String? = nil) {
        self.id = id
        self.caseID = caseID
        self.mode = mode
        self.difficulty = difficulty
        self.category = category
    }

    var elapsedMs: Int { Int(Date().timeIntervalSince(startedAt) * 1000) }

    /// `eventID` is for the rare event whose id must be stable across
    /// devices and retries (the DDx scored round, as the web's server writes it).
    func emit(_ type: String, _ payload: [String: AnyJSON] = [:], eventID: UUID? = nil) {
        let now = Date()
        var full = payload
        full["mode"] = .string(mode)
        full["difficulty"] = difficulty.map { .integer($0) } ?? .null
        full["category"] = category.map { .string($0) } ?? .null
        full["ms_since_prev"] = .integer(Int(now.timeIntervalSince(lastAt) * 1000))
        full["ms_since_start"] = .integer(Int(now.timeIntervalSince(startedAt) * 1000))
        lastAt = now
        let index = step
        step += 1
        PlayEventRecorder.shared.record(
            id: eventID ?? UUID(), attempt: self, type: type, stepIndex: index, payload: full, at: now)
    }

    /// Completed or abandoned: the last event of an attempt. Runs once.
    func end(_ type: String, _ payload: [String: AnyJSON] = [:], eventID: UUID? = nil) {
        guard !isEnded else { return }
        isEnded = true
        var p = payload
        p["total_ms"] = .integer(elapsedMs)
        emit(type, p, eventID: eventID)
    }
}

// MARK: - Recorder

@MainActor
final class PlayEventRecorder {
    static let shared = PlayEventRecorder()
    static let schemaVersion = 1

    /// A `play_events` row, as the web sends it. Ids are lower-case strings so
    /// phone and web rows read the same in the database and in exports.
    nonisolated struct Row: Codable, Sendable, Equatable {
        let id: String
        let attempt_id: String
        /// Nil until the account is known; filled in before sending.
        var user_id: String?
        let case_id: String?
        let event_type: String
        let step_index: Int
        let payload: [String: AnyJSON]
        let client_ts: String
        let platform: String
        let app_version: String
        let schema_version: Int
        let session_id: String?
    }

    private static let maxQueue = 500
    private static let batchSize = 25
    private static let flushDelay: TimeInterval = 3
    private static let retryDelay: TimeInterval = 15

    private(set) var pending: [Row] = []
    private var isFlushing = false
    private var timer: Task<Void, Never>?
    private let fileURL: URL
    private let appVersion: String

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("play_events_queue.v1.json")
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        appVersion = String("ios \(v) (\(b))".prefix(64))
        if let data = try? Data(contentsOf: fileURL),
           let rows = try? JSONDecoder().decode([Row].self, from: data) {
            pending = rows
        }
    }

    /// Whether rows go to the server. See the file header.
    static var sendsToServer: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-sendPlayEvents")
        #else
        return ServerConfig.shared.bool("ios_play_events", default: true)
        #endif
    }

    // MARK: Record

    fileprivate func record(id: UUID, attempt: PlayAttempt, type: String, stepIndex: Int,
                            payload: [String: AnyJSON], at date: Date) {
        let sessionID = PostHogSDK.shared.getSessionId()
        let row = Row(
            id: id.uuidString.lowercased(),
            attempt_id: attempt.id.uuidString.lowercased(),
            user_id: AccountManager.shared.authUserID?.uuidString.lowercased(),
            case_id: attempt.caseID?.uuidString.lowercased(),
            event_type: type,
            step_index: stepIndex,
            payload: payload,
            client_ts: SyncTime.string(from: date),
            platform: "ios",
            app_version: appVersion,
            schema_version: Self.schemaVersion,
            session_id: sessionID.map { String($0.prefix(128)) }
        )

        guard Self.sendsToServer else {
            debugLog(row)
            return
        }

        // PostHog gets the same event, flattened, as on the web.
        var props: [String: Any] = [
            "attempt_id": row.attempt_id,
            "case_id": row.case_id ?? NSNull(),
            "step_index": stepIndex,
            "platform": "ios",
            "schema_version": Self.schemaVersion,
        ]
        for (key, value) in payload { props[key] = value.value }
        AnalyticsManager.shared.track(type, properties: props)

        pending.append(row)
        if pending.count > Self.maxQueue { pending.removeFirst(pending.count - Self.maxQueue) }
        persist()
        let immediate = type.hasSuffix("_completed") || type.hasSuffix("_abandoned")
        schedule(immediate ? 0 : Self.flushDelay)
    }

    // MARK: Flush

    private func schedule(_ delay: TimeInterval) {
        // A completion must not wait out a timer a start event already set.
        if timer != nil {
            if delay > 0 { return }
            timer?.cancel()
        }
        timer = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            await self.flush()
        }
    }

    /// Sends what is queued for the signed-in account. Never throws. Safe to
    /// call often: on launch, on foreground and background, after a case.
    func flush() async {
        guard Self.sendsToServer, !isFlushing, !pending.isEmpty,
              AccountManager.shared.isReady,
              let uid = AccountManager.shared.authUserID?.uuidString.lowercased() else { return }
        isFlushing = true
        defer { isFlushing = false }

        // Events played before the account existed belong to this account.
        var claimed = false
        for i in pending.indices where pending[i].user_id == nil {
            pending[i].user_id = uid
            claimed = true
        }
        if claimed { persist() }

        while true {
            // Rows belong to whoever played them; RLS rejects anyone else's.
            let batch = Array(pending.filter { $0.user_id == uid }.prefix(Self.batchSize))
            if batch.isEmpty { return }
            let delivered = await send(batch)
            let sent = Set(delivered.map(\.id))
            pending.removeAll { sent.contains($0.id) }
            persist()
            if delivered.count < batch.count {
                schedule(Self.retryDelay)
                return
            }
        }
    }

    /// The rows now on the server. Plain insert, as on the web: an upsert's
    /// ON CONFLICT needs SELECT, which players don't have. On a duplicate key
    /// the rows go one by one and duplicates count as delivered.
    private func send(_ batch: [Row]) async -> [Row] {
        let db = AccountManager.shared.supabase
        do {
            try await db.from("play_events").insert(batch, returning: .minimal).execute()
            return batch
        } catch let error where Self.alreadyRecorded(error) {
            var delivered: [Row] = []
            for row in batch {
                do {
                    try await db.from("play_events").insert(row, returning: .minimal).execute()
                    delivered.append(row)
                } catch let error where Self.alreadyRecorded(error) {
                    delivered.append(row)
                } catch {
                    print("⚠️ play_events row failed: \(error.localizedDescription)")
                }
            }
            return delivered
        } catch {
            print("⚠️ play_events flush failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Same test as the web's `alreadyRecorded`: Postgres 23505, or HTTP 409.
    nonisolated static func alreadyRecorded(_ error: Error) -> Bool {
        if let e = error as? PostgrestError, e.code == "23505" || e.code == "409" { return true }
        let text = String(describing: error)
        return text.contains("23505") || text.contains("duplicate key")
    }

    /// Drops the queue (account deleted).
    func reset() {
        timer?.cancel()
        timer = nil
        pending.removeAll()
        persist()
    }

    private func persist() {
        let rows = pending
        let url = fileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(rows) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // MARK: DEBUG log

    /// The rows a DEBUG build would have sent, newest last.
    private(set) var debugRows: [Row] = []

    private func debugLog(_ row: Row) {
        #if DEBUG
        debugRows.append(row)
        if debugRows.count > 200 { debugRows.removeFirst(debugRows.count - 200) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(row), let line = String(data: data, encoding: .utf8) else { return }
        print("📊 play_event (DEBUG, not sent): \(line)")
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("play_events_debug.jsonl")
        let bytes = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(bytes)
            try? handle.close()
        } else {
            try? bytes.write(to: url)
        }
        #endif
    }
}

// MARK: - Stable ids

enum StableID {
    /// The web's `stableUuid` (lib/game/ids.ts): a SHA-256 of the key, shaped
    /// as a version-5-looking UUID. Same key, same id, on either app.
    static func uuid(_ key: String) -> UUID {
        let hex = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        func part(_ from: Int, _ to: Int) -> Substring {
            hex[hex.index(hex.startIndex, offsetBy: from)..<hex.index(hex.startIndex, offsetBy: to)]
        }
        let text = "\(part(0, 8))-\(part(8, 12))-5\(part(13, 16))-a\(part(17, 20))-\(part(20, 32))"
        return UUID(uuidString: text) ?? UUID()
    }
}

// MARK: - Payload helpers

extension AnyJSON {
    /// A guess or other player text, cut to the web's 120 characters.
    static func text(_ s: String, max: Int = 120) -> AnyJSON { .string(String(s.prefix(max))) }
    static func id(_ uuid: UUID) -> AnyJSON { .string(uuid.uuidString.lowercased()) }
}
