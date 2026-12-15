//
//  TrainingGroundSchedulerTests.swift
//  RoundsTests
//
//  Shared vectors for the Training Ground scheduler (FSRS-5). The web runs
//  the same vectors in rounds-web/lib/learning/training-ground.test.ts; the
//  expected numbers come from an independent reference implementation.
//

import Foundation
import Testing
@testable import Rounds

private typealias S = TrainingGroundScheduler

private let t0: TimeInterval = 1_765_000_000
private let day: TimeInterval = 86_400
private let hour: TimeInterval = 3_600

private func ev(_ offset: TimeInterval, _ grade: Int) -> S.Event {
    S.Event(at: Date(timeIntervalSince1970: t0 + offset), grade: S.Grade(rawValue: grade)!)
}

private struct Expected {
    let stability: Double
    let difficulty: Double
    let lastReviewAt: TimeInterval
    let lastGrade: Int
    let intervalDays: Int
    let dueAt: TimeInterval
    let reps: Int
    let lapses: Int
    let lastLapseAt: TimeInterval?
}

private func check(_ events: [S.Event], _ e: Expected) {
    guard let s = S.schedule(events) else {
        Issue.record("expected a card")
        return
    }
    #expect(abs(s.stability - e.stability) < 1e-6)
    #expect(abs(s.difficulty - e.difficulty) < 1e-6)
    #expect(s.lastReviewAt.timeIntervalSince1970 == e.lastReviewAt)
    #expect(s.lastGrade.rawValue == e.lastGrade)
    #expect(s.intervalDays == e.intervalDays)
    #expect(s.dueAt.timeIntervalSince1970 == e.dueAt)
    #expect(s.reps == e.reps)
    #expect(s.lapses == e.lapses)
    #expect(s.lastLapseAt?.timeIntervalSince1970 == e.lastLapseAt)
}

struct TrainingGroundSchedulerTests {

    @Test func grades() {
        #expect(S.grade(won: false, guessCount: 5, hintsUsed: 5) == .again)
        #expect(S.grade(won: true, guessCount: 1, hintsUsed: 1) == .easy)
        #expect(S.grade(won: true, guessCount: 1, hintsUsed: 2) == .easy)
        #expect(S.grade(won: true, guessCount: 1, hintsUsed: 3) == .good)
        #expect(S.grade(won: true, guessCount: 2, hintsUsed: 1) == .good)
        #expect(S.grade(won: true, guessCount: 3, hintsUsed: 1) == .hard)
        #expect(S.grade(won: true, guessCount: 5, hintsUsed: 5) == .hard)
    }

    @Test func emptyHasNoCard() {
        #expect(S.schedule([]) == nil)
    }

    @Test func singleLoss() {
        check([ev(0, 1)], Expected(stability: 0.40255, difficulty: 7.1949, lastReviewAt: 1765000000,
                                   lastGrade: 1, intervalDays: 3, dueAt: 1765259200, reps: 1, lapses: 1,
                                   lastLapseAt: 1765000000))
    }

    @Test func lossThenGoodAfterThreeDays() {
        check([ev(0, 1), ev(3 * day, 3)],
              Expected(stability: 4.394580169, difficulty: 7.176636167, lastReviewAt: 1765259200,
                       lastGrade: 3, intervalDays: 4, dueAt: 1765604800, reps: 2, lapses: 1,
                       lastLapseAt: 1765000000))
    }

    @Test func lossHardGoodEasy() {
        check([ev(0, 1), ev(3 * day, 2), ev(8 * day, 3), ev(18 * day, 4)],
              Expected(stability: 46.640073498, difficulty: 7.20316004, lastReviewAt: 1766555200,
                       lastGrade: 4, intervalDays: 47, dueAt: 1770616000, reps: 4, lapses: 1,
                       lastLapseAt: 1765000000))
    }

    @Test func forgetIsCappedAndFloorsAtThreeDays() {
        check([ev(0, 1), ev(3 * day, 3), ev(7 * day, 1)],
              Expected(stability: 1.24554497, difficulty: 8.070517156, lastReviewAt: 1765604800,
                       lastGrade: 1, intervalDays: 3, dueAt: 1765864000, reps: 3, lapses: 2,
                       lastLapseAt: 1765604800))
    }

    @Test func playsWithin12HoursAreSkipped() {
        check([ev(0, 1), ev(6 * hour, 4), ev(11 * hour + 59 * 60, 3)],
              Expected(stability: 0.40255, difficulty: 7.1949, lastReviewAt: 1765000000,
                       lastGrade: 1, intervalDays: 3, dueAt: 1765259200, reps: 1, lapses: 1,
                       lastLapseAt: 1765000000))
    }

    @Test func exactly12HoursCounts() {
        check([ev(0, 1), ev(12 * hour, 3)],
              Expected(stability: 1.444707947, difficulty: 7.176636167, lastReviewAt: 1765043200,
                       lastGrade: 3, intervalDays: 1, dueAt: 1765129600, reps: 2, lapses: 1,
                       lastLapseAt: 1765000000))
    }

    @Test func winThenLoss() {
        check([ev(0, 3), ev(2 * day, 1)],
              Expected(stability: 0.989038487, difficulty: 6.79693258, lastReviewAt: 1765172800,
                       lastGrade: 1, intervalDays: 3, dueAt: 1765432000, reps: 2, lapses: 1,
                       lastLapseAt: 1765172800))
    }

    @Test func unsortedInputIsReplayedInTimeOrder() {
        check([ev(18 * day, 4), ev(0, 1), ev(8 * day, 3), ev(3 * day, 2)],
              Expected(stability: 46.640073498, difficulty: 7.20316004, lastReviewAt: 1766555200,
                       lastGrade: 4, intervalDays: 47, dueAt: 1770616000, reps: 4, lapses: 1,
                       lastLapseAt: 1765000000))
    }

    @Test func intervalCapsAt365Days() {
        check([ev(0, 1)] + (1...5).map { ev(Double($0) * 200 * day, 4) },
              Expected(stability: 2934.380667394, difficulty: 3.973088379, lastReviewAt: 1851400000,
                       lastGrade: 4, intervalDays: 365, dueAt: 1882936000, reps: 6, lapses: 1,
                       lastLapseAt: 1765000000))
    }

    @Test func easyFirst() {
        check([ev(0, 4)],
              Expected(stability: 15.69105, difficulty: 3.224501589, lastReviewAt: 1765000000,
                       lastGrade: 4, intervalDays: 16, dueAt: 1766382400, reps: 1, lapses: 0,
                       lastLapseAt: nil))
    }

    // MARK: Deck and summary

    private let caseA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let caseB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    private let caseC = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
    private let caseE = UUID(uuidString: "00000000-0000-0000-0000-00000000000E")!

    private func deck() -> [S.Card] {
        let at = { (o: TimeInterval) in Date(timeIntervalSince1970: t0 + o) }
        let plays = [
            S.Play(caseID: caseA, at: at(0), won: true, guessCount: 1, hintsUsed: 1),       // never lost
            S.Play(caseID: caseB, at: at(0), won: false, guessCount: 5, hintsUsed: 5),
            S.Play(caseID: caseC, at: at(0), won: false, guessCount: 5, hintsUsed: 5),      // not in library
            S.Play(caseID: caseE, at: at(0), won: true, guessCount: 2, hintsUsed: 3),       // Good
            S.Play(caseID: caseE, at: at(2 * day), won: false, guessCount: 5, hintsUsed: 5),
        ]
        let reviews = [
            S.Review(caseID: caseB, at: at(3 * day), grade: .good),
            S.Review(caseID: caseA, at: at(3 * day), grade: .again),                       // not in deck
        ]
        let library = [caseA: "Cardiology", caseB: "Renal", caseE: "Neurology"]
        return S.buildDeck(plays: plays, reviews: reviews, library: library)
    }

    @Test func deckHoldsLostLibraryCasesSoonestFirst() {
        let d = deck()
        #expect(d.map(\.caseID) == [caseE, caseB])
        #expect(d.map(\.category) == ["Neurology", "Renal"])
        #expect(d[0].state.dueAt.timeIntervalSince1970 == 1765432000)
        #expect(abs(d[0].state.stability - 0.989038487) < 1e-6)
        #expect(d[1].state.dueAt.timeIntervalSince1970 == 1765604800)
        #expect(abs(d[1].state.stability - 4.394580169) < 1e-6)
    }

    @Test func summaryBeforeAnythingIsDue() {
        let sum = S.summarize(deck(), startOfToday: Date(timeIntervalSince1970: 1765324800))
        #expect(sum.dueToday == 0)
        #expect(sum.forecast == [0, 1, 0, 1, 0, 0, 0])
        #expect(sum.inRotation == 2)
        #expect(sum.mastered == 0)
        #expect(sum.nextDueAt?.timeIntervalSince1970 == 1765432000)
    }

    @Test func summaryWithOverdueCard() {
        let start = Date(timeIntervalSince1970: 1765497600)
        let sum = S.summarize(deck(), startOfToday: start)
        #expect(sum.dueToday == 1)
        #expect(sum.forecast == [1, 1, 0, 0, 0, 0, 0])
        #expect(sum.nextDueAt?.timeIntervalSince1970 == 1765604800)
        #expect(S.dueCards(deck(), startOfToday: start).map(\.caseID) == [caseE])
    }
}
