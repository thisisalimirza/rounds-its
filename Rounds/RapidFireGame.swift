//
//  RapidFireGame.swift
//  Rounds
//
//  Rapid Fire: sixty seconds, as many diagnoses as you can make. A port of
//  the web mode (rounds-web: lib/game/rapid-fire.ts, app/app/play/rapid/*),
//  which is the source of truth for every rule and number in this file.
//
//  Three pieces, none of them UI:
//    * RapidFireRules — constants and scoring (rapid-fire.ts).
//    * RapidFireDeck  — which cases a run plays: the shared daily set, a
//                       shuffled run, or a focused one (lib/game/cases.ts).
//    * RapidFireGame  — the run's state machine (RapidFire.tsx).
//    * RapidFireSaver — record_rapid_fire_run_v2, with retries and a small
//                       persisted queue (actions.ts).
//
//  What this file deliberately does NOT do: write CaseHistoryEntry,
//  MissedItem or PlayerStats. The RPC writes case_history (play_mode
//  'rapid_fire') and missed_items (source 'rapidFire') on the server, and the
//  sync code pulls them down. A local copy would be counted twice. A run
//  never moves the daily streak, on either app.
//

import Foundation
import CryptoKit
import Observation
import Supabase

// MARK: - Rules (lib/game/rapid-fire.ts)

enum RapidFireRules {
    static let durationMs = 60_000
    static let guessesPerCase = 2
    /// Hint 1 is free; up to this many more can be revealed per case.
    static let extraHints = 2
    /// How long a missed answer stays on screen before the next case.
    static let revealMs = 1_100
    /// Cases served per run (page.tsx asks for 40 in every mode).
    static let runSize = 40

    private static let base = 100
    private static let speedMax = 50.0
    private static let speedWindowMs = 10_000.0
    private static let hintCost = 25
    private static let streakStep = 10
    private static let streakCap = 5

    /// actions.ts clamps each case's time to this range before scoring.
    static let minCaseMs = 300
    /// actions.ts refuses a run whose case times add up to more than this.
    static let maxTotalMs = durationMs + 15_000

    /// Points for one case. `streakBefore` is consecutive correct answers before it.
    static func caseScore(correct: Bool, ms: Int, extraHints: Int, streakBefore: Int) -> Int {
        guard correct else { return 0 }
        // Math.round on a non-negative number: halves go up, which is what
        // .toNearestOrAwayFromZero does there. Negatives are clamped to 0 by
        // the max either way.
        let raw = speedMax * (1 - Double(ms) / speedWindowMs)
        let speed = max(0, Int(raw.rounded(.toNearestOrAwayFromZero)))
        let hints = hintCost * min(Self.extraHints, max(0, extraHints))
        let streak = streakStep * min(streakCap, max(0, streakBefore))
        return max(10, base + speed - hints) + streak
    }

    static func clampMs(_ ms: Int) -> Int { max(minCaseMs, min(durationMs, ms)) }

    static func summarize(_ results: [RapidResult]) -> RapidSummary {
        var streak = 0
        var bestStreak = 0
        var score = 0
        var correct = 0
        var perCase: [Int] = []
        perCase.reserveCapacity(results.count)
        for r in results {
            let points = caseScore(correct: r.correct, ms: r.ms, extraHints: r.extraHints, streakBefore: streak)
            if r.correct {
                streak += 1
                correct += 1
                bestStreak = max(bestStreak, streak)
            } else {
                streak = 0
            }
            score += points
            perCase.append(points)
        }
        return RapidSummary(score: score, correct: correct, attempted: results.count,
                            bestStreak: bestStreak, perCase: perCase)
    }
}

nonisolated struct RapidResult: Identifiable, Equatable, Sendable {
    /// Client-made id for the case_history row, so a retried save cannot double-log.
    let entryID: UUID
    let caseID: UUID
    let correct: Bool
    /// Time spent on this case, clamped to 300...60000 like actions.ts.
    let ms: Int
    let extraHints: Int
    /// What was typed on this case, in order.
    let guesses: [String]
    /// The clock ran out while this case was still open.
    let timedOut: Bool
    let playedAt: Date

    var id: UUID { entryID }
}

nonisolated struct RapidSummary: Equatable, Sendable {
    let score: Int
    let correct: Int
    let attempted: Int
    let bestStreak: Int
    let perCase: [Int]

    static let empty = RapidSummary(score: 0, correct: 0, attempted: 0, bestStreak: 0, perCase: [])
}

/// A stored run: the personal best, or today's ranked daily.
nonisolated struct RapidBest: Codable, Equatable, Sendable {
    let score: Int
    let correct: Int
}

// MARK: - Modes

enum RapidFireMode: String, CaseIterable, Identifiable, Sendable {
    case daily, random, focus
    var id: String { rawValue }

    /// The value record_rapid_fire_run_v2 takes as p_mode.
    var serverMode: String {
        switch self {
        case .daily: return "daily"
        case .random: return "open"
        case .focus: return "filtered"
        }
    }

    var title: String {
        switch self {
        case .daily: return "Daily"
        case .random: return "Random"
        case .focus: return "Focus"
        }
    }

    var symbol: String {
        switch self {
        case .daily: return "calendar"
        case .random: return "shuffle"
        case .focus: return "scope"
        }
    }
}

/// What a Focus run is narrowed to. `key` is the web's filter string
/// (`specialty:<name>` or `clerkship:<key>`), saved as p_filter.
struct RapidFireFocus: Hashable, Sendable {
    let key: String
    let label: String
    let categories: [String]
}

/// lib/clerkships.ts. The only place the clerkship mapping lives on the web;
/// copied as is.
enum RapidFireClerkships {
    struct Clerkship: Sendable {
        let key: String
        let label: String
        let specialties: [String]
    }

    static let all: [Clerkship] = [
        .init(key: "im", label: "Internal Medicine", specialties: ["Cardiology", "Pulmonology", "Nephrology", "Gastroenterology", "Endocrinology", "Hematology", "Rheumatology", "Infectious Disease", "Oncology", "Critical Care", "Immunology", "Toxicology"]),
        .init(key: "surgery", label: "Surgery", specialties: ["Vascular", "Urology", "Orthopedics", "ENT", "Ophthalmology", "Critical Care"]),
        .init(key: "peds", label: "Pediatrics", specialties: ["Pediatrics", "Genetics"]),
        .init(key: "obgyn", label: "OB/GYN", specialties: ["Obstetrics & Gynecology"]),
        .init(key: "psych", label: "Psychiatry", specialties: ["Psychiatry"]),
        .init(key: "neuro", label: "Neurology", specialties: ["Neurology"]),
        .init(key: "fm", label: "Family Medicine", specialties: ["Dermatology", "Endocrinology", "Infectious Disease", "Nutrition", "Pharmacology", "ENT", "Ophthalmology"]),
        .init(key: "foundations", label: "Foundations", specialties: ["Biochemistry", "Pharmacology", "Genetics", "Immunology", "Nutrition"]),
    ]

    /// Smallest pool worth a sixty-second run (it cycles if you outpace it).
    static let minFocusPool = 6

    static func categoryParts(_ category: String) -> [String] {
        category.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func contains(_ clerkship: Clerkship, category: String) -> Bool {
        categoryParts(category).contains { clerkship.specialties.contains($0) }
            || clerkship.specialties.contains(category)
    }
}

struct RapidFireFocusOptions: Sendable {
    struct Clerkship: Identifiable, Sendable { let key: String; let label: String; let count: Int; let categories: [String]; var id: String { key } }
    struct Specialty: Identifiable, Sendable { let name: String; let count: Int; var id: String { name } }

    let clerkships: [Clerkship]
    let specialties: [Specialty]

    func focus(specialty name: String) -> RapidFireFocus {
        RapidFireFocus(key: "specialty:\(name)", label: name, categories: [name])
    }

    func focus(clerkship c: Clerkship) -> RapidFireFocus {
        RapidFireFocus(key: "clerkship:\(c.key)", label: c.label, categories: c.categories)
    }
}

// MARK: - Deck (lib/game/cases.ts)

enum RapidFireDeck {
    /// MedicalCase pads short hint lists to five with this line. It is not a
    /// clue, so it never counts as one here.
    private static let paddingHint = "Additional clue coming soon"

    /// The case's real clues, in order.
    static func hints(of medicalCase: MedicalCase) -> [String] {
        medicalCase.hints.filter {
            let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && t != paddingHint
        }
    }

    /// The web's `(r.hints ?? []).length > 0`: any hint that isn't padding.
    static func isPlayable(_ medicalCase: MedicalCase) -> Bool {
        medicalCase.hints.contains { $0 != paddingHint }
    }

    /// Ids exactly as Postgres prints a uuid: lowercase, hyphenated.
    static func serverID(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// Rapid Fire's day: the America/New_York date, the same for every player
    /// (`rapidFireDay` on the web, `rapid_fire_today()` in Postgres).
    static func rapidDay(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/New_York")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func seedKey(day: String, id: String) -> String {
        SHA256.hash(data: Data("rapid:\(day):\(id)".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// The day's shared set (`getSeededRapidCases`). Every published case is
    /// ordered by sha256("rapid:<day>:<id>") as lowercase hex, ascending; the
    /// first count+10 are kept; cases with no hints are dropped; then the
    /// first `count`. The order of those steps matters: the hint filter runs
    /// after the cut to 50, not before.
    static func daily(day: String, from library: [MedicalCase], count: Int = RapidFireRules.runSize) -> [MedicalCase] {
        var byID: [String: MedicalCase] = [:]
        for c in library { byID[serverID(c.id)] = c }
        let order = byID.keys
            .map { (id: $0, k: seedKey(day: day, id: $0)) }
            .sorted { $0.k < $1.k }
            .prefix(count + 10)
            .map(\.id)
        return Array(order.compactMap { byID[$0] }.filter { isPlayable($0) }.prefix(count))
    }

    /// A shuffled run (`getRapidFireCases`).
    static func random<G: RandomNumberGenerator>(from library: [MedicalCase], count: Int = RapidFireRules.runSize,
                                                 using rng: inout G) -> [MedicalCase] {
        Array(library.filter { isPlayable($0) }.shuffled(using: &rng).prefix(count))
    }

    /// A shuffled run narrowed to some specialties, exact category names
    /// (`getFocusedRapidCases`).
    static func focused<G: RandomNumberGenerator>(_ categories: [String], from library: [MedicalCase],
                                                  count: Int = RapidFireRules.runSize,
                                                  using rng: inout G) -> [MedicalCase] {
        guard !categories.isEmpty else { return [] }
        let wanted = Set(categories.prefix(60))
        return Array(library.filter { wanted.contains($0.category) && isPlayable($0) }
            .shuffled(using: &rng).prefix(count))
    }

    /// The focus picker's choices (page.tsx + `getCategoryCounts`).
    static func focusOptions(from library: [MedicalCase]) -> RapidFireFocusOptions {
        var counts: [String: Int] = [:]
        for c in library {
            let category = c.category.trimmingCharacters(in: .whitespacesAndNewlines)
            if !category.isEmpty { counts[category, default: 0] += 1 }
        }
        let clerkships = RapidFireClerkships.all.map { ck -> RapidFireFocusOptions.Clerkship in
            let inIt = counts.filter { RapidFireClerkships.contains(ck, category: $0.key) }
            return .init(key: ck.key, label: ck.label, count: inIt.values.reduce(0, +),
                         categories: inIt.keys.sorted())
        }.filter { $0.count >= RapidFireClerkships.minFocusPool }
        let specialties = counts
            .filter { $0.value >= RapidFireClerkships.minFocusPool && !$0.key.contains("/") }
            .map { RapidFireFocusOptions.Specialty(name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        return RapidFireFocusOptions(clerkships: clerkships, specialties: specialties)
    }
}

// MARK: - Game (RapidFire.tsx)

@MainActor
@Observable
final class RapidFireGame {
    enum Phase: Equatable { case ready, playing, done }
    enum Flash: Equatable { case right, wrong }

    enum SaveState: Equatable {
        case idle
        case saving
        /// The server's answer: best score after this run, and the mode it
        /// recorded ('daily_practice' when today's ranked run was already in).
        case saved(best: Int, mode: String)
        /// Couldn't reach the server after three tries; queued for later.
        case queued
        /// Refused before sending (same check as actions.ts).
        case notSaved
    }

    // Setup
    var mode: RapidFireMode = .daily
    var focus: RapidFireFocus? = nil

    // Run
    private(set) var phase: Phase = .ready
    private(set) var cases: [MedicalCase] = []
    private(set) var index = 0
    private(set) var results: [RapidResult] = []
    private(set) var summary: RapidSummary = .empty
    private(set) var remainingMs = RapidFireRules.durationMs
    private(set) var guessesLeft = RapidFireRules.guessesPerCase
    private(set) var extraHints = 0
    /// Set while a missed answer is on screen: that case is already recorded.
    private(set) var reveal: String? = nil
    private(set) var flash: Flash? = nil
    /// Bumped on every case change, so a view can key transitions on it.
    private(set) var caseToken = 0

    // The mode and focus the current run was started with.
    private(set) var runMode: RapidFireMode = .daily
    private(set) var runFocus: RapidFireFocus? = nil

    // Bests
    private(set) var personalBest: RapidBest? = nil
    /// The number to beat when this run started.
    private(set) var targetAtStart: RapidBest? = nil
    /// Today's ranked daily run, if already played.
    private(set) var dailyRanked: RapidBest? = nil
    private(set) var saveState: SaveState = .idle

    private var runID = UUID()
    private var deadline = Date.distantFuture
    private var caseStarted = Date()
    private var currentGuesses: [String] = []
    private var flashToken = 0
    /// play_events for the case on screen: one attempt per case, the same
    /// events as a normal case (rounds-web RapidFire.tsx). Its id is the
    /// case's history entry id, so case_history joins play_events.
    @ObservationIgnored private var attempt: PlayAttempt?

    private let library: @MainActor () -> [MedicalCase]
    private let now: @MainActor () -> Date
    private let saver: RapidFireSaver?

    init(library: @escaping @MainActor () -> [MedicalCase] = { CaseStore.shared.cases },
         now: @escaping @MainActor () -> Date = { Date() },
         saver: RapidFireSaver? = nil,
         saves: Bool = true) {
        self.library = library
        self.now = now
        // `saves: false` (with no saver) gives an engine that never touches
        // the network or UserDefaults, for tests and previews.
        self.saver = saver ?? (saves ? RapidFireSaver.shared : nil)
        if let saver {
            personalBest = saver.cachedPersonalBest()
            dailyRanked = saver.cachedDailyRanked(day: RapidFireDeck.rapidDay(now()))
        }
    }

    // MARK: Derived

    var current: MedicalCase? {
        guard !cases.isEmpty else { return nil }
        return cases[index % cases.count]
    }

    var currentHints: [String] { current.map(RapidFireDeck.hints(of:)) ?? [] }
    var hintsShown: Int { min(1 + extraHints, max(1, currentHints.count)) }
    var canRevealHint: Bool {
        phase == .playing && reveal == nil
            && extraHints < RapidFireRules.extraHints && 1 + extraHints < currentHints.count
    }

    /// Consecutive correct answers at the end of the run so far.
    var streak: Int {
        var s = 0
        for r in results.reversed() { if r.correct { s += 1 } else { break } }
        return s
    }

    var secondsLeft: Int { Int((Double(remainingMs) / 1000).rounded(.up)) }
    var fractionLeft: Double { Double(remainingMs) / Double(RapidFireRules.durationMs) }
    var isUrgent: Bool { secondsLeft <= 10 }

    @ObservationIgnored private var cachedFocusOptions: RapidFireFocusOptions? = nil

    /// The focus picker's choices, built once per game from the library.
    var focusOptions: RapidFireFocusOptions {
        if let cachedFocusOptions { return cachedFocusOptions }
        let built = RapidFireDeck.focusOptions(from: library())
        cachedFocusOptions = built
        return built
    }

    /// The deck the current setup would play.
    func makeDeck() -> [MedicalCase] {
        var rng = SystemRandomNumberGenerator()
        switch mode {
        case .daily: return RapidFireDeck.daily(day: RapidFireDeck.rapidDay(now()), from: library())
        case .random: return RapidFireDeck.random(from: library(), using: &rng)
        case .focus:
            guard let focus else { return [] }
            return RapidFireDeck.focused(focus.categories, from: library(), using: &rng)
        }
    }

    var canStart: Bool {
        phase != .playing && !(mode == .focus && focus == nil)
    }

    /// Ranked runs count toward the personal best; focus runs and daily
    /// replays never do (record_rapid_fire_run_v2).
    var runIsRanked: Bool {
        if case let .saved(_, savedMode) = saveState { return savedMode == "open" || savedMode == "daily" }
        switch runMode {
        case .random: return true
        case .focus: return false
        case .daily: return dailyRankedAtStart == nil
        }
    }
    private var dailyRankedAtStart: RapidBest? = nil

    // MARK: Loading bests

    /// Flushes any queued run, then reads the personal best and today's
    /// ranked daily from the server. Falls back to the cached values.
    func refreshFromServer() async {
        guard let saver else { return }
        await saver.flushPending()
        let day = RapidFireDeck.rapidDay(now())
        if let best = await saver.fetchPersonalBest() {
            if phase != .playing || personalBest == nil { personalBest = best }
        }
        if let ranked = await saver.fetchDailyRanked(day: day) {
            dailyRanked = ranked
        }
    }

    // MARK: Run

    /// Starts a run. Returns false when there is nothing to play.
    @discardableResult
    func start() -> Bool {
        guard canStart else { return false }
        let deck = makeDeck()
        guard !deck.isEmpty else { return false }
        cases = deck
        runMode = mode
        runFocus = mode == .focus ? focus : nil
        targetAtStart = personalBest
        dailyRankedAtStart = runMode == .daily ? dailyRanked : nil
        runID = UUID()
        results = []
        summary = .empty
        saveState = .idle
        index = 0
        guessesLeft = RapidFireRules.guessesPerCase
        extraHints = 0
        reveal = nil
        flash = nil
        currentGuesses = []
        let t = now()
        deadline = t.addingTimeInterval(Double(RapidFireRules.durationMs) / 1000)
        caseStarted = t
        remainingMs = RapidFireRules.durationMs
        caseToken &+= 1
        phase = .playing
        AnalyticsManager.shared.track("rapid_fire_started", properties: [
            "cases_available": deck.count,
            "mode": runMode.serverMode,
        ])
        openAttempt()
        return true
    }

    // MARK: Telemetry

    /// Opens the attempt for the case now on screen (`case_started`).
    /// Engines built without a saver (tests, previews) send nothing.
    private func openAttempt() {
        guard saver != nil, phase == .playing, let medicalCase = current else { attempt = nil; return }
        let a = PlayAttempt(caseID: medicalCase.id, mode: "rapid",
                            difficulty: medicalCase.difficulty, category: medicalCase.category)
        attempt = a
        a.emit("case_started", ["run_id": .id(runID), "case_index": .integer(index)])
    }

    /// Reads the clock. Call often (every ~100 ms) and when the app comes
    /// back to the foreground: the deadline is wall-clock time, so a
    /// backgrounded app does not buy extra time.
    func tick() {
        guard phase == .playing else { return }
        let left = max(0, Int((deadline.timeIntervalSince(now()) * 1000).rounded(.down)))
        remainingMs = left
        if left == 0 { finish() }
    }

    func revealHint() {
        guard canRevealHint else { return }
        attempt?.emit("hint_revealed", [
            "hint_index": .integer(extraHints + 1),
            "guesses_so_far": .integer(currentGuesses.count),
        ])
        extraHints = min(RapidFireRules.extraHints, extraHints + 1)
    }

    enum GuessOutcome: Equatable { case ignored, correct, wrong, missed }

    @discardableResult
    func submit(_ raw: String) -> GuessOutcome {
        let guess = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !guess.isEmpty, phase == .playing, reveal == nil, let medicalCase = current else { return .ignored }
        // The clock may have run out between ticks.
        if now() >= deadline { tick(); return .ignored }

        let previous = currentGuesses.last
        currentGuesses.append(guess)
        let isRight = medicalCase.isCorrectDiagnosis(guess)
        if let previous {
            attempt?.emit("answer_changed", [
                "from": .text(previous), "to": .text(guess),
                "guess_index": .integer(currentGuesses.count - 1),
            ])
        }
        attempt?.emit("guess_submitted", [
            "guess": .text(guess),
            "guess_index": .integer(currentGuesses.count - 1),
            "correct": .bool(isRight),
            "extra_hints": .integer(extraHints),
        ])
        if isRight {
            record(correct: true)
            setFlash(.right)
            nextCase()
            return .correct
        }
        setFlash(.wrong)
        if guessesLeft > 1 {
            guessesLeft -= 1
            return .wrong
        }
        record(correct: false)
        reveal = medicalCase.diagnosis
        let token = caseToken
        let run = runID
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(RapidFireRules.revealMs))
            guard let self, self.phase == .playing, self.runID == run, self.caseToken == token else { return }
            if self.now() < self.deadline { self.nextCase() } else { self.tick() }
        }
        return .missed
    }

    /// Leaves a run without saving it (the web equivalent is closing the tab).
    func abandon() {
        guard phase == .playing else { return }
        attempt?.end("case_abandoned", [
            "reason": .string("left"),
            "guesses_made": .integer(currentGuesses.count),
        ])
        attempt = nil
        phase = .ready
        reveal = nil
        runID = UUID()
    }

    private func record(correct: Bool, timedOut: Bool = false, at end: Date? = nil) {
        guard let medicalCase = current else { return }
        let stop = end ?? now()
        let ms = Int((stop.timeIntervalSince(caseStarted) * 1000).rounded(.down))
        // Closes this case's attempt as the recorded result, so its history
        // row carries the same id as its play_events (as on the web).
        var done: [String: AnyJSON] = [
            "won": .bool(correct),
            "guess_count": .integer(currentGuesses.count),
            "extra_hints": .integer(extraHints),
            "run_id": .id(runID),
        ]
        if timedOut { done["timed_out"] = .bool(true) }
        attempt?.end("case_completed", done)
        let r = RapidResult(
            entryID: attempt?.id ?? UUID(),
            caseID: medicalCase.id,
            correct: correct,
            ms: RapidFireRules.clampMs(ms),
            extraHints: max(0, min(RapidFireRules.extraHints, extraHints)),
            guesses: currentGuesses,
            timedOut: timedOut,
            playedAt: stop
        )
        results.append(r)
        summary = RapidFireRules.summarize(results)
    }

    private func nextCase() {
        index += 1
        guessesLeft = RapidFireRules.guessesPerCase
        extraHints = 0
        reveal = nil
        currentGuesses = []
        caseStarted = now()
        caseToken &+= 1
        openAttempt()
    }

    private func setFlash(_ f: Flash) {
        flash = f
        flashToken &+= 1
        let token = flashToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, self.flashToken == token else { return }
            self.flash = nil
        }
    }

    private func finish() {
        guard phase == .playing else { return }
        // The case on screen when the clock hit zero counts as attempted,
        // unless its miss is already recorded and showing.
        if reveal == nil, current != nil {
            record(correct: false, timedOut: true, at: min(now(), deadline))
        }
        reveal = nil
        remainingMs = 0
        phase = .done
        NewGameModes.shared.markPlayed(.rapidFire)

        let sum = summary
        AnalyticsManager.shared.track("rapid_fire_finished", properties: [
            "score": sum.score,
            "correct": sum.correct,
            "attempted": sum.attempted,
            "best_streak": sum.bestStreak,
            "mode": runMode.serverMode,
            "timed_out_case": results.last?.timedOut ?? false,
        ])
        save()
    }

    private func save() {
        guard let saver else { return }
        let run = RapidFirePendingRun.make(runID: runID, results: results, mode: runMode.serverMode,
                                           filter: runFocus?.key, playedAt: now())
        guard let run else { saveState = .notSaved; return }
        saveState = .saving
        let correct = summary.correct
        Task { @MainActor [weak self] in
            let outcome = await saver.save(run)
            guard let self, self.runID == run.runID else { return }
            switch outcome {
            case let .saved(best, savedMode):
                self.saveState = .saved(best: best, mode: savedMode)
                self.applySaved(score: run.score, correct: correct, best: best, mode: savedMode)
            case .queued:
                self.saveState = .queued
                // Still a best on this phone; the server agrees once it lands.
                if self.runIsRanked, run.score > (self.personalBest?.score ?? 0) {
                    self.personalBest = RapidBest(score: run.score, correct: correct)
                    saver.cachePersonalBest(self.personalBest)
                }
            }
        }
    }

    private func applySaved(score: Int, correct: Int, best: Int, mode savedMode: String) {
        let ranked = savedMode == "open" || savedMode == "daily"
        if ranked, score > 0, score >= best, score > (personalBest?.score ?? 0) {
            personalBest = RapidBest(score: score, correct: correct)
        } else if best > (personalBest?.score ?? 0) {
            // The server knows a better run than this phone did (played on the web).
            personalBest = RapidBest(score: best, correct: personalBest?.correct ?? correct)
        }
        saver?.cachePersonalBest(personalBest)
        if savedMode == "daily" {
            let today = RapidBest(score: score, correct: correct)
            dailyRanked = today
            saver?.cacheDailyRanked(today, day: RapidFireDeck.rapidDay(now()))
        }
    }

    // MARK: End screen

    /// The best before this run, as the end screen compares against.
    var previousBest: Int { targetAtStart?.score ?? 0 }

    var isNewBest: Bool { runIsRanked && summary.score > 0 && summary.score > previousBest }

    var bestToShow: Int {
        if case let .saved(best, _) = saveState { return best }
        return runIsRanked ? max(previousBest, summary.score) : previousBest
    }

    /// The mode the server recorded, once known.
    var savedMode: String? {
        if case let .saved(_, m) = saveState { return m }
        return nil
    }

    var shareText: String {
        let n = summary.correct
        return "I solved \(n) \(n == 1 ? "case" : "cases") in 60 seconds on Rounds Rapid Fire.\n\(AppLinks.website)"
    }

    func caseFor(_ result: RapidResult) -> MedicalCase? {
        cases.first { $0.id == result.caseID }
    }
}

// MARK: - Saving (actions.ts → record_rapid_fire_run_v2)

/// One finished run, ready for the RPC. Codable so it can wait in the queue.
nonisolated struct RapidFirePendingRun: Codable, Equatable, Sendable {
    struct Case: Codable, Equatable, Sendable {
        let caseId: String
        let entryId: String
        let correct: Bool
        let score: Int
        let hintsUsed: Int
        let guesses: [String]
        let playedAt: String
    }

    let runID: UUID
    let cases: [Case]
    let score: Int
    let correct: Int
    let bestStreak: Int
    /// The device's own calendar day (p_local_day).
    let localDay: String
    /// 'daily' | 'open' | 'filtered'
    let mode: String
    let filter: String?
    /// Rapid Fire's (New York) day the run was played on.
    let rapidDay: String
    var attempts: Int = 0

    /// Applies actions.ts's clean-up: ms in 300...60000 (already done when
    /// recorded), extra hints 0...2, at most two trimmed guesses of 120
    /// characters, and the total-time check. Returns nil for a run the web
    /// would refuse.
    @MainActor static func make(runID: UUID, results: [RapidResult], mode: String, filter: String?, playedAt: Date) -> RapidFirePendingRun? {
        guard results.count <= 200 else { return nil }
        let clean = results.map { r in
            RapidResult(
                entryID: r.entryID, caseID: r.caseID, correct: r.correct,
                ms: RapidFireRules.clampMs(r.ms),
                extraHints: max(0, min(RapidFireRules.extraHints, r.extraHints)),
                guesses: r.guesses
                    .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
                    .filter { !$0.isEmpty }
                    .prefix(2).map { $0 },
                timedOut: r.timedOut, playedAt: r.playedAt)
        }
        let totalMs = clean.reduce(0) { $0 + $1.ms }
        guard totalMs <= RapidFireRules.maxTotalMs else { return nil }
        let summary = RapidFireRules.summarize(clean)
        let cases = clean.enumerated().map { i, r in
            Case(caseId: RapidFireDeck.serverID(r.caseID),
                 entryId: RapidFireDeck.serverID(r.entryID),
                 correct: r.correct,
                 score: summary.perCase[i],
                 hintsUsed: 1 + r.extraHints,
                 guesses: r.guesses,
                 playedAt: SyncTime.string(from: r.playedAt))
        }
        return RapidFirePendingRun(
            runID: runID, cases: cases, score: summary.score, correct: summary.correct,
            bestStreak: summary.bestStreak, localDay: LocalDay.key(playedAt),
            mode: ["open", "daily", "filtered"].contains(mode) ? mode : "open",
            filter: filter.map { String($0.prefix(80)) },
            rapidDay: RapidFireDeck.rapidDay(playedAt))
    }
}

@MainActor
final class RapidFireSaver {
    static let shared = RapidFireSaver()

    enum Outcome: Equatable {
        case saved(best: Int, mode: String)
        case queued
    }

    /// Same as the web's withRecordRetries.
    private static let attemptsPerSave = 3
    /// A queued run the server keeps refusing is dropped after this many flushes.
    private static let maxQueuedAttempts = 10

    private let pendingKey = "rapidFire.pendingRuns.v1"
    private let bestKeyPrefix = "rapidFire.personalBest.v1."
    private let dailyKeyPrefix = "rapidFire.dailyRanked.v1."

    private(set) var pending: [RapidFirePendingRun] = []
    private var isFlushing = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: pendingKey),
           let saved = try? JSONDecoder().decode([RapidFirePendingRun].self, from: data) {
            pending = saved
        }
    }

    // MARK: Save

    /// Saves a finished run, retrying a thrown error up to three times with
    /// the same run id (the RPC is idempotent on it). Queues it if all fail.
    func save(_ run: RapidFirePendingRun) async -> Outcome {
        for attempt in 0..<Self.attemptsPerSave {
            do {
                let result = try await call(run)
                // Anything else waiting can go now too.
                Task { await self.flushPending() }
                return .saved(best: result.best, mode: result.mode)
            } catch {
                print("⚠️ record_rapid_fire_run_v2 failed (\(attempt + 1)/\(Self.attemptsPerSave)): \(error.localizedDescription)")
                if attempt + 1 < Self.attemptsPerSave {
                    try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                }
            }
        }
        enqueue(run)
        return .queued
    }

    /// Sends queued runs. Safe to call often; does nothing while signed out.
    func flushPending() async {
        guard !isFlushing, !pending.isEmpty, AccountManager.shared.isReady,
              AccountManager.shared.authUserID != nil else { return }
        isFlushing = true
        defer { isFlushing = false }
        for run in pending {
            do {
                _ = try await call(run)
                pending.removeAll { $0.runID == run.runID }
            } catch {
                if let i = pending.firstIndex(where: { $0.runID == run.runID }) {
                    pending[i].attempts += 1
                    if pending[i].attempts >= Self.maxQueuedAttempts { pending.remove(at: i) }
                }
            }
            persist()
        }
    }

    private func enqueue(_ run: RapidFirePendingRun) {
        guard !pending.contains(where: { $0.runID == run.runID }) else { return }
        pending.append(run)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(pending) {
            UserDefaults.standard.set(data, forKey: pendingKey)
        }
    }

    private struct SaveRow: Decodable {
        let best_score: Int?
        let inserted: Bool?
        let mode: String?
    }

    private struct NotReady: Error {}

    private func call(_ run: RapidFirePendingRun) async throws -> (best: Int, mode: String) {
        guard AccountManager.shared.isReady, AccountManager.shared.authUserID != nil else { throw NotReady() }
        // A daily run that waited in the queue past its day must not become
        // the next day's ranked attempt: the server stamps 'daily' runs with
        // its own today. Sent as a plain run instead, which counts toward the
        // personal best exactly as a daily would.
        let mode = (run.mode == "daily" && run.rapidDay != RapidFireDeck.rapidDay()) ? "open" : run.mode
        let cases: [AnyJSON] = run.cases.map { c in
            .object([
                "caseId": .string(c.caseId),
                "entryId": .string(c.entryId),
                "correct": .bool(c.correct),
                "score": .integer(c.score),
                "hintsUsed": .integer(c.hintsUsed),
                "guesses": .array(c.guesses.map { AnyJSON.string($0) }),
                "playedAt": .string(c.playedAt),
            ])
        }
        let params: [String: AnyJSON] = [
            "p_run_id": .string(RapidFireDeck.serverID(run.runID)),
            "p_cases": .array(cases),
            "p_score": .integer(run.score),
            "p_correct": .integer(run.correct),
            "p_best_streak": .integer(run.bestStreak),
            "p_local_day": .string(run.localDay),
            "p_mode": .string(mode),
            "p_filter": run.filter.map { AnyJSON.string($0) } ?? .null,
        ]
        let rows: [SaveRow] = try await AccountManager.shared.supabase
            .rpc("record_rapid_fire_run_v2", params: params)
            .execute()
            .value
        let row = rows.first
        return (row?.best_score ?? run.score, row?.mode ?? mode)
    }

    // MARK: Bests

    private struct BestRow: Decodable { let score: Int; let correct: Int }

    /// The player's best ranked run ('open' or 'daily'). RLS on
    /// rapid_fire_runs lets a player read their own rows.
    func fetchPersonalBest() async -> RapidBest? {
        guard AccountManager.shared.isReady, AccountManager.shared.authUserID != nil else { return nil }
        do {
            let rows: [BestRow] = try await AccountManager.shared.supabase
                .from("rapid_fire_runs")
                .select("score, correct")
                .in("mode", values: ["open", "daily"])
                .order("score", ascending: false)
                .limit(1)
                .execute()
                .value
            let best = rows.first.map { RapidBest(score: $0.score, correct: $0.correct) }
            // Keep a better local run that is still queued.
            let cached = cachedPersonalBest()
            if let cached, cached.score > (best?.score ?? 0), !pending.isEmpty { return cached }
            cachePersonalBest(best)
            return best
        } catch {
            return nil
        }
    }

    /// Today's ranked daily run, if the player has one.
    func fetchDailyRanked(day: String) async -> RapidBest? {
        guard AccountManager.shared.isReady, AccountManager.shared.authUserID != nil else { return nil }
        do {
            let rows: [BestRow] = try await AccountManager.shared.supabase
                .from("rapid_fire_runs")
                .select("score, correct")
                .eq("mode", value: "daily")
                .eq("daily_date", value: day)
                .limit(1)
                .execute()
                .value
            let ranked = rows.first.map { RapidBest(score: $0.score, correct: $0.correct) }
            if let ranked { cacheDailyRanked(ranked, day: day) }
            return ranked
        } catch {
            return nil
        }
    }

    private var userKey: String { AccountManager.shared.authUserID?.uuidString.lowercased() ?? "anonymous" }

    func cachedPersonalBest() -> RapidBest? {
        guard let data = UserDefaults.standard.data(forKey: bestKeyPrefix + userKey) else { return nil }
        return try? JSONDecoder().decode(RapidBest.self, from: data)
    }

    func cachePersonalBest(_ best: RapidBest?) {
        let key = bestKeyPrefix + userKey
        if let best, let data = try? JSONEncoder().encode(best) {
            UserDefaults.standard.set(data, forKey: key)
        } else if best == nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    func cachedDailyRanked(day: String) -> RapidBest? {
        guard let data = UserDefaults.standard.data(forKey: dailyKeyPrefix + userKey),
              let stored = try? JSONDecoder().decode([String: RapidBest].self, from: data) else { return nil }
        return stored[day]
    }

    func cacheDailyRanked(_ best: RapidBest, day: String) {
        // One entry is all that is ever needed: today's.
        if let data = try? JSONEncoder().encode([day: best]) {
            UserDefaults.standard.set(data, forKey: dailyKeyPrefix + userKey)
        }
    }
}
