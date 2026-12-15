//
//  ExamResultsTests.swift
//  RoundsTests
//
//  Real exam results: when to ask, and what counts as a valid answer.
//  The same cases as rounds-web scripts/exam-results.test.ts (all but the
//  research export, which only the web has). Keep the two in step.
//

import Testing
import Foundation
@testable import Rounds

@MainActor
struct ExamResultsTests {

    typealias R = ExamResultRules

    private func result(today: String, targetExam: ResultExam? = .step1, examDate: String? = "2026-11-01",
                        status: String? = nil, memory: ExamAskMemory? = nil) -> ResultExam? {
        R.dueResultAsk(targetExam: targetExam, examDate: examDate, today: today, resultStatus: status, memory: memory)
    }

    private func practice(today: String, lastTakenOn: String? = nil, memory: ExamAskMemory? = nil) -> Bool {
        R.duePracticeAsk(targetExam: .step1, examDate: "2027-02-01", today: today, lastTakenOn: lastTakenOn, memory: memory)
    }

    @Test func dayDiffCountsCalendarDays() {
        #expect(R.dayDiff("2026-11-01", "2026-11-22") == 21)
        #expect(R.dayDiff("2026-03-01", "2026-02-28") == -1)
    }

    @Test func asksHowTheExamWentFromThreeWeeksAfterItForAYear() {
        #expect(result(today: "2026-11-21") == nil)
        #expect(result(today: "2026-11-22") == .step1)
        #expect(result(today: "2027-11-01") == .step1)
        #expect(result(today: "2027-11-02") == nil)
    }

    @Test func neverAsksWithoutATargetExamAndItsDate() {
        #expect(result(today: "2026-12-14", targetExam: nil) == nil)
        #expect(result(today: "2026-12-14", examDate: nil) == nil)
    }

    @Test func stopsOnceThereIsAFinalResultOrThePlayerWouldRatherNotSay() {
        #expect(result(today: "2026-12-14", status: "passed") == nil)
        #expect(result(today: "2026-12-14", status: "failed") == nil)
        #expect(result(today: "2026-12-14", status: "planned") == .step1)
        let declined = ExamAskMemory(step1: .init(declinedOn: "2026-11-25"))
        #expect(result(today: "2026-12-14", memory: declined) == nil)
        // Declining Step 1 says nothing about Step 2 CK.
        #expect(result(today: "2026-12-14", targetExam: .step2ck, memory: declined) == .step2ck)
    }

    @Test func stillWaitingOrClosingTheCardAsksAgainTwoWeeksLater() {
        let memory = ExamAskMemory(step1: .init(waitingOn: "2026-12-01"))
        #expect(result(today: "2026-12-14", status: "taken", memory: memory) == nil)
        #expect(result(today: "2026-12-15", status: "taken", memory: memory) == .step1)
    }

    @Test func practiceCardOnlyInTheTenWeeksBeforeTheExam() {
        #expect(practice(today: "2026-11-22") == false) // 71 days out
        #expect(practice(today: "2026-11-23") == true) // 70 days out
        #expect(practice(today: "2027-01-31") == true)
        #expect(practice(today: "2027-02-01") == false) // exam day
    }

    @Test func practiceCardOnceAWeekNotAfterOneWasAddedNeverAfterStopAsking() {
        #expect(practice(today: "2027-01-10", memory: ExamAskMemory(practiceAskedOn: "2027-01-04")) == false)
        #expect(practice(today: "2027-01-11", memory: ExamAskMemory(practiceAskedOn: "2027-01-04")) == true)
        #expect(practice(today: "2027-01-10", lastTakenOn: "2027-01-05") == false)
        #expect(practice(today: "2027-01-10", memory: ExamAskMemory(practiceOffOn: "2026-12-01")) == false)
    }

    @Test func resultAnswersStep1IsPassFailStep2CKScoreIsOptionalAnd1To300() {
        #expect(R.checkResult(exam: "step1", status: "passed", score: nil) == .ok(CheckedResult(exam: .step1, status: .passed, score: nil)))
        // A stray score on Step 1 is dropped, not sent.
        #expect(R.checkResult(exam: "step1", status: "passed", score: "230") == .ok(CheckedResult(exam: .step1, status: .passed, score: nil)))
        #expect(R.checkResult(exam: "step2ck", status: "passed", score: " 248 ") == .ok(CheckedResult(exam: .step2ck, status: .passed, score: 248)))
        #expect(R.checkResult(exam: "step2ck", status: "taken", score: "") == .ok(CheckedResult(exam: .step2ck, status: .taken, score: nil)))
        #expect(!R.checkResult(exam: "step2ck", status: "passed", score: "301").isOK)
        #expect(!R.checkResult(exam: "step2ck", status: "passed", score: "abc").isOK)
        #expect(!R.checkResult(exam: "step3", status: "passed", score: nil).isOK)
        #expect(!R.checkResult(exam: "step1", status: "planned", score: nil).isOK)
    }

    private let id = "3f2504e0-4f89-11d3-9a0c-0305e82c3301"

    private func checkPractice(id: String? = nil, exam: String = "step1", form: String = "nbme_31", takenOn: String = "2026-12-10",
                               percent: String? = nil, predicted: String? = nil) -> Checked<PracticeExam> {
        R.checkPractice(id: id ?? self.id, exam: exam, form: form, takenOn: takenOn,
                        percentCorrect: percent, predictedScore: predicted, today: "2026-12-14")
    }

    @Test func practiceExamsNeedAFormAPastDateAndTheRightNumber() {
        #expect(checkPractice(percent: "64") == .ok(PracticeExam(id: id, exam: .step1, form: "nbme_31", takenOn: "2026-12-10",
                                                                 percentCorrect: 64, predictedScore: nil)))
        #expect(!checkPractice(form: "", percent: "64").isOK)
        #expect(!checkPractice(takenOn: "2026-12-20", percent: "64").isOK)
        #expect(!checkPractice().isOK)
        #expect(!checkPractice(percent: "101").isOK)
        #expect(!checkPractice(id: "nope", percent: "64").isOK)
        // Tomorrow is allowed: a player ahead of the server's idea of "today".
        #expect(checkPractice(exam: "step2ck", form: "uwsa_2", takenOn: "2026-12-15", predicted: "245").isOK)
    }

    // iPhone first (owner, Dec 14): Step 2 CK asks for the score, which decides passed or failed.

    @Test func step2CKScoreDecidesPassOrFail() {
        #expect(R.checkStep2CKScore("214") == .ok(CheckedResult(exam: .step2ck, status: .passed, score: 214)))
        #expect(R.checkStep2CKScore(" 248 ") == .ok(CheckedResult(exam: .step2ck, status: .passed, score: 248)))
        #expect(R.checkStep2CKScore("213") == .ok(CheckedResult(exam: .step2ck, status: .failed, score: 213)))
        #expect(R.checkStep2CKScore("") == .failed("Add your score."))
        #expect(R.checkStep2CKScore("301") == .failed("Enter a score between 1 and 300."))
        #expect(R.checkStep2CKScore("abc") == .failed("Enter a score between 1 and 300."))
    }

    @Test func practiceValueShowsWhatTheExamReported() {
        #expect(R.practiceValue(percentCorrect: 64, predictedScore: nil) == "64%")
        #expect(R.practiceValue(percentCorrect: nil, predictedScore: 245) == "245")
    }

    // iPhone-only: the memory read from profiles.nudges.examResults.

    @Test func askMemoryReadsTheWebShape() {
        let json = #"""
        { "step1": { "waitingOn": "2026-12-01", "declinedOn": null },
          "step2ck": {},
          "practiceAskedOn": "2026-12-10",
          "somethingNew": true }
        """#
        let m = ExamAskMemory(jsonData: Data(json.utf8))
        #expect(m.step1.waitingOn == "2026-12-01")
        #expect(m.step1.declinedOn == nil)
        #expect(m.step2ck == .init())
        #expect(m.practiceAskedOn == "2026-12-10")
        #expect(m.practiceOffOn == nil)
        #expect(ExamAskMemory(jsonData: Data("[]".utf8)) == ExamAskMemory())
    }

    @Test func practiceFormsMatchTheWebList() {
        #expect(R.practiceForms(.step1).map(\.id).first == "nbme_25")
        #expect(R.practiceForms(.step1).map(\.id).contains("nbme_33"))
        #expect(R.practiceForms(.step2ck).map(\.id).first == "nbme_9")
        #expect(R.practiceForms(.step2ck).map(\.id).last == "other")
        #expect(R.formLabel(.step1, "free_120") == "Free 120")
        #expect(R.formLabel(.step1, "mystery") == "mystery")
    }
}
