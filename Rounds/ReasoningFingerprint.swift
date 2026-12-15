//
//  ReasoningFingerprint.swift
//  Rounds
//
//  Reasoning Fingerprint: how a player gets to a diagnosis, built from their
//  own case history (`case_history`) plus the step-by-step play log
//  (`my_reasoning_attempts`, an aggregate of `play_events`).
//
//  A line-for-line port of rounds-web lib/fingerprint.ts. Same thresholds,
//  same scores, same words. The web code wins any disagreement: change both.
//

import Foundation

/// One finished case, as `case_history` stores it (web `PlayedCase`).
nonisolated struct PlayedCase: Equatable, Sendable {
    let caseID: String          // lower-case uuid
    let category: String
    let difficulty: Int
    let wasCorrect: Bool
    let guessCount: Int
    let hintsUsed: Int
    /// 'rapid_fire' for Rapid Fire plays; 'daily' / 'random' / 'browse' / nil otherwise.
    let playMode: String?
    let playedAt: Date
}

/// One attempt from the play log (web `AttemptSignal`).
nonisolated struct AttemptSignal: Equatable, Sendable {
    enum Outcome: String, Sendable { case completed, abandoned, open }
    let attemptID: String
    let outcome: Outcome
    let won: Bool?
    let guesses: Int
    let answerChanges: Int
    let hintsRevealed: Int
    let hintsAtFirstGuess: Int?
    let firstGuessMs: Int?
    let totalMs: Int?
    let firstGuessCorrect: Bool?
}

nonisolated enum TraitKey: String, CaseIterable, Sendable {
    case patience, gathering, instinct, recovery, speed, grit
}

nonisolated struct Trait: Identifiable, Equatable, Sendable {
    let key: TraitKey
    let label: String
    /// 0–100, or nil while there isn't enough play to say.
    let score: Int?
    /// One-line, plain-English read of the score.
    let read: String
    /// How it's worked out, in the player's own numbers ("Right on your
    /// first guess in 3 of 20 cases."). Empty while locked.
    var how: String = ""
    /// Plays this is built from, and how many it needs.
    let sample: Int
    let needs: Int
    var id: TraitKey { key }
}

nonisolated struct Archetype: Equatable, Sendable {
    let name: String
    let tagline: String
    let emoji: String
}

nonisolated struct Fingerprint: Equatable, Sendable {
    let cases: Int
    let unlockAt: Int
    let unlocked: Bool
    let archetype: Archetype?
    let traits: [Trait]
    /// The trait with the most room to grow, once known.
    let growth: Trait?

    static let unlockAt = 5

    static let empty = Fingerprint.build(history: [], attempts: [])
}

nonisolated extension Fingerprint {
    /// JS `Math.round`: halves round toward +∞ (Swift's default rounds them
    /// away from zero). The web's `clamp` is `Math.round` then 0…100.
    private static func jsRound(_ n: Double) -> Double { (n + 0.5).rounded(.down) }
    private static func clampJS(_ n: Double) -> Int { max(0, min(100, Int(jsRound(n)))) }

    private static func median(_ xs: [Int]) -> Double {
        let s = xs.sorted()
        let m = s.count >> 1
        return s.count % 2 == 1 ? Double(s[m]) : Double(s[m - 1] + s[m]) / 2
    }

    private static func band(_ score: Int, _ hi: String, _ mid: String, _ lo: String) -> String {
        score >= 67 ? hi : score >= 40 ? mid : lo
    }

    static func build(history: [PlayedCase], attempts: [AttemptSignal]) -> Fingerprint {
        let cases = history.count
        var traits: [Trait] = []
        // Rapid Fire rounds show no clues, so they can't speak to patience or
        // clue gathering. Those two read from clue-based cases only.
        let clued = history.filter { $0.playMode != "rapid_fire" }
        let cluedMin = 3

        // Patience: how often the first guess waits for a second clue. From
        // the play log when we have it, else from history.
        let firstGuesses = attempts.filter { $0.hintsAtFirstGuess != nil }
        if firstGuesses.count >= 3 {
            let n = Double(firstGuesses.count)
            let waited = Double(firstGuesses.filter { ($0.hintsAtFirstGuess ?? 1) >= 2 }.count)
            let earlyWrong = Double(firstGuesses.filter { ($0.hintsAtFirstGuess ?? 1) <= 1 && $0.firstGuessCorrect == false }.count)
            let s = clampJS(100 * (waited / n) * 0.6 + 100 * (1 - earlyWrong / n) * 0.4)
            traits.append(Trait(key: .patience, label: "Patience", score: s,
                                read: band(s, "You let the case breathe before you commit.",
                                           "You sometimes lock in on the first clue.",
                                           "You lock in fast. Try one more clue first."),
                                how: "You waited for a 2nd clue before guessing in \(Int(waited)) of \(firstGuesses.count) cases.",
                                sample: firstGuesses.count, needs: 3))
        } else {
            let early = clued.filter { $0.hintsUsed <= 1 }
            let rushedWrong = early.filter { !$0.wasCorrect }.count
            let ok = clued.count >= cluedMin
            let s: Int? = ok
                ? clampJS(100 - (100 * Double(early.filter { !$0.wasCorrect }.count)) / Double(max(1, clued.count)) * 2)
                : nil
            traits.append(Trait(key: .patience, label: "Patience", score: s,
                                read: s.map { band($0, "Rarely caught by a rushed call.",
                                                   "A few rushed calls got you.",
                                                   "Quick calls are costing you. One more clue first.") }
                                    ?? "Unlocks after a few clue-by-clue cases.",
                                how: ok ? "Guessed on clue 1 and missed in \(rushedWrong) of \(clued.count) cases." : "",
                                sample: clued.count, needs: cluedMin))
        }

        // Data gathering: clues looked at before solving. A style, not a grade.
        if clued.count >= cluedMin {
            let avg = Double(clued.reduce(0) { $0 + $1.hintsUsed }) / Double(clued.count)
            let s = clampJS(((avg - 1) / 4) * 100)
            traits.append(Trait(key: .gathering, label: "Clues read", score: s,
                                read: band(s, "Thorough. You want the full picture.",
                                           "Balanced. You gather, then decide.",
                                           "Lean. You work from very few clues."),
                                how: "You open \(String(format: "%.1f", avg)) of 5 clues per case. A style, not a grade.",
                                sample: clued.count, needs: cluedMin))
        } else {
            traits.append(Trait(key: .gathering, label: "Clues read", score: nil,
                                read: "Unlocks after a few clue-by-clue cases.", sample: clued.count, needs: cluedMin))
        }

        // Instinct: how often the first answer is the right one.
        if cases >= unlockAt {
            let firstRight = history.filter { $0.wasCorrect && $0.guessCount == 1 }.count
            let s = clampJS(100 * Double(firstRight) / Double(cases))
            traits.append(Trait(key: .instinct, label: "First guess", score: s,
                                read: band(s, "Your first guess is usually right.",
                                           "Your first guess lands about half the time.",
                                           "Your first guess often misses."),
                                how: "Right on your first guess in \(firstRight) of \(cases) cases.",
                                sample: cases, needs: unlockAt))
        } else {
            traits.append(Trait(key: .instinct, label: "First guess", score: nil,
                                read: "Unlocks as you play.", sample: cases, needs: unlockAt))
        }

        // Recovery: after a wrong first guess, how often you still get there.
        let missedFirst = history.filter { $0.guessCount > 1 || (!$0.wasCorrect && $0.guessCount >= 1) }
        if missedFirst.count >= 3 {
            let recovered = missedFirst.filter(\.wasCorrect).count
            let s = clampJS(100 * Double(recovered) / Double(missedFirst.count))
            traits.append(Trait(key: .recovery, label: "Bouncing back", score: s,
                                read: band(s, "A wrong guess rarely knocks you off course.",
                                           "You recover from some wrong turns.",
                                           "A wrong first guess tends to stick. Rethink from scratch."),
                                how: "After a wrong first guess, you still solved \(recovered) of \(missedFirst.count).",
                                sample: missedFirst.count, needs: 3))
        } else {
            traits.append(Trait(key: .recovery, label: "Bouncing back", score: nil,
                                read: "Unlocks after a few wrong first guesses.", sample: missedFirst.count, needs: 3))
        }

        // Speed: median time to first guess, from the play log.
        let timed = attempts.compactMap(\.firstGuessMs).filter { $0 > 0 }
        if timed.count >= 3 {
            let sec = median(timed) / 1000
            let s = clampJS(100 - ((sec - 8) / 82) * 100) // 8s or less = 100, 90s+ = 0
            traits.append(Trait(key: .speed, label: "Speed", score: s,
                                read: band(s, "Lightning fast.", "A steady pace.", "Slow and deliberate."),
                                how: "Your first guess usually comes \(Int(jsRound(sec))) seconds in.",
                                sample: timed.count, needs: 3))
        } else {
            traits.append(Trait(key: .speed, label: "Speed", score: nil,
                                read: "Unlocks after a few more timed cases.", sample: timed.count, needs: 3))
        }

        // Grit: cases finished rather than walked away from.
        let ended = attempts.filter { $0.outcome != .open }
        if ended.count >= 3 {
            let finished = ended.filter { $0.outcome == .completed }.count
            let s = clampJS(100 * Double(finished) / Double(ended.count))
            traits.append(Trait(key: .grit, label: "Grit", score: s,
                                read: band(s, "You see cases through to the end.",
                                           "You walk away from some tough ones.",
                                           "You leave a lot of cases unfinished."),
                                how: "Finished \(finished) of \(ended.count) cases you started.",
                                sample: ended.count, needs: 3))
        } else {
            traits.append(Trait(key: .grit, label: "Grit", score: nil,
                                read: "Unlocks after a few more cases.", sample: ended.count, needs: 3))
        }

        let unlocked = cases >= unlockAt
        let known = traits.filter { $0.score != nil }
        let graded = known.filter { $0.key != .gathering }
        // reduce keeps the first of equal scores, as the web's does.
        let growth = graded.dropFirst().reduce(graded.first) { a, b in
            guard let a else { return b }
            return (b.score ?? 0) < (a.score ?? 0) ? b : a
        }
        return Fingerprint(
            cases: cases, unlockAt: unlockAt, unlocked: unlocked,
            archetype: unlocked ? archetype(known) : nil,
            traits: traits,
            growth: (growth?.score ?? 100) < 70 ? growth : nil)
    }

    private static func archetype(_ known: [Trait]) -> Archetype {
        func get(_ k: TraitKey) -> Int { known.first { $0.key == k }?.score ?? 50 }
        let instinct = get(.instinct), gathering = get(.gathering), recovery = get(.recovery)
        let speed = get(.speed), patience = get(.patience)
        if instinct >= 60 && gathering < 40 { return Archetype(name: "The Sharpshooter", tagline: "Few clues, one shot, usually a hit.", emoji: "🎯") }
        if gathering >= 60 && instinct >= 45 { return Archetype(name: "The Detective", tagline: "You gather the whole story, then nail it.", emoji: "🔎") }
        if recovery >= 65 { return Archetype(name: "The Comeback Kid", tagline: "A wrong turn just means you’re warming up.", emoji: "🔁") }
        if speed >= 70 && patience < 45 { return Archetype(name: "The Speedrunner", tagline: "Fast hands. Sometimes faster than the case.", emoji: "⚡") }
        if patience >= 65 { return Archetype(name: "The Strategist", tagline: "Calm, careful and hard to fool.", emoji: "♟️") }
        return Archetype(name: "The Explorer", tagline: "Still finding your style. Every case sharpens it.", emoji: "🧭")
    }
}
