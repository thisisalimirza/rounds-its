//
//  CasePlayRecorder.swift
//  Rounds
//
//  Sends every finished case through `public.record_case_play`, the same
//  server function the web uses. One referee, two apps.
//
//  Why this exists: iOS used to bulk-insert `case_history` rows and push its
//  own counters through `sync_progress`. That skipped everything the server
//  decides when a case finishes (the streak rule, the daily-case duplicate
//  check, the Weak Spots "needed help" log), so the iPhone and the web could
//  each be right by their own rules and still disagree. Now the server rules
//  once, for both.
//
//  Delivery is a small persisted queue, not a fire-and-forget call: a case
//  finished offline, or while the account is still starting up, is retried on
//  the next push. The server dedupes on the entry id, so a retry is a no-op.
//
//  Ordering contract with ProgressSyncManager.pushIfPossible:
//    1. flush() runs first, so the server counts the case exactly once.
//    2. While anything is still queued, sync_progress is skipped. Otherwise it
//       would raise games_played to the device's count (greatest), and the
//       later RPC would add the same case again.
//    3. Queued and declined entry ids are excluded from the bulk
//       case_history upload, so a case can't arrive by both roads.
//

import Foundation
import Supabase

@MainActor
final class CasePlayRecorder {
    static let shared = CasePlayRecorder()

    /// One finished case waiting for the server.
    struct Pending: Codable, Equatable {
        let entryID: UUID
        let caseID: UUID
        let diagnosis: String
        let category: String
        let difficulty: Int
        let wasCorrect: Bool
        let guessCount: Int
        let score: Int
        let hintsUsed: Int
        let guesses: [String]
        let wasDaily: Bool
        let localDay: String
        let playedAt: Date
        let playMode: String
        /// The local Weak Spots row for this case, uploaded before the RPC so
        /// the server's own same-day miss check finds it and doesn't add a twin.
        var missID: UUID?
        var missTopic: String?
        var missDetail: String?
        var attempts: Int = 0
    }

    /// After this many failed tries an entry is handed back to the plain
    /// history upload, so a case the server keeps rejecting is never lost.
    private static let maxAttempts = 6

    private let pendingKey = "casePlayRecorder.pending.v1"
    private let declinedKey = "casePlayRecorder.declined.v1"

    private(set) var pending: [Pending] = []
    /// Entry ids the server deliberately didn't record, e.g. a second daily
    /// case on a day the web already recorded one. Never re-sent by any road.
    private var declined: Set<String> = []
    private var isFlushing = false

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: pendingKey),
           let saved = try? JSONDecoder().decode([Pending].self, from: data) {
            pending = saved
        }
        declined = Set(defaults.stringArray(forKey: declinedKey) ?? [])
    }

    /// Lower-cased entry ids the bulk history upload must leave alone.
    var excludedEntryIDs: Set<String> {
        declined.union(pending.map { $0.entryID.uuidString.lowercased() })
    }

    var hasPending: Bool { !pending.isEmpty }

    // MARK: - Enqueue

    /// Queues a finished case. Call it right after the local history entry is
    /// saved, before any sync is triggered.
    func enqueue(entry: CaseHistoryEntry, playMode: String, miss: MissedItem?) {
        let item = Pending(
            entryID: entry.id,
            caseID: entry.caseID,
            diagnosis: entry.diagnosis,
            category: entry.category,
            difficulty: entry.difficulty,
            wasCorrect: entry.wasCorrect,
            guessCount: min(entry.guessCount, 5),
            score: entry.wasCorrect ? entry.score : 0,
            hintsUsed: max(1, min(entry.hintsUsed, 5)),
            guesses: entry.guesses.prefix(5).map { String($0.prefix(120)) },
            wasDaily: entry.wasDailyCase,
            localDay: LocalDay.key(entry.playedAt),
            playedAt: entry.playedAt,
            playMode: playMode,
            missID: miss?.id,
            missTopic: miss?.topic,
            missDetail: miss?.detail
        )
        guard !pending.contains(where: { $0.entryID == item.entryID }) else { return }
        pending.append(item)
        persist()
    }

    // MARK: - Flush

    /// Sends everything queued. Safe to call often; does nothing until the
    /// account is ready.
    func flush() async {
        guard !isFlushing, !pending.isEmpty else { return }
        guard AccountManager.shared.isReady,
              let userID = AccountManager.shared.authUserID else { return }
        isFlushing = true
        defer { isFlushing = false }

        let client = AccountManager.shared.supabase
        var recorded = false
        for item in pending {
            do {
                if let missID = item.missID {
                    try await uploadMiss(item, missID: missID, userID: userID, client: client)
                }
                let result = try await callRecord(item, client: client)
                finish(item, alreadyRecorded: result?.already_recorded ?? false)
                recorded = true
            } catch {
                retryLater(item, error: error)
            }
        }
        // The case is on the server now. my-status is what qualifies a pending
        // invite and grants 7 days once the friend has finished enough cases.
        if recorded {
            await AccountManager.shared.refreshInviteProgressAfterCaseIfNeeded()
        }
    }

    /// Sends the queue now and reports whether this play is on the server.
    /// The case debrief reads the player's saved play, so it waits on this
    /// rather than asking before the save has landed (which the server answers
    /// with "not completed"). Tries for about ten seconds, then gives up; the
    /// queue itself keeps retrying as usual.
    func flushNow(entryID: UUID) async -> Bool {
        for attempt in 0..<10 {
            if !pending.contains(where: { $0.entryID == entryID }) { return true }
            await flush()
            if !pending.contains(where: { $0.entryID == entryID }) { return true }
            try? await Task.sleep(for: .milliseconds(attempt < 3 ? 500 : 1200))
        }
        return !pending.contains(where: { $0.entryID == entryID })
    }

    // MARK: - Server calls

    private struct RecordResult: Decodable {
        let games_played: Int?
        let current_streak: Int?
        let max_streak: Int?
        let already_recorded: Bool?
    }

    private func callRecord(_ item: Pending, client: SupabaseClient) async throws -> RecordResult? {
        let params: [String: AnyJSON] = [
            "p_entry_id":    .string(item.entryID.uuidString),
            "p_attempt_id":  .string(item.entryID.uuidString),
            "p_case_id":     .string(item.caseID.uuidString),
            "p_diagnosis":   .string(item.diagnosis),
            "p_category":    .string(item.category),
            "p_difficulty":  .integer(item.difficulty),
            "p_was_correct": .bool(item.wasCorrect),
            "p_guess_count": .integer(item.guessCount),
            "p_score":       .integer(item.score),
            "p_hints_used":  .integer(item.hintsUsed),
            "p_guesses":     .array(item.guesses.map { AnyJSON.string($0) }),
            "p_was_daily":   .bool(item.wasDaily),
            "p_local_day":   .string(item.localDay),
            "p_played_at":   .string(SyncTime.string(from: item.playedAt)),
            "p_play_mode":   .string(item.playMode),
        ]
        let rows: [RecordResult] = try await client
            .rpc("record_case_play", params: params)
            .execute()
            .value
        return rows.first
    }

    private struct MissRow: Encodable, Sendable {
        let id: String
        let user_id: String
        let source: String
        let topic: String
        let item: String
        let detail: String
        let reviewed: Bool
        let occurred_at: String
    }

    private func uploadMiss(_ item: Pending, missID: UUID, userID: UUID, client: SupabaseClient) async throws {
        let source: MissSource = item.wasDaily ? .dailyCase : (item.playMode == "random" ? .randomCase : .browseCase)
        let row = MissRow(
            id: missID.uuidString,
            user_id: userID.uuidString,
            source: source.rawValue,
            topic: item.missTopic ?? item.category,
            item: item.diagnosis,
            detail: item.missDetail ?? "",
            reviewed: false,
            occurred_at: SyncTime.string(from: item.playedAt)
        )
        try await client
            .from("missed_items")
            .upsert([row], onConflict: "user_id,id", returning: .minimal, ignoreDuplicates: true)
            .execute()
    }

    /// Drops the queue and the declined list (account deleted).
    func reset() {
        pending.removeAll()
        declined.removeAll()
        persist()
        UserDefaults.standard.removeObject(forKey: declinedKey)
    }

    // MARK: - Bookkeeping

    private func finish(_ item: Pending, alreadyRecorded: Bool) {
        // A daily case the server says is already recorded, under another
        // entry, was played somewhere else today. Keep this copy on the phone
        // but never upload it, or the history would show the day twice.
        if alreadyRecorded && item.wasDaily {
            declined.insert(item.entryID.uuidString.lowercased())
            UserDefaults.standard.set(Array(declined), forKey: declinedKey)
        }
        pending.removeAll { $0.entryID == item.entryID }
        persist()
    }

    private func retryLater(_ item: Pending, error: Error) {
        print("⚠️ record_case_play failed (\(item.attempts + 1)/\(Self.maxAttempts)): \(error.localizedDescription)")
        guard let index = pending.firstIndex(where: { $0.entryID == item.entryID }) else { return }
        pending[index].attempts += 1
        if pending[index].attempts >= Self.maxAttempts {
            // Hand it to the plain history upload rather than lose it.
            pending.remove(at: index)
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(pending) {
            UserDefaults.standard.set(data, forKey: pendingKey)
        }
    }
}

// MARK: - Local day

/// The player's own calendar day as `YYYY-MM-DD`, in the device's time zone.
/// The one rule both apps use for streaks and the daily case (`p_local_day`).
enum LocalDay {
    static func key(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
