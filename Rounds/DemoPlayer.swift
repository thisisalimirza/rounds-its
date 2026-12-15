//
//  DemoPlayer.swift
//  Rounds
//
//  DEBUG only. `-demoPlayer` swaps the app's store for an in-memory one
//  filled with a believable, engaged player: a 47-day streak, ~200 played
//  cases across the specialties, most achievements unlocked. For App Store
//  screenshots. Nothing is written to disk, iCloud or the server: the store
//  lives in memory, and with `-skipAccount` no account ever becomes ready,
//  so nothing that syncs runs.
//

#if DEBUG
import Foundation
import SwiftData

enum DemoPlayer {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-demoPlayer") }

    static let streak = 47

    /// An in-memory container with the case library and the demo player in it.
    /// `@MainActor` stated outright: Xcode 16.4 (CI) has no default main-actor isolation, and
    /// `mainContext` and `CaseLibrary` need it.
    @MainActor
    static func makeContainer(schema: Schema) -> ModelContainer {
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: schema, configurations: [config])
        let context = container.mainContext
        let cases = CaseLibrary.getSampleCases()
        cases.forEach { context.insert($0) }
        seed(context, cases: cases)
        try? context.save()
        return container
    }

    private static func seed(_ context: ModelContext, cases: [MedicalCase]) {
        var rng = SeededGenerator(seed: 1_6)
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let pool = cases.shuffled(using: &rng)
        var poolIndex = 0
        func nextCase() -> MedicalCase { defer { poolIndex += 1 }; return pool[poolIndex % pool.count] }

        var entries: [CaseHistoryEntry] = []
        var distribution = [0, 0, 0, 0, 0]
        var categoryStats: [String: CategoryStat] = [:]
        var totalScore = 0

        func play(_ c: MedicalCase, on day: Date, daily: Bool, winRate: Double) {
            let won = Double.random(in: 0...1, using: &rng) < winRate
            let guesses = won ? weightedGuesses(&rng) : 5
            let hints = won ? min(5, max(1, guesses + Int.random(in: -1...1, using: &rng))) : 5
            let score = won ? max(0, 500 - guesses * 100 - max(0, hints - 1) * 50 + 100) : 0
            let e = CaseHistoryEntry(caseID: c.id, diagnosis: c.diagnosis, category: c.category,
                                     difficulty: c.difficulty, wasCorrect: won, guessCount: guesses,
                                     score: score, hintsUsed: hints, guesses: [], wasDailyCase: daily)
            let minutes = Int.random(in: 7 * 60...22 * 60, using: &rng)
            e.playedAt = cal.date(byAdding: .minute, value: minutes, to: day) ?? day
            entries.append(e)
            if won { distribution[guesses - 1] += 1; totalScore += score }
            var stat = categoryStats[c.category] ?? CategoryStat(totalCases: 0, wins: 0)
            stat.totalCases += 1
            if won { stat.wins += 1 }
            categoryStats[c.category] = stat
        }

        // An unbroken daily streak up to yesterday, extra cases on most days,
        // and a patchier stretch before the streak began.
        for back in 1...80 {
            guard let day = cal.date(byAdding: .day, value: -back, to: today) else { continue }
            let inStreak = back <= streak
            if inStreak || Double.random(in: 0...1, using: &rng) < 0.55 {
                play(nextCase(), on: day, daily: true, winRate: 0.84)
            }
            let extras = inStreak ? Int.random(in: 0...3, using: &rng) : Int.random(in: 0...1, using: &rng)
            for _ in 0..<extras { play(nextCase(), on: day, daily: false, winRate: 0.76) }
        }
        entries.forEach { context.insert($0) }

        let stats = PlayerStats()
        stats.gamesPlayed = entries.count
        stats.gamesWon = entries.filter(\.wasCorrect).count
        stats.currentStreak = streak
        stats.maxStreak = 61
        stats.totalScore = totalScore
        stats.guessDistribution = distribution
        let yesterday = cal.date(byAdding: .day, value: -1, to: today) ?? today
        stats.lastPlayedDate = cal.date(byAdding: .hour, value: 20, to: yesterday)
        let f = DateFormatter()
        f.calendar = cal
        f.dateFormat = "yyyy-MM-dd"
        stats.lastDailyCasePlayed = f.string(from: yesterday)
        stats.streakFreezesAvailable = 1
        context.insert(stats)

        let progress = AchievementProgress()
        let locked: Set<Achievement> = Set(Achievement.allCases.suffix(6))
        progress.unlockedAchievements = Achievement.allCases.filter { !locked.contains($0) }.map(\.rawValue)
        progress.categoryStats = categoryStats
        progress.firstHintWinCount = distribution[0]
        context.insert(progress)
    }

    /// Mostly 2–3 guesses, like a strong player.
    private static func weightedGuesses(_ rng: inout SeededGenerator) -> Int {
        let r = Double.random(in: 0...1, using: &rng)
        switch r {
        case ..<0.22: return 1
        case ..<0.52: return 2
        case ..<0.78: return 3
        case ..<0.92: return 4
        default: return 5
        }
    }
}

/// Same numbers every launch, so a retake matches the last shot.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
