//
//  ReasoningStore.swift
//  Rounds
//
//  Loads the Reasoning Fingerprint and today's Rounds Rx set from the same
//  server data the web reads (rounds-web lib/fingerprint-server.ts and
//  lib/rx-server.ts), then builds them with the shared rules:
//
//  | Input                | Server                                   |
//  |----------------------|------------------------------------------|
//  | Case history         | `case_history` (own rows, newest 2000)   |
//  | Play log aggregates  | `my_reasoning_attempts(300)`             |
//  | Weak Spots topics    | `weak_spots(5)`                          |
//  | Case pool            | `cases` where published (2000)           |
//  | Free Rx use          | `my_rx_allowance` (proposed, see below)  |
//
//  The web reads free Rx use straight from `play_events` with the service
//  role. Players can't read that table, so the phone needs a small
//  `my_rx_allowance` function on the server. Until it exists the call fails
//  and the meter is simply hidden: the web's meter informs, it never blocks.
//

import Foundation
import Observation
import Supabase

@Observable
@MainActor
final class ReasoningStore {
    static let shared = ReasoningStore()

    enum State: Equatable {
        case idle, loading, loaded, failed
    }

    private(set) var state: State = .idle
    private(set) var rx: RxSet?
    /// Nil for Pro, and when the server can't say (meter hidden).
    private(set) var allowance: RoundsRx.FreeUse?
    var fingerprint: Fingerprint? { rx?.fingerprint }
    /// When the player opted in to daily Rx practice (`profiles.rx_training_since`).
    /// Nil = not training: today's set stays out of Training Ground's Today.
    private(set) var trainingSince: Date?
    var isTraining: Bool { trainingSince != nil }

    /// The published pool rarely changes; read it once per launch.
    private var casePool: [RxSet.CaseRow]?
    private var lastLoaded: Date?

    private init() {}

    // MARK: Switches

    /// `app_config` switches, shipped dark per PLATFORM_CONTRACT rule 4.
    /// DEBUG builds always show both, as Rapid Fire does.
    static var fingerprintEnabled: Bool {
        #if DEBUG
        return true
        #else
        return ServerConfig.shared.bool("enable_reasoning_fingerprint", default: false)
        #endif
    }

    static var rxEnabled: Bool {
        #if DEBUG
        return true
        #else
        return ServerConfig.shared.bool("enable_rounds_rx", default: false)
        #endif
    }

    // MARK: Load

    /// Reloads unless a load finished in the last few seconds (a sheet
    /// closing and the card reappearing would otherwise ask twice).
    func refresh(force: Bool = false) async {
        if state == .loading { return }
        if !force, let lastLoaded, Date().timeIntervalSince(lastLoaded) < 5 { return }

        #if DEBUG
        if let sample = ReasoningSample.current {
            rx = sample.rx
            allowance = sample.allowance
            if !sampleTrainingSet { trainingSince = sample.training ? Date().addingTimeInterval(-3 * 86_400) : nil }
            state = .loaded
            lastLoaded = Date()
            return
        }
        #endif

        if rx == nil { state = .loading }
        // A case just finished on this phone should count: send it first.
        await CasePlayRecorder.shared.flush()
        await PlayEventRecorder.shared.flush()

        guard AccountManager.shared.isReady,
              let uid = AccountManager.shared.authUserID?.uuidString.lowercased() else {
            state = rx == nil ? .failed : .loaded
            return
        }
        let client = AccountManager.shared.supabase
        do {
            async let historyRows = Self.history(client)
            async let attemptRows = Self.attempts(client)
            async let weak = Self.weakTopics(client)
            async let pool = loadPool(client)
            async let since = Self.trainingSince(client, uid: uid)
            let history = try await historyRows
            let fp = Fingerprint.build(history: history, attempts: (try? await attemptRows) ?? [])
            let set = RxSet.build(fingerprint: fp, history: history, weakTopics: await weak,
                                  cases: try await pool, userID: uid, day: LocalDay.key(),
                                  dayStart: Calendar.current.startOfDay(for: Date()))
            rx = set
            trainingSince = await since
            allowance = SubscriptionManager.shared.isProUser ? nil : await Self.allowance(client)
            state = .loaded
            lastLoaded = Date()
        } catch {
            print("⚠️ reasoning load failed: \(error.localizedDescription)")
            state = rx == nil ? .failed : .loaded
        }
    }

    // MARK: Server reads

    private nonisolated struct HistoryRow: Decodable, Sendable {
        let case_id: String
        let category: String?
        let difficulty: Int?
        let was_correct: Bool?
        let guess_count: Int?
        let hints_used: Int?
        let play_mode: String?
        let played_at: String
    }

    private static func history(_ client: SupabaseClient) async throws -> [PlayedCase] {
        let rows: [HistoryRow] = try await client
            .from("case_history")
            .select("case_id, category, difficulty, was_correct, guess_count, hints_used, play_mode, played_at")
            .order("played_at", ascending: false)
            .limit(2000)
            .execute()
            .value
        return rows.compactMap { r in
            guard let at = SyncTime.date(from: r.played_at) else { return nil }
            return PlayedCase(caseID: r.case_id.lowercased(), category: r.category ?? "",
                              difficulty: r.difficulty ?? 3, wasCorrect: r.was_correct ?? false,
                              guessCount: r.guess_count ?? 0, hintsUsed: r.hints_used ?? 0,
                              playMode: r.play_mode, playedAt: at)
        }
    }

    private nonisolated struct AttemptRow: Decodable, Sendable {
        let attempt_id: String
        let outcome: String
        let won: Bool?
        let guesses: Int?
        let answer_changes: Int?
        let hints_revealed: Int?
        let hints_at_first_guess: Int?
        let first_guess_ms: Int?
        let total_ms: Int?
        let first_guess_correct: Bool?
    }

    private static func attempts(_ client: SupabaseClient) async throws -> [AttemptSignal] {
        let rows: [AttemptRow] = try await client
            .rpc("my_reasoning_attempts", params: ["p_limit": AnyJSON.integer(300)])
            .execute()
            .value
        return rows.map { r in
            AttemptSignal(attemptID: r.attempt_id, outcome: AttemptSignal.Outcome(rawValue: r.outcome) ?? .open,
                          won: r.won, guesses: r.guesses ?? 0, answerChanges: r.answer_changes ?? 0,
                          hintsRevealed: r.hints_revealed ?? 0, hintsAtFirstGuess: r.hints_at_first_guess,
                          firstGuessMs: r.first_guess_ms, totalMs: r.total_ms,
                          firstGuessCorrect: r.first_guess_correct)
        }
    }

    private nonisolated struct WeakRow: Decodable, Sendable { let topic: String? }

    private static func weakTopics(_ client: SupabaseClient) async -> [String] {
        let rows: [WeakRow]? = try? await client
            .rpc("weak_spots", params: ["p_limit": AnyJSON.integer(5)])
            .execute()
            .value
        return (rows ?? []).compactMap(\.topic).filter { !$0.isEmpty }
    }

    private nonisolated struct CaseRowDTO: Decodable, Sendable {
        let id: String
        let category: String?
        let difficulty: Int?
        let hints: [String]?
    }

    private func loadPool(_ client: SupabaseClient) async throws -> [RxSet.CaseRow] {
        if let casePool { return casePool }
        do {
            let rows: [CaseRowDTO] = try await client
                .from("cases")
                .select("id, category, difficulty, hints")
                .eq("is_published", value: true)
                .limit(2000)
                .execute()
                .value
            let pool = rows.map {
                RxSet.CaseRow(id: $0.id.lowercased(), category: $0.category ?? "",
                              difficulty: $0.difficulty ?? 3, hintCount: $0.hints?.count ?? 0)
            }
            casePool = pool
            return pool
        } catch {
            // Offline: the library on the phone is the same published set,
            // as of its last refresh.
            let local = CaseStore.shared.cases.map {
                RxSet.CaseRow(id: $0.id.uuidString.lowercased(), category: $0.category,
                              difficulty: $0.difficulty, hintCount: $0.hints.count)
            }
            if local.isEmpty { throw error }
            return local
        }
    }

    // MARK: Daily practice opt-in

    #if DEBUG
    private var sampleTrainingSet = false
    #else
    private let sampleTrainingSet = false
    #endif

    /// Turns daily Rx practice on or off through `set_rx_training`, the same
    /// server function the web calls. Updates at once; puts it back if the
    /// server says no. Returns whether it saved.
    @discardableResult
    func setTraining(_ on: Bool) async -> Bool {
        let before = trainingSince
        trainingSince = on ? (before ?? Date()) : nil
        AnalyticsManager.shared.track(on ? "rx_training_on" : "rx_training_off",
                                      properties: ["trait": rx?.plan?.trait.rawValue ?? ""])
        #if DEBUG
        if ReasoningSample.current != nil { sampleTrainingSet = true; return true }
        #endif
        guard AccountManager.shared.isReady else { trainingSince = before; return false }
        do {
            let saved: Date? = try await AccountManager.shared.supabase
                .rpc("set_rx_training", params: ["p_on": AnyJSON.bool(on)])
                .execute()
                .value
            trainingSince = saved
            return (saved != nil) == on
        } catch {
            print("⚠️ set_rx_training failed: \(error.localizedDescription)")
            trainingSince = before
            return false
        }
    }

    private nonisolated struct TrainingRow: Decodable, Sendable {
        let rx_training_since: Date?
    }

    /// Nil when not opted in, or when it can't be read (then Today simply
    /// leaves Rx out, which is the safe side).
    private static func trainingSince(_ client: SupabaseClient, uid: String) async -> Date? {
        let rows: [TrainingRow]? = try? await client
            .from("profiles")
            .select("rx_training_since")
            .eq("id", value: uid)
            .limit(1)
            .execute()
            .value
        return rows?.first?.rx_training_since ?? nil
    }

    private nonisolated struct AllowanceRow: Decodable, Sendable {
        let comebacks: Int
        let days: Int
    }

    /// Nil when the server function isn't there yet (meter hidden).
    private static func allowance(_ client: SupabaseClient) async -> RoundsRx.FreeUse? {
        let minutes = TimeZone.current.secondsFromGMT() / 60
        let rows: [AllowanceRow]? = try? await client
            .rpc("my_rx_allowance", params: ["p_offset_minutes": AnyJSON.integer(minutes)])
            .execute()
            .value
        guard let row = rows?.first else { return nil }
        return RoundsRx.FreeUse(comebacks: row.comebacks, days: row.days)
    }
}

// MARK: - DEBUG sample data

#if DEBUG
/// Launch with `-reasoningSample` for screenshots without touching the
/// server (`-reasoningSampleFree` also shows the free-use meter, which a
/// DEBUG build's automatic Pro would hide; `-reasoningSampleLocked` shows the
/// not-yet-unlocked state).
enum ReasoningSample {
    /// `-rxNotTraining` shows the not-yet-opted-in state.
    static var current: (rx: RxSet, allowance: RoundsRx.FreeUse?, training: Bool)? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-reasoningSampleLocked") {
            let fp = Fingerprint.build(history: Array(history.prefix(3)), attempts: [])
            return (RxSet(fingerprint: fp, trait: nil, slots: [], focus: [], done: 0, met: 0),
                    RoundsRx.FreeUse(comebacks: 0, days: 0), false)
        }
        guard args.contains("-reasoningSample") || args.contains("-reasoningSampleFree") else { return nil }
        let fp = Fingerprint.build(history: history, attempts: attempts)
        let plan = RoundsRx.plan(fp.growth?.key ?? .patience)
        let played: [RxSlot.Play?] = [
            RxSlot.Play(wasCorrect: true, hintsUsed: 3, guessCount: 1, met: true),
            RxSlot.Play(wasCorrect: true, hintsUsed: 2, guessCount: 3, met: false),
            nil,
        ]
        let categories = ["Cardiology", "Nephrology", "Endocrinology"]
        let slots = (0..<3).map { i in
            RxSlot(caseID: "sample-\(i)", category: categories[i], difficulty: 2 + i, play: played[i])
        }
        let set = RxSet(fingerprint: fp, trait: plan.trait, slots: slots, focus: ["Cardiology", "Nephrology"],
                        done: 2, met: 1)
        let free = args.contains("-reasoningSampleFree") ? RoundsRx.FreeUse(comebacks: 1, days: 2) : nil
        return (set, free, !args.contains("-rxNotTraining"))
    }

    private static let history: [PlayedCase] = (0..<24).map { i in
        PlayedCase(caseID: "s\(i)", category: ["Cardiology", "Neurology", "Nephrology"][i % 3],
                   difficulty: 3, wasCorrect: i % 4 != 0, guessCount: i % 3 == 0 ? 1 : 2,
                   hintsUsed: 1 + i % 3, playMode: i % 6 == 0 ? "rapid_fire" : "random",
                   playedAt: Date().addingTimeInterval(Double(-86_400 * (i + 1))))
    }

    private static let attempts: [AttemptSignal] = (0..<12).map { i in
        AttemptSignal(attemptID: "a\(i)", outcome: i % 5 == 0 ? .abandoned : .completed, won: i % 3 != 0,
                      guesses: 2, answerChanges: 1, hintsRevealed: 1, hintsAtFirstGuess: i % 2 == 0 ? 1 : 2,
                      firstGuessMs: 14_000 + i * 2_500, totalMs: 60_000, firstGuessCorrect: i % 3 != 0)
    }
}
#endif
