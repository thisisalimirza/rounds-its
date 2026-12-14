//
//  TrainingGroundScheduler.swift
//  Rounds
//
//  The Training Ground's scheduler: FSRS-5, the spaced-repetition model Anki
//  uses, with its default weights. Pure functions only (no SwiftData, no
//  network, no clock), so the web can run the identical code and both apps
//  show the same due dates from the same history.
//
//  The web copy is rounds-web/lib/learning/training-ground.ts. Both are checked
//  against the same test vectors (RoundsTests/TrainingGroundSchedulerTests and
//  lib/learning/training-ground.test.ts). Change one, change both.
//
//  Nothing is stored about a card. Its state is replayed from every play of
//  that case (normal plays and Training Ground reviews), so two devices that
//  hold the same history and review log always agree.
//

import Foundation

nonisolated enum TrainingGroundScheduler {

    // MARK: - FSRS-5 constants

    static let weights: [Double] = [
        0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046, 1.54575, 0.1192,
        1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315, 2.9898, 0.51655, 0.6621,
    ]
    static let desiredRetention = 0.9
    static let decay = -0.5
    static let factor = 19.0 / 81.0

    /// A second play within this window of the last counted one is ignored
    /// (replaying a case right after missing it isn't a spaced review).
    static let minGapSeconds: TimeInterval = 12 * 3600
    static let againFloorDays = 3
    static let otherFloorDays = 1
    static let maxIntervalDays = 365
    /// A card at or above this stability (in days) counts as mastered.
    static let masteredStability = 30.0
    static let secondsPerDay: TimeInterval = 86_400

    // MARK: - Grades

    enum Grade: Int, Codable, Sendable, CaseIterable {
        case again = 1, hard = 2, good = 3, easy = 4
    }

    /// The grade a finished case earns, with no button to press:
    /// lost = Again; won on guess 3+ = Hard; won on guess 1–2 = Good;
    /// won on guess 1 with at most 2 clues = Easy.
    static func grade(won: Bool, guessCount: Int, hintsUsed: Int) -> Grade {
        guard won else { return .again }
        if guessCount <= 1 && hintsUsed <= 2 { return .easy }
        if guessCount <= 2 { return .good }
        return .hard
    }

    // MARK: - Card state

    struct Event: Equatable, Sendable {
        let at: Date
        let grade: Grade
    }

    struct CardState: Equatable, Sendable {
        let stability: Double
        let difficulty: Double
        let lastReviewAt: Date
        let lastGrade: Grade
        let intervalDays: Int
        let dueAt: Date
        /// Events that counted (after the 12-hour rule).
        let reps: Int
        let lapses: Int
        /// The last counted Again, for "missed N days ago".
        let lastLapseAt: Date?

        var isMastered: Bool { stability >= TrainingGroundScheduler.masteredStability }
    }

    /// Replays a case's events in time order and returns where the card
    /// stands, or nil when there are none.
    static func schedule(_ events: [Event]) -> CardState? {
        let ordered = events.sorted {
            $0.at != $1.at ? $0.at < $1.at : $0.grade.rawValue < $1.grade.rawValue
        }
        var s = 0.0, d = 0.0
        var last: Date?
        var lastGrade = Grade.again
        var reps = 0, lapses = 0
        var lastLapse: Date?

        for event in ordered {
            let g = event.grade
            if let last {
                if event.at.timeIntervalSince(last) < minGapSeconds { continue }
                let elapsedDays = event.at.timeIntervalSince(last) / secondsPerDay
                let r = retrievability(elapsedDays: elapsedDays, stability: s)
                // Stability first, from the difficulty before this review.
                let next = g == .again
                    ? forgetStability(difficulty: d, stability: s, retrievability: r)
                    : recallStability(difficulty: d, stability: s, retrievability: r, grade: g)
                d = nextDifficulty(d, grade: g)
                s = max(next, 0.01)
            } else {
                s = weights[g.rawValue - 1]
                d = initialDifficulty(g)
            }
            last = event.at
            lastGrade = g
            reps += 1
            if g == .again {
                lapses += 1
                lastLapse = event.at
            }
        }

        guard let last else { return nil }
        let days = intervalDays(stability: s, lastGrade: lastGrade)
        return CardState(
            stability: s, difficulty: d, lastReviewAt: last, lastGrade: lastGrade,
            intervalDays: days, dueAt: last.addingTimeInterval(Double(days) * secondsPerDay),
            reps: reps, lapses: lapses, lastLapseAt: lastLapse
        )
    }

    /// Days until the next review: FSRS's interval at 90% retention, then
    /// the Training Ground's floors (3 days after a miss, 1 otherwise) and cap.
    static func intervalDays(stability: Double, lastGrade: Grade) -> Int {
        let raw = stability / factor * (pow(desiredRetention, 1 / decay) - 1)
        let rounded = Int(raw.rounded())
        let floor = lastGrade == .again ? againFloorDays : otherFloorDays
        return min(maxIntervalDays, max(floor, rounded))
    }

    // MARK: - FSRS-5 formulas

    static func retrievability(elapsedDays t: Double, stability s: Double) -> Double {
        pow(1 + factor * t / s, decay)
    }

    static func initialDifficulty(_ g: Grade) -> Double {
        clamp(weights[4] - exp(weights[5] * Double(g.rawValue - 1)) + 1)
    }

    static func nextDifficulty(_ d: Double, grade g: Grade) -> Double {
        let delta = -weights[6] * Double(g.rawValue - 3)
        let damped = d + delta * (10 - d) / 9
        return clamp(weights[7] * initialDifficulty(.easy) + (1 - weights[7]) * damped)
    }

    static func recallStability(difficulty d: Double, stability s: Double,
                                retrievability r: Double, grade g: Grade) -> Double {
        let hardPenalty = g == .hard ? weights[15] : 1
        let easyBonus = g == .easy ? weights[16] : 1
        return s * (exp(weights[8]) * (11 - d) * pow(s, -weights[9])
                    * (exp(weights[10] * (1 - r)) - 1) * hardPenalty * easyBonus + 1)
    }

    /// Stability after a miss, never above what it was before.
    static func forgetStability(difficulty d: Double, stability s: Double,
                                retrievability r: Double) -> Double {
        let sf = weights[11] * pow(d, -weights[12]) * (pow(s + 1, weights[13]) - 1)
            * exp(weights[14] * (1 - r))
        return min(sf, s)
    }

    private static func clamp(_ d: Double) -> Double { min(10, max(1, d)) }

    // MARK: - Deck

    /// One finished Daily / Random / Browse case (from case history, which
    /// already holds web plays merged in).
    struct Play: Sendable {
        let caseID: UUID
        let at: Date
        let won: Bool
        let guessCount: Int
        let hintsUsed: Int
    }

    /// One Training Ground review (the `case_reviews` log).
    struct Review: Sendable {
        let caseID: UUID
        let at: Date
        let grade: Grade
    }

    struct Card: Identifiable, Sendable {
        let caseID: UUID
        let category: String
        let state: CardState
        var id: UUID { caseID }
    }

    /// The deck: every case the player has lost at least once that still
    /// exists in the library, scheduled from all its plays and reviews.
    /// Sorted soonest-due first.
    static func buildDeck(plays: [Play], reviews: [Review], library: [UUID: String]) -> [Card] {
        let lost = Set(plays.filter { !$0.won }.map(\.caseID)).filter { library[$0] != nil }
        var events: [UUID: [Event]] = [:]
        for play in plays where lost.contains(play.caseID) {
            events[play.caseID, default: []].append(
                Event(at: play.at, grade: grade(won: play.won, guessCount: play.guessCount, hintsUsed: play.hintsUsed)))
        }
        for review in reviews where lost.contains(review.caseID) {
            events[review.caseID, default: []].append(Event(at: review.at, grade: review.grade))
        }
        return events.compactMap { id, list in
            schedule(list).map { Card(caseID: id, category: library[id] ?? "", state: $0) }
        }
        .sorted {
            $0.state.dueAt != $1.state.dueAt
                ? $0.state.dueAt < $1.state.dueAt
                : $0.caseID.uuidString.lowercased() < $1.caseID.uuidString.lowercased()
        }
    }

    // MARK: - Summary

    struct Summary: Equatable, Sendable {
        /// Due today, overdue included.
        let dueToday: Int
        /// Cards due on each of the next 7 days; index 0 is today (with overdue).
        let forecast: [Int]
        let inRotation: Int
        let mastered: Int
        /// The soonest due date of a card not due today.
        let nextDueAt: Date?
    }

    /// Day boundaries are `startOfToday` plus whole days, so both apps bucket
    /// the same way. `startOfToday` is the player's local midnight.
    static func summarize(_ deck: [Card], startOfToday: Date, days: Int = 7) -> Summary {
        var forecast = Array(repeating: 0, count: days)
        let tomorrow = startOfToday.addingTimeInterval(secondsPerDay)
        for card in deck {
            let offset = card.state.dueAt.timeIntervalSince(startOfToday) / secondsPerDay
            let index = max(0, Int(offset.rounded(.down)))
            if index < days { forecast[index] += 1 }
        }
        let mastered = deck.filter(\.state.isMastered).count
        let next = deck.map(\.state.dueAt).filter { $0 >= tomorrow }.min()
        return Summary(dueToday: forecast.first ?? 0, forecast: forecast,
                       inRotation: deck.count - mastered, mastered: mastered, nextDueAt: next)
    }

    /// Cards due today (overdue first), the review queue.
    static func dueCards(_ deck: [Card], startOfToday: Date) -> [Card] {
        let tomorrow = startOfToday.addingTimeInterval(secondsPerDay)
        return deck.filter { $0.state.dueAt < tomorrow }
    }
}
