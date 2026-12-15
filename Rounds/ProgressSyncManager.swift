//
//  ProgressSyncManager.swift
//  Rounds
//
//  Mirrors on-device progress to Supabase so an account, not a device, is what
//  holds someone's history.
//
//  Until this existed nothing on the phone was ever uploaded: streaks, stats
//  and case history lived only in SwiftData, so signing in merged nothing, the
//  web had nothing to show, and reinstalling lost everything.
//
//  SwiftData stays authoritative on-device — this is a mirror, not a
//  replacement. Play works fully offline and a failed sync is always safe to
//  retry, because the server merges rather than overwrites (see
//  public.sync_progress: cumulative fields take the max, completed cases take
//  the union). That is what stops a fresh install from wiping a long streak.
//

import Foundation
import SwiftData
import Supabase

@MainActor
@Observable
final class ProgressSyncManager {
    static let shared = ProgressSyncManager()
    private init() {}

    private(set) var lastSyncedAt: Date?
    private(set) var isSyncing = false

    /// Set once at app start so syncing can read SwiftData off the main store
    /// without every caller having to pass a context around.
    private weak var modelContext: ModelContext?

    func configure(modelContext: ModelContext) {
        #if DEBUG
        // The demo player's history is fake. With no context, push and pull
        // both stop at their first guard, so none of it reaches the server and
        // nothing from a session left on the simulator is merged into it.
        if DemoPlayer.requested { return }
        #endif
        self.modelContext = modelContext
    }

    /// Recounts the local stats aggregate from case history.
    ///
    /// Separate from syncing on purpose. `pushIfPossible` gives up early when
    /// there is no account yet, but a wrong PlayerStats is wrong on the phone's
    /// own Stats tab too — offline, signed out, or never having synced. The
    /// repair has to happen either way.
    func repairLocalStats() {
        guard let context = modelContext else { return }
        PlayerStatsRepair.repair(context: context)
    }

    /// Debounce window. Games finish in bursts and each one would otherwise
    /// fire a round trip; the server merge is idempotent so a slightly stale
    /// mirror costs nothing.
    private static let minimumInterval: TimeInterval = 60

    /// Number of completed cases at the last successful push, used to notice
    /// when CloudKit has delivered history this device didn't have.
    private var lastPushedCaseCount = -1

    /// Re-pushes after CloudKit has had a chance to backfill.
    ///
    /// SwiftData's CloudKit mirroring is asynchronous: on a fresh install the
    /// local store starts empty and history arrives over the following seconds
    /// or minutes. A single push at launch therefore captures almost nothing —
    /// which is why a reinstalled device showed two hundred cases locally and
    /// one on the web.
    ///
    /// Rather than guess at a settle time, this re-checks on a short schedule
    /// and pushes only when the case count has actually grown, so a device with
    /// nothing new makes no requests at all.
    func startBackfillWatch() {
        backfillTask?.cancel()
        backfillTask = Task { [weak self] in
            for delay in [3, 10, 30, 60, 120] as [UInt64] {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                if Task.isCancelled { return }
                await self?.pushIfCaseCountChanged()
            }
        }
    }

    private var backfillTask: Task<Void, Never>?

    private func pushIfCaseCountChanged() async {
        guard let context = modelContext else { return }
        let count = (try? context.fetchCount(FetchDescriptor<CaseHistoryEntry>())) ?? 0
        guard count != lastPushedCaseCount else { return }

        RoundsApp.backfillMissedItemsFromHistory(context: context, force: true)

        await pushIfPossible(force: true)
        lastPushedCaseCount = count
    }

    // MARK: - Push

    /// Uploads local stats, merging server-side. Safe to call often.
    func pushIfPossible(force: Bool = false) async {
        guard !isSyncing else { return }
        guard AccountManager.shared.isReady else { return }

        if !force, let last = lastSyncedAt,
           Date().timeIntervalSince(last) < Self.minimumInterval {
            return
        }

        guard let snapshot = currentSnapshot() else { return }

        isSyncing = true
        defer { isSyncing = false }

        // Finished cases go first, through the server's own record_case_play
        // (see CasePlayRecorder for the full ordering contract).
        await CasePlayRecorder.shared.flush()
        // Training Ground reviews (case_reviews); quiet if the table is missing.
        await TrainingReviewLog.shared.flush()
        // Then the step-by-step play log (play_events), same moment.
        await PlayEventRecorder.shared.flush()

        do {
            // While a case is still queued, don't push counters: sync_progress
            // would raise games_played to include it, and the queued call
            // would then count it a second time.
            if !CasePlayRecorder.shared.hasPending {
                _ = try await AccountManager.shared.syncProgress(snapshot)
                lastSyncedAt = Date()
            }
        } catch {
            // Never surfaced to the user: the local store is authoritative and
            // the next launch retries.
            print("⚠️ progress push failed: \(error.localizedDescription)")
        }

        // Aggregates are only half the picture. The rich records — every case
        // played, every miss, every differential — go up separately, and are
        // reconciled rather than replayed so this stays cheap to call often.
        await pushRecords()
    }

    // MARK: - Account deletion

    /// Removes every trace of the player from this phone after their account
    /// is deleted. Without this, the next push uploaded the deleted player's
    /// history, stats and leaderboard name into the fresh anonymous account.
    ///
    /// SwiftData deletions also reach the player's iCloud copy, which is the
    /// point: "delete my account" has to mean the data, not just the login.
    func wipeLocalPlayerData() {
        if let context = modelContext {
            do {
                try context.delete(model: PlayerStats.self)
                try context.delete(model: CaseHistoryEntry.self)
                try context.delete(model: AchievementProgress.self)
                try context.delete(model: LeaderboardProfile.self)
                try context.delete(model: MissedItem.self)
                try context.delete(model: DDxSession.self)
                try context.delete(model: GameSession.self)
                try context.save()
            } catch {
                print("⚠️ local wipe failed: \(error.localizedDescription)")
            }
        }
        reconciledCounts.removeAll()
        pushedSignatures.removeAll()
        lastSyncedAt = nil
        CasePlayRecorder.shared.reset()
        TrainingReviewLog.shared.reset()
        PlayEventRecorder.shared.reset()
        // Per-player switches kept outside SwiftData.
        for key in ["connectionsLastPlayDate", "dailyCasesPlayed", "differentialFreeUsesUsed"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: - Pull

    /// The server stores `last_played_date` as a plain calendar date, which
    /// decodes as midnight UTC. Read naively in the Americas that is the
    /// evening of the day *before*, which made a streak look a day staler
    /// than it was. Keep the calendar date and place it at local noon, safely
    /// inside that same local day.
    nonisolated static func localDay(fromServerDay date: Date) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var parts = utc.dateComponents([.year, .month, .day], from: date)
        parts.hour = 12
        return Calendar.current.date(from: parts) ?? date
    }

    /// Fetches the merged server state and folds anything the server knows and
    /// this device doesn't back into SwiftData.
    ///
    /// Called after linking an account, which is the moment a device can
    /// legitimately learn about history it never had — a streak built on an old
    /// phone, cases solved before a reinstall.
    func pullAndMerge() async {
        guard let context = modelContext else { return }

        do {
            // No progress row yet is not a reason to skip the records below:
            // an account that has only played Rapid Fire or Connections on the
            // web still has history and badges to bring down.
            guard let remote = try await AccountManager.shared.fetchProgress() else {
                await pullRecords()
                return
            }

            // No local stats yet (never finished a case here): not created
            // here, since iCloud may still be restoring the real one and two
            // would then exist. The records still come down below.
            let descriptor = FetchDescriptor<PlayerStats>()
            guard let stats = try context.fetch(descriptor).first else {
                await pullRecords()
                return
            }

            // Same max/union rules as the server, so push and pull agree and
            // repeated syncs converge instead of oscillating.
            stats.gamesPlayed = max(stats.gamesPlayed, remote.gamesPlayed)
            stats.gamesWon    = max(stats.gamesWon,    remote.gamesWon)
            stats.totalScore  = max(stats.totalScore,  remote.totalScore)
            stats.maxStreak   = max(stats.maxStreak,   remote.maxStreak)
            // The current streak is a state, not a record, so it can go down:
            // take it from whichever side played most recently (the server
            // stores the newest device's value). Taking the max here revived
            // streaks that had legitimately ended on another device or on the
            // web. Same day on both sides: the higher one.
            let calendar = Calendar.current
            let remoteLastLocal = remote.lastPlayedDate.map(Self.localDay(fromServerDay:))
            let localDay = stats.lastPlayedDate.map { calendar.startOfDay(for: $0) }
            let remoteDay = remoteLastLocal.map { calendar.startOfDay(for: $0) }
            switch (localDay, remoteDay) {
            case let (l?, r?) where r > l:  stats.currentStreak = remote.currentStreak
            case let (l?, r?) where r == l: stats.currentStreak = max(stats.currentStreak, remote.currentStreak)
            case (nil, _?):                 stats.currentStreak = remote.currentStreak
            default:                        break // this device is newer
            }

            if remote.guessDistribution.count == stats.guessDistribution.count {
                stats.guessDistribution = zip(stats.guessDistribution, remote.guessDistribution).map(max)
            }

            if let remoteLast = remoteLastLocal {
                stats.lastPlayedDate = max(stats.lastPlayedDate ?? .distantPast, remoteLast)
            }

            // Later of the two wins. These are "yyyy-MM-dd", so a string
            // comparison is a date comparison — and taking the max means a
            // device that is behind can never un-complete a daily that another
            // one finished, which is the same max/union rule as everything
            // above.
            if let remoteDaily = remote.lastDailyCasePlayed {
                stats.lastDailyCasePlayed = max(stats.lastDailyCasePlayed ?? "", remoteDaily)
            }

            try context.save()
            lastSyncedAt = Date()

            // Reminders are scheduled from local stats; after a day played on
            // the web, re-plan them so "your streak is at risk" doesn't fire.
            SmartNotificationManager.shared.refreshReminders(stats: stats)
        } catch {
            print("⚠️ progress pull failed: \(error.localizedDescription)")
        }

        // Then the records themselves, so a new phone shows the actual case
        // list and weak spots rather than just a plausible-looking total.
        await pullRecords()
    }

    // MARK: - Snapshot

    private func currentSnapshot() -> ProgressSnapshot? {
        guard let context = modelContext else { return nil }

        do {
            // Recounted from history first. PlayerStats is a running total with
            // no way to notice it is wrong, and a reinstall routinely leaves it
            // zeroed while the history it summarises is fully restored — which
            // is how an account with 206 games came to report one.
            guard let stats = PlayerStatsRepair.repair(context: context) else { return nil }

            // Completed cases come from CaseHistoryEntry, not GameSession.
            //
            // GameSession is a transient per-play object — GameView creates one
            // with @State when a case opens and replaces it on the next case,
            // so at any moment the store holds roughly the case being played.
            // CaseHistoryEntry is the durable record written on completion, and
            // it is what CaseHistoryView actually lists.
            //
            // Reading GameSession meant the mirror uploaded only the most
            // recent case, which is exactly what the web dashboard showed
            // while the phone displayed two hundred.
            let history = try context.fetch(FetchDescriptor<CaseHistoryEntry>())
            let completed = history.map { $0.caseID.uuidString }

            return ProgressSnapshot(
                gamesPlayed: stats.gamesPlayed,
                gamesWon: stats.gamesWon,
                totalScore: stats.totalScore,
                currentStreak: stats.currentStreak,
                maxStreak: stats.maxStreak,
                guessDistribution: stats.guessDistribution,
                completedCaseIDs: Array(Set(completed)),
                lastPlayedDate: stats.lastPlayedDate,
                lastDailyCasePlayed: stats.lastDailyCasePlayed,
                // When this device's numbers were last true: its last play,
                // not the moment of the push. Sending "now" made a phone that
                // was behind (the player had been on the web) count as the
                // newest report, so it could overwrite a real streak with 0.
                deviceUpdatedAt: stats.lastPlayedDate ?? .distantPast
            )
        } catch {
            print("⚠️ progress snapshot failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Records
    //
    // Everything below moves the per-row history — case results, misses, saved
    // differentials, achievements, the leaderboard entry — rather than the
    // aggregate counters `sync_progress` handles.
    //
    // These tables were the last part of a student's account that lived only on
    // one phone. Weak Spots is built from MissedItem; switching devices reset
    // the analysis the app exists to provide.

    /// Rows sent per request. Large enough that a 300-case history is two round
    /// trips, small enough to stay well inside PostgREST's request limits.
    private static let uploadChunkSize = 200

    /// Uploads anything the server doesn't already have.
    ///
    /// Every table here is keyed on a client-generated id and every row is
    /// immutable once written, so "sync" reduces to a set difference: ask the
    /// server which ids it holds, send the rest. That makes uploads idempotent
    /// (a retry is a no-op) and self-healing (a device restored from CloudKit
    /// weeks later still converges), without the client having to remember what
    /// it uploaded — a watermark would silently skip rows that CloudKit
    /// backfills with older timestamps.
    private func pushRecords() async {
        guard let context = modelContext,
              let userID = AccountManager.shared.authUserID else { return }
        let uid = userID.uuidString

        do {
            // Cases still waiting for record_case_play, or ones the server
            // declined (a second daily case for the same day), never go by
            // this road: that would count them outside the server's rules.
            let excluded = CasePlayRecorder.shared.excludedEntryIDs
            let history = try context.fetch(FetchDescriptor<CaseHistoryEntry>())
                .filter { !excluded.contains($0.id.uuidString.lowercased()) }
            try await reconcile(table: "case_history", userID: uid,
                                rows: history.map { CaseHistorySyncRow($0, userID: uid) })

            let misses = try context.fetch(FetchDescriptor<MissedItem>())
            try await reconcile(table: "missed_items", userID: uid,
                                rows: misses.map { MissedItemSyncRow($0, userID: uid) })

            let ddx = try context.fetch(FetchDescriptor<DDxSession>())
            try await reconcile(table: "ddx_sessions", userID: uid,
                                rows: ddx.map { DDxSessionSyncRow($0, userID: uid) })

            // Single-row tables. Nothing to reconcile — just overwrite, but
            // only when the row would actually differ, so a phone sitting on
            // the home screen isn't writing the same row every minute.
            if let progress = try context.fetch(FetchDescriptor<AchievementProgress>()).first {
                // The freeze count the web shows (achievements row) comes from
                // PlayerStats, where the phone actually keeps it. Free players
                // have none to show.
                let stats = try context.fetch(FetchDescriptor<PlayerStats>()).first
                let freezes = SubscriptionManager.shared.hasProAccess() ? (stats?.streakFreezesAvailable ?? 0) : 0
                var row = AchievementSyncRow(progress, userID: uid, freezes: freezes)
                if changed("achievements", row.signature) {
                    // The web unlocks badges into this same row. Fold the
                    // server copy in first (union / max), then write, or a
                    // phone that is behind wipes badges earned on the web.
                    let client = AccountManager.shared.supabase
                    let remote: [AchievementSyncRow] = try await client
                        .from("achievements").select().eq("user_id", value: uid).limit(1)
                        .execute().value
                    if let remote = remote.first {
                        remote.merge(into: progress)
                        row = AchievementSyncRow(progress, userID: uid, freezes: freezes)
                    }
                    try await upsert(table: "achievements", conflict: "user_id", rows: [row])
                    pushedSignatures["achievements"] = row.signature
                }
            }

            // The leaderboard row goes through the same server functions as
            // the web (set_web_school / set_web_display_name), which check the
            // name. It used to be a direct upsert here that skipped those
            // checks. Scores need no write at all: sync_progress above updates
            // player_progress, and a trigger copies the totals across.
            if let profile = try context.fetch(FetchDescriptor<LeaderboardProfile>()).first {
                let signature = LeaderboardSyncRow.profileSignature(profile)
                if changed("leaderboard_entries", signature) {
                    await LeaderboardManager.shared.reconcile(profile: profile)
                    pushedSignatures["leaderboard_entries"] = signature
                }
            }
        } catch {
            print("⚠️ record push failed: \(error.localizedDescription)")
        }
    }

    /// Local row counts already reconciled during this launch.
    ///
    /// Deliberately in memory rather than persisted: a device that hasn't
    /// played since the last push makes no requests, but every fresh launch
    /// re-checks once, which is what heals a write that failed while the app
    /// was closed.
    private var reconciledCounts: [String: Int] = [:]

    /// The last value pushed for each single-row table, so an unchanged row
    /// isn't rewritten on every sync. Same lifetime and reasoning as
    /// `reconciledCounts`.
    private var pushedSignatures: [String: Int] = [:]

    private func changed(_ table: String, _ signature: Int) -> Bool {
        pushedSignatures[table] != signature
    }

    /// Sends only the rows the server is missing.
    private func reconcile(table: String, userID: String, rows: [some SyncableRow]) async throws {
        guard !rows.isEmpty else { return }
        guard reconciledCounts[table] != rows.count else { return }

        let client = AccountManager.shared.supabase

        let existing: [SyncedRowID] = try await client
            .from(table)
            .select("id")
            .eq("user_id", value: userID)
            .execute()
            .value

        let known = Set(existing.map { $0.id.lowercased() })
        let missing = rows.filter { !known.contains($0.id.lowercased()) }

        for chunk in stride(from: 0, to: missing.count, by: Self.uploadChunkSize) {
            let slice = Array(missing[chunk ..< min(chunk + Self.uploadChunkSize, missing.count)])
            // ignoreDuplicates because these rows are immutable once written
            // and their ids are global, not per-user.
            //
            // A history row's id comes from the device and CloudKit preserves
            // it, so the same id can legitimately arrive under two different
            // Supabase accounts — a student who moves to a new phone gets
            // their cases restored by CloudKit but a fresh anonymous account,
            // and tries to upload rows another account already owns. As a
            // plain upsert that is an RLS violation on the conflicting UPDATE,
            // which fails the whole 200-row batch and blocks the sync
            // entirely. Skipping the conflict costs those few rows and lets
            // the rest through.
            try await insertIgnoringDuplicates(table: table, rows: slice)
        }

        // Recorded only on success — a thrown error above leaves the count
        // unchanged so the next push retries instead of assuming it landed.
        reconciledCounts[table] = rows.count
    }

    /// Inserts rows this account may already hold.
    ///
    /// The conflict target is `user_id,id` and must stay matched to the primary
    /// key in schema_identity.sql. It was `id` alone, which was not merely
    /// redundant — it was the data-loss bug.
    ///
    /// One person routinely has two accounts here: the app makes an anonymous
    /// one at first launch, so a reinstall creates a second while CloudKit
    /// restores the same rows, carrying the same client-generated ids, onto it.
    /// Conflicting on `id` alone made those rows look like duplicates of the
    /// *first* account's, and ignoreDuplicates then discarded them without
    /// error. The device kept re-offering history the server kept quietly
    /// refusing, and sync looked healthy throughout.
    ///
    /// Scoped by account, the same id under a different owner is what it
    /// actually is: a different row.
    private func insertIgnoringDuplicates(table: String, rows: [some Encodable & Sendable]) async throws {
        try await AccountManager.shared.supabase
            .from(table)
            .upsert(rows, onConflict: "user_id,id", returning: .minimal, ignoreDuplicates: true)
            .execute()
    }

    private func upsert(table: String, conflict: String, rows: [some Encodable & Sendable]) async throws {
        // `.minimal` so the server doesn't echo every row back; on a first sync
        // of a long history that echo is the bulk of the traffic.
        try await AccountManager.shared.supabase
            .from(table)
            .upsert(rows, onConflict: conflict, returning: .minimal)
            .execute()
    }

    /// A full round trip: send what the server lacks, take what this device lacks.
    ///
    /// Sync used to be one-directional in practice. Push ran on launch, after
    /// every game, on backgrounding and on the CloudKit backfill watch, while
    /// pull ran only after linking an account or on a device whose history was
    /// completely empty. An established second device therefore uploaded
    /// forever and never learned anything: play on the iPhone, open the iPad,
    /// and the iPad — which has its own history, so the empty check exits
    /// early — never sees those games. The two drift apart permanently.
    ///
    /// Both directions are pure set differences over immutable, client-keyed
    /// rows, so running them together converges and never fights: neither side
    /// can overwrite the other, only add what the other is missing.
    func sync() async {
        await pushIfPossible(force: true)
        await pullAndMerge()
    }

    /// Downloads only the rows this device is actually missing.
    ///
    /// The mirror image of `reconcile`, and cheap for the same reason: ask the
    /// server for ids, diff against what is here, then fetch the bodies of the
    /// difference alone. Pulling every row and filtering locally was affordable
    /// only while pulling happened once per device lifetime.
    ///
    /// A device that is up to date pays one request returning a list of uuids
    /// and downloads nothing.
    private func missingRows<Row: Decodable & Sendable>(
        _ type: Row.Type,
        table: String,
        userID: String,
        local: Set<String>
    ) async throws -> [Row] {
        let client = AccountManager.shared.supabase

        let ids: [SyncedRowID] = try await client
            .from(table).select("id").eq("user_id", value: userID)
            .execute().value

        let missing = ids.map(\.id).filter { !local.contains($0.lowercased()) }
        guard !missing.isEmpty else { return [] }

        var fetched: [Row] = []
        for chunk in stride(from: 0, to: missing.count, by: Self.uploadChunkSize) {
            let slice = Array(missing[chunk ..< min(chunk + Self.uploadChunkSize, missing.count)])
            let rows: [Row] = try await client
                .from(table).select().in("id", values: slice)
                .execute().value
            fetched.append(contentsOf: rows)
        }
        return fetched
    }

    /// Brings down records this device has never seen.
    ///
    /// Only ever inserts. The server holds the union of every device's history,
    /// so anything already local is by definition the same row — and deleting
    /// local rows because the server lacks them would let a stale device wipe
    /// history it simply hadn't uploaded yet.
    private func pullRecords() async {
        guard let context = modelContext,
              let userID = AccountManager.shared.authUserID else { return }
        let uid = userID.uuidString
        let client = AccountManager.shared.supabase

        // Training Ground reviews made on the web or another device.
        await TrainingReviewLog.shared.pull()

        // A pull follows a sign-in, which means the account under us may have
        // changed. The cached counts were reconciled against the previous id,
        // so drop them and let the next push verify against the new one.
        reconciledCounts.removeAll()
        pushedSignatures.removeAll()

        do {
            // Rapid Fire runs write case_history rows too (play_mode
            // 'rapid_fire'), but the server keeps them out of games, score and
            // streak. The phone has no play_mode column, so it would count
            // them as ordinary cases: skip them, and drop any pulled before.
            let rapidIDs: [SyncedRowID] = try await client
                .from("case_history").select("id")
                .eq("user_id", value: uid).eq("play_mode", value: "rapid_fire")
                .execute().value
            let rapid = Set(rapidIDs.map { $0.id.lowercased() })
            if !rapid.isEmpty {
                for entry in try context.fetch(FetchDescriptor<CaseHistoryEntry>())
                where rapid.contains(entry.id.uuidString.lowercased()) {
                    context.delete(entry)
                }
            }

            let localHistory = Set(try context.fetch(FetchDescriptor<CaseHistoryEntry>())
                .map { $0.id.uuidString.lowercased() }).union(rapid)
            for row in try await missingRows(CaseHistorySyncRow.self,
                                             table: "case_history", userID: uid, local: localHistory) {
                if let entry = row.makeEntry() { context.insert(entry) }
            }

            let localMisses = Set(try context.fetch(FetchDescriptor<MissedItem>())
                .map { $0.id.uuidString.lowercased() })
            for row in try await missingRows(MissedItemSyncRow.self,
                                             table: "missed_items", userID: uid, local: localMisses) {
                if let item = row.makeItem() { context.insert(item) }
            }

            let localDDx = Set(try context.fetch(FetchDescriptor<DDxSession>())
                .map { $0.id.uuidString.lowercased() })
            for row in try await missingRows(DDxSessionSyncRow.self,
                                             table: "ddx_sessions", userID: uid, local: localDDx) {
                if let session = row.makeSession() { context.insert(session) }
            }

            // Only when this device has no profile of its own — the local one
            // is what the user last chose here, and it is already on its way up.
            if try context.fetch(FetchDescriptor<LeaderboardProfile>()).first == nil {
                let remoteEntry: [LeaderboardSyncRow] = try await client
                    .from("leaderboard_entries").select().eq("user_id", value: uid).limit(1)
                    .execute().value
                if let row = remoteEntry.first, !row.display_name.isEmpty {
                    context.insert(row.makeProfile())
                }
            }

            // Achievements merge rather than replace: unlocks are a union and
            // the counters only ever grow, so a device that is behind can't
            // take badges away from one that is ahead.
            let remoteAchievements: [AchievementSyncRow] = try await client
                .from("achievements").select().eq("user_id", value: uid).limit(1)
                .execute().value
            if let remote = remoteAchievements.first {
                // Fetch-or-create, matching how GameView reaches for it, so a
                // device that has never finished a case still lands the badges
                // the account already earned.
                let local: AchievementProgress
                if let existing = try context.fetch(FetchDescriptor<AchievementProgress>()).first {
                    local = existing
                } else {
                    local = AchievementProgress()
                    context.insert(local)
                }
                remote.merge(into: local)
            }

            try context.save()
        } catch {
            print("⚠️ record pull failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Wire types

struct ProgressSnapshot: Encodable {
    let gamesPlayed: Int
    let gamesWon: Int
    let totalScore: Int
    let currentStreak: Int
    let maxStreak: Int
    let guessDistribution: [Int]
    let completedCaseIDs: [String]
    let lastPlayedDate: Date?
    let lastDailyCasePlayed: String?
    let deviceUpdatedAt: Date
}

/// A row whose identity the server and the device agree on, so reconciliation
/// is a set difference rather than a replay.
nonisolated protocol SyncableRow: Encodable, Sendable {
    var id: String { get }
}

/// Just enough of a row to answer "do you already have this one?".
nonisolated struct SyncedRowID: Decodable, Sendable {
    let id: String
}

/// Timestamp conversion for the synced tables.
///
/// Dates cross the wire as strings rather than relying on the client's date
/// encoding strategy, which differs between the encoder PostgREST uses for
/// writes and what Postgres returns on reads.
nonisolated enum SyncTime {
    // nonisolated(unsafe) because these are shared from nonisolated row
    // initializers. Formatting and parsing on ISO8601DateFormatter is
    // thread-safe once configured, and nothing mutates these after setup —
    // the alternative is rebuilding a CFDateFormatter per row, which on a
    // three-hundred-case first sync is the most expensive thing in the path.
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) private static let isoWhole: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func string(from date: Date) -> String { iso.string(from: date) }

    static func date(from raw: String) -> Date? {
        // Postgres returns microseconds ("…T12:00:00.123456+00:00");
        // ISO8601DateFormatter only accepts milliseconds and returns nil for
        // anything longer, so trim the fraction before parsing.
        var text = raw
        if let dot = text.firstIndex(of: "."),
           let zoneStart = text[text.index(after: dot)...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
            let fraction = text[text.index(after: dot)..<zoneStart]
            if fraction.count > 3 {
                text.replaceSubrange(text.index(after: dot)..<zoneStart, with: fraction.prefix(3))
            }
        }
        return iso.date(from: text) ?? isoWhole.date(from: text) ?? isoWhole.date(from: raw)
    }
}

// MARK: - Record rows

nonisolated struct CaseHistorySyncRow: Codable, SyncableRow {
    let id: String
    let user_id: String
    let case_id: String
    let diagnosis: String
    let category: String
    let difficulty: Int
    let was_correct: Bool
    let guess_count: Int
    let score: Int
    let hints_used: Int
    let guesses: [String]
    let was_daily_case: Bool
    let played_at: String

    @MainActor init(_ entry: CaseHistoryEntry, userID: String) {
        id = entry.id.uuidString
        user_id = userID
        case_id = entry.caseID.uuidString
        diagnosis = entry.diagnosis
        category = entry.category
        difficulty = entry.difficulty
        was_correct = entry.wasCorrect
        guess_count = entry.guessCount
        score = entry.score
        hints_used = entry.hintsUsed
        guesses = entry.guesses
        was_daily_case = entry.wasDailyCase
        played_at = SyncTime.string(from: entry.playedAt)
    }

    /// Rebuilds the local record, preserving the server's id and timestamp —
    /// the initializer generates fresh ones, which would make every pull
    /// duplicate the history it just downloaded.
    @MainActor func makeEntry() -> CaseHistoryEntry? {
        guard let rowID = UUID(uuidString: id), let caseUUID = UUID(uuidString: case_id) else { return nil }
        let entry = CaseHistoryEntry(
            caseID: caseUUID,
            diagnosis: diagnosis,
            category: category,
            difficulty: difficulty,
            wasCorrect: was_correct,
            guessCount: guess_count,
            score: score,
            hintsUsed: hints_used,
            guesses: guesses,
            wasDailyCase: was_daily_case
        )
        entry.id = rowID
        entry.playedAt = SyncTime.date(from: played_at) ?? entry.playedAt
        return entry
    }
}

nonisolated struct MissedItemSyncRow: Codable, SyncableRow {
    let id: String
    let user_id: String
    let source: String
    let topic: String
    let item: String
    let detail: String
    let reviewed: Bool
    let occurred_at: String

    @MainActor init(_ missed: MissedItem, userID: String) {
        id = missed.id.uuidString
        user_id = userID
        source = missed.source
        topic = missed.topic
        item = missed.item
        detail = missed.detail
        reviewed = missed.reviewed
        occurred_at = SyncTime.string(from: missed.timestamp)
    }

    @MainActor func makeItem() -> MissedItem? {
        guard let rowID = UUID(uuidString: id) else { return nil }
        // The model stores `source` as a raw string, so an unrecognised value
        // from a newer build round-trips intact instead of being dropped.
        let missed = MissedItem(source: MissSource(rawValue: source) ?? .dailyCase,
                                topic: topic, item: item, detail: detail)
        missed.id = rowID
        missed.source = source
        missed.reviewed = reviewed
        missed.timestamp = SyncTime.date(from: occurred_at) ?? missed.timestamp
        return missed
    }
}

nonisolated struct DDxSessionSyncRow: Codable, SyncableRow {
    let id: String
    let user_id: String
    let findings: String
    let context: String
    let chief_complaint: String
    let system: String
    let result: DifferentialResult?
    let created_at: String

    @MainActor init(_ session: DDxSession, userID: String) {
        id = session.id.uuidString
        user_id = userID
        findings = session.findings
        context = session.context
        chief_complaint = session.chiefComplaint
        system = session.system
        result = session.result
        created_at = SyncTime.string(from: session.timestamp)
    }

    @MainActor func makeSession() -> DDxSession? {
        guard let rowID = UUID(uuidString: id), let result else { return nil }
        let session = DDxSession(findings: findings, context: context, result: result)
        session.id = rowID
        session.timestamp = SyncTime.date(from: created_at) ?? session.timestamp
        return session
    }
}

nonisolated struct AchievementSyncRow: Codable, Sendable {
    let user_id: String
    let unlocked: [String]
    let first_hint_win_count: Int
    let category_stats: [String: CategoryStat]
    let streak_freezes_available: Int
    let last_streak_freeze_reset: String?
    let updated_at: String

    @MainActor init(_ progress: AchievementProgress, userID: String, freezes: Int? = nil) {
        user_id = userID
        unlocked = progress.unlockedAchievements
        first_hint_win_count = progress.firstHintWinCount
        category_stats = progress.categoryStats
        streak_freezes_available = freezes ?? progress.streakFreezesAvailable
        last_streak_freeze_reset = progress.lastStreakFreezeReset.map(SyncTime.string(from:))
        updated_at = SyncTime.string(from: Date())
    }

    /// Everything except the timestamp, which changes on every construction
    /// and would defeat the point of comparing.
    var signature: Int {
        var hasher = Hasher()
        hasher.combine(unlocked.sorted())
        hasher.combine(first_hint_win_count)
        hasher.combine(streak_freezes_available)
        for key in category_stats.keys.sorted() {
            hasher.combine(key)
            hasher.combine(category_stats[key])
        }
        return hasher.finalize()
    }

    /// Folds the server's copy into the local one. Unlocks are a union and
    /// counters take the max, matching how `sync_progress` merges stats, so
    /// syncing from a device that is behind never removes anything.
    ///
    /// The weekly streak-freeze allowance is deliberately left alone. It is a
    /// spendable Pro benefit, not a record of something earned, and taking the
    /// max would refill it by signing in on a second device.
    @MainActor func merge(into progress: AchievementProgress) {
        let combined = Set(progress.unlockedAchievements).union(unlocked)
        if combined.count != progress.unlockedAchievements.count {
            progress.unlockedAchievements = Array(combined).sorted()
        }
        progress.firstHintWinCount = max(progress.firstHintWinCount, first_hint_win_count)

        for (category, remote) in category_stats {
            let local = progress.categoryStats[category]
            progress.categoryStats[category] = CategoryStat(
                totalCases: max(local?.totalCases ?? 0, remote.totalCases),
                wins: max(local?.wins ?? 0, remote.wins)
            )
        }
    }
}

/// The account's `leaderboard_entries` row, read back when restoring a
/// profile onto a new device. Read-only now: writes go through
/// LeaderboardService, which uses the server's checked RPCs.
nonisolated struct LeaderboardSyncRow: Decodable, Sendable {
    let user_id: String
    let display_name: String
    let school_id: String
    let school_name: String
    let state: String
    let country: String
    let is_international: Bool
    let visibility: String
    let legacy_player_id: String?

    /// The profile fields the server row mirrors. Scores are left out: they
    /// reach the row through player_progress, not from here.
    @MainActor static func profileSignature(_ profile: LeaderboardProfile) -> Int {
        var hasher = Hasher()
        hasher.combine(profile.playerID)
        hasher.combine(profile.displayName)
        hasher.combine(profile.schoolID)
        hasher.combine(profile.schoolName)
        hasher.combine(profile.visibilityLevelRaw)
        return hasher.finalize()
    }

    /// Restores the leaderboard identity on a device that has none, so a new
    /// phone keeps the player's school and display name instead of dropping
    /// them off the standings until they set it up again.
    @MainActor func makeProfile() -> LeaderboardProfile {
        LeaderboardProfile(
            playerID: legacy_player_id.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString,
            displayName: display_name,
            schoolID: school_id,
            schoolName: school_name,
            state: state,
            country: country,
            isInternational: is_international,
            visibilityLevel: LeaderboardVisibility(rawValue: visibility) ?? .schoolOnly
        )
    }
}

struct RemoteProgress: Decodable {
    let gamesPlayed: Int
    let gamesWon: Int
    let totalScore: Int
    let currentStreak: Int
    let maxStreak: Int
    let guessDistribution: [Int]
    let completedCaseIDs: [String]
    let lastPlayedDate: Date?

    /// The day the daily case was last completed, "yyyy-MM-dd".
    ///
    /// Was missing here entirely — the snapshot pushed it up and nothing
    /// brought it back. Harmless while the phone was the only thing that could
    /// play, because the device set it locally. The moment the web could finish
    /// a daily, it stopped being harmless: streak, totals and case history all
    /// synced, so the phone knew the case had been played, and still offered
    /// the Daily Case button because `hasPlayedDailyCaseToday()` reads this one
    /// field and this one field alone.
    let lastDailyCasePlayed: String?

    enum CodingKeys: String, CodingKey {
        case gamesPlayed = "games_played"
        case gamesWon = "games_won"
        case totalScore = "total_score"
        case currentStreak = "current_streak"
        case maxStreak = "max_streak"
        case guessDistribution = "guess_distribution"
        case completedCaseIDs = "completed_case_ids"
        case lastPlayedDate = "last_played_date"
        case lastDailyCasePlayed = "last_daily_case_played"
    }
}
