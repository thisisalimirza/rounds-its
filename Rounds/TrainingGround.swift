//
//  TrainingGround.swift
//  Rounds
//
//  The Training Ground: spaced-repetition review of cases the player got
//  wrong. The schedule is never stored. Both apps replay it from two sources
//  with the same pure function (TrainingGroundScheduler):
//
//    1. Case history (Daily / Random / Browse plays, web plays merged in).
//    2. The review log: one row per Training Ground review, kept here as a
//       JSON file (works offline) and in `public.case_reviews` (shared with
//       the web). Rows carry a client-made UUID, so a retry, the offline queue
//       or two devices can never count a review twice.
//
//  Reviews are practice: they never touch score, streak, history, Weak Spots,
//  leaderboards or record_case_play. They are free for everyone.
//
//  Behind `app_config.enable_training_ground` (PLATFORM_CONTRACT rule 4).
//

import Foundation
import Observation
import SwiftData
import Supabase

// MARK: - Review log

@Observable
@MainActor
final class TrainingReviewLog {
    static let shared = TrainingReviewLog()

    struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let caseID: UUID
        let grade: Int
        let reviewedAt: Date
        /// The account this review was sent under (lower-cased), or nil while
        /// waiting. After the account changes, reviews are offered again under
        /// the new one; rows the server already holds under the old account
        /// stay there (moving them is claim_anonymous_account's job).
        var uploadedFor: String?
    }

    private(set) var entries: [Entry] = []
    @ObservationIgnored private var isFlushing = false
    /// DEBUG sample data: keep reviews in memory only, never on disk or server.
    @ObservationIgnored private let inMemoryOnly = TrainingGround.isSampleMode

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TrainingGround", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("reviews.json")
    }

    private init() {
        guard !inMemoryOnly,
              let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = saved
    }

    var reviews: [TrainingGroundScheduler.Review] {
        entries.compactMap { e in
            TrainingGroundScheduler.Grade(rawValue: e.grade).map {
                TrainingGroundScheduler.Review(caseID: e.caseID, at: e.reviewedAt, grade: $0)
            }
        }
    }

    /// Logs one finished review and starts an upload.
    func add(caseID: UUID, grade: TrainingGroundScheduler.Grade, at date: Date = Date()) {
        entries.append(Entry(id: UUID(), caseID: caseID, grade: grade.rawValue, reviewedAt: date, uploadedFor: nil))
        persist()
        Task { await flush() }
    }

    // MARK: Server

    private struct Row: Codable, Sendable {
        let id: String
        let user_id: String?
        let case_id: String
        let grade: Int
        let reviewed_at: String
    }

    /// Uploads reviews the server hasn't got. Fails quietly and retries on
    /// the next call (the table may not exist yet; nothing is lost).
    func flush() async {
        guard !inMemoryOnly, !isFlushing,
              AccountManager.shared.isReady,
              let userID = AccountManager.shared.authUserID else { return }
        let uid = userID.uuidString.lowercased()
        let waiting = entries.filter { $0.uploadedFor != uid }
        guard !waiting.isEmpty else { return }
        isFlushing = true
        defer { isFlushing = false }

        let rows = waiting.map {
            Row(id: $0.id.uuidString.lowercased(), user_id: uid,
                case_id: $0.caseID.uuidString.lowercased(), grade: $0.grade,
                reviewed_at: SyncTime.string(from: $0.reviewedAt))
        }
        do {
            try await AccountManager.shared.supabase
                .from("case_reviews")
                .upsert(rows, onConflict: "id", returning: .minimal, ignoreDuplicates: true)
                .execute()
            let sent = Set(waiting.map(\.id))
            for i in entries.indices where sent.contains(entries[i].id) { entries[i].uploadedFor = uid }
            persist()
        } catch {
            print("⚠️ case_reviews upload waiting: \(error.localizedDescription)")
        }
    }

    /// Brings down reviews made on the web or another device.
    func pull() async {
        guard !inMemoryOnly,
              AccountManager.shared.isReady,
              let userID = AccountManager.shared.authUserID else { return }
        let client = AccountManager.shared.supabase
        var fetched: [Row] = []
        do {
            let page = 1000
            var from = 0
            while true {
                let rows: [Row] = try await client
                    .from("case_reviews")
                    .select("id,case_id,grade,reviewed_at")
                    .eq("user_id", value: userID.uuidString.lowercased())
                    .order("reviewed_at")
                    .range(from: from, to: from + page - 1)
                    .execute()
                    .value
                fetched += rows
                if rows.count < page { break }
                from += page
            }
        } catch {
            print("⚠️ case_reviews pull skipped: \(error.localizedDescription)")
            return
        }
        let known = Set(entries.map { $0.id.uuidString.lowercased() })
        var added = false
        for row in fetched where !known.contains(row.id.lowercased()) {
            guard let id = UUID(uuidString: row.id), let caseID = UUID(uuidString: row.case_id),
                  (1...4).contains(row.grade), let at = SyncTime.date(from: row.reviewed_at) else { continue }
            entries.append(Entry(id: id, caseID: caseID, grade: row.grade, reviewedAt: at,
                                 uploadedFor: userID.uuidString.lowercased()))
            added = true
        }
        if added { persist() }
    }

    /// Account deleted: forget this player's reviews on this phone.
    func reset() {
        entries.removeAll()
        persist()
    }

    private func persist() {
        guard !inMemoryOnly, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Glue between SwiftData and the scheduler

@MainActor
enum TrainingGround {
    /// `app_config.enable_training_ground`. Always on in DEBUG builds.
    static var isEnabled: Bool {
        #if DEBUG
        return true
        #else
        return ServerConfig.shared.bool("enable_training_ground", default: false)
        #endif
    }

    /// `-trainingGroundSample` (DEBUG only): the hub opens at launch with a
    /// made-up history built from real library cases. Nothing is saved or sent.
    static var isSampleMode: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-trainingGroundSample")
        #else
        return false
        #endif
    }

    static func library() -> [UUID: MedicalCase] {
        Dictionary(CaseLibrary.getSampleCases().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    static func plays(from history: [CaseHistoryEntry]) -> [TrainingGroundScheduler.Play] {
        if isSampleMode { return SampleData.plays }
        return history.map {
            TrainingGroundScheduler.Play(caseID: $0.caseID, at: $0.playedAt, won: $0.wasCorrect,
                                         guessCount: $0.guessCount, hintsUsed: $0.hintsUsed)
        }
    }

    static func deck(history: [CaseHistoryEntry], library: [UUID: MedicalCase]) -> [TrainingGroundScheduler.Card] {
        TrainingGroundScheduler.buildDeck(
            plays: plays(from: history),
            reviews: TrainingReviewLog.shared.reviews,
            library: library.mapValues(\.category)
        )
    }

    static func deck(context: ModelContext) -> [TrainingGroundScheduler.Card] {
        let history = (try? context.fetch(FetchDescriptor<CaseHistoryEntry>())) ?? []
        return deck(history: history, library: library())
    }

    static var startOfToday: Date { Calendar.current.startOfDay(for: Date()) }

    /// The next due case for a review session, skipping ones already done in it.
    static func nextDueCase(context: ModelContext, skipping done: Set<UUID>) -> MedicalCase? {
        let lib = library()
        return TrainingGroundScheduler.dueCards(deck(context: context), startOfToday: startOfToday)
            .first { !done.contains($0.caseID) }
            .flatMap { lib[$0.caseID] }
    }

    /// Logs a finished review and returns how many days until the case is back.
    static func recordReview(caseID: UUID, won: Bool, guessCount: Int, hintsUsed: Int,
                             context: ModelContext) -> Int {
        let grade = TrainingGroundScheduler.grade(won: won, guessCount: guessCount, hintsUsed: hintsUsed)
        TrainingReviewLog.shared.add(caseID: caseID, grade: grade)
        AnalyticsManager.shared.track("training_review_finished", properties: [
            "case_id": caseID.uuidString, "won": won, "grade": grade.rawValue,
        ])
        guard let card = deck(context: context).first(where: { $0.caseID == caseID }) else { return 1 }
        return max(1, daysFromToday(to: card.state.dueAt))
    }

    /// Whole local calendar days from today to `date` (0 = today).
    static func daysFromToday(to date: Date) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day ?? 0
    }

    /// "Missed 9 days ago": why a case is back. Shared by the hub, the
    /// schedule screen and the review banner so they always agree.
    static func missedLine(_ card: TrainingGroundScheduler.Card) -> String {
        guard let lapse = card.state.lastLapseAt else { return "Coming back" }
        switch -daysFromToday(to: lapse) {
        case ..<1: return "Missed today"
        case 1: return "Missed yesterday"
        case let n: return "Missed \(n) days ago"
        }
    }

    // MARK: DEBUG sample data

    @MainActor
    enum SampleData {
        /// A believable few weeks of play over real library cases: misses at
        /// different ages, some already reviewed, a couple mastered.
        static let plays: [TrainingGroundScheduler.Play] = {
            let cases = CaseLibrary.getSampleCases()
            guard cases.count >= 16 else { return [] }
            let now = Date()
            func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
            let picks = stride(from: 3, to: cases.count, by: max(1, cases.count / 16)).prefix(14).map { cases[$0] }
            var out: [TrainingGroundScheduler.Play] = []
            // (days ago of the miss, then later wins as (days ago, guesses, clues))
            let shapes: [(Double, [(Double, Int, Int)])] = [
                (3.2, []), (4.1, []), (5.5, []), (9, [(5.8, 2, 2)]),
                (2.1, []), (12, [(8.9, 1, 3)]), (6, [(2.5, 3, 4)]),
                (20, [(16.5, 2, 2), (12, 1, 2)]), (1, []), (15, [(11.8, 1, 1)]),
                (40, [(36, 1, 1), (30, 1, 1), (14, 1, 1)]), (60, [(56, 1, 1), (45, 1, 2), (20, 1, 1)]),
                (7.4, [(4.2, 4, 5)]), (0.3, []),
            ]
            for (c, shape) in zip(picks, shapes) {
                out.append(.init(caseID: c.id, at: ago(shape.0), won: false, guessCount: 5, hintsUsed: 5))
                for win in shape.1 {
                    out.append(.init(caseID: c.id, at: ago(win.0), won: true, guessCount: win.1, hintsUsed: win.2))
                }
            }
            return out
        }()
    }
}
