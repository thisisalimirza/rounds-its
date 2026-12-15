//
//  ExamResultsTests.swift
//  RoundsTests
//
//  Practice exams and real exam results: when to offer or ask, what counts
//  as a valid answer, and the pass estimate. The same cases as rounds-web
//  scripts/exam-results.test.ts (all but the research export, which only the
//  web has). The shared vectors must give the same numbers on both apps.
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

    @Test func resultAnswersStep1IsPassFailStep2CKScoreIs1To300() {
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

    // The iPhone must produce exactly these.
    @Test func step2CKPassOrFailFollowsTheScoreAndThePassingScoreOnTheExamDate() {
        #expect(R.step2ckPassingScore(examDate: "2025-07-01") == 218)
        #expect(R.step2ckPassingScore(examDate: "2025-06-30") == 214)
        #expect(R.step2ckPassingScore(examDate: "2022-07-01") == 214)
        #expect(R.step2ckPassingScore(examDate: nil) == 218)
        #expect(R.step2ckStatus(score: 218, examDate: "2026-11-01") == .passed)
        #expect(R.step2ckStatus(score: 217, examDate: "2026-11-01") == .failed)
        #expect(R.step2ckStatus(score: 215, examDate: "2025-03-01") == .passed)
        #expect(R.step2ckStatus(score: 213, examDate: "2025-03-01") == .failed)
        #expect(R.step2ckStatus(score: 248, examDate: nil) == .passed)
        // The status sent is ignored for a score: the score decides.
        #expect(R.checkResult(exam: "step2ck", status: "passed", score: "216", examDate: "2026-11-01")
                == .ok(CheckedResult(exam: .step2ck, status: .failed, score: 216)))
        #expect(R.checkResult(exam: "step2ck", status: "failed", score: "230", examDate: "2026-11-01")
                == .ok(CheckedResult(exam: .step2ck, status: .passed, score: 230)))
        // A score is needed unless still waiting.
        #expect(R.checkResult(exam: "step2ck", status: "passed", score: "") == .failed("Enter your score."))
    }

    @Test func practiceExamsEachFormTakesTheNumberItsReportGives() {
        // Step 1 NBME reports percent correct: a stray score is dropped.
        let s1 = checkPractice(form: "nbme_30", percent: "60", predicted: "230")
        #expect(s1 == .ok(PracticeExam(id: id, exam: .step1, form: "nbme_30", takenOn: "2026-12-10", percentCorrect: 60, predictedScore: nil)))
        // Step 2 CK UWSA reports a score: percent alone is not enough.
        #expect(checkPractice(exam: "step2ck", form: "uwsa_2", percent: "70") == .failed("Add your score."))
        // Step 2 CK Free 120 reports percent correct.
        let f120 = checkPractice(exam: "step2ck", form: "free_120", percent: "72")
        #expect(f120 == .ok(PracticeExam(id: id, exam: .step2ck, form: "free_120", takenOn: "2026-12-10", percentCorrect: 72, predictedScore: nil)))
    }

    private func pe(_ exam: ResultExam, _ form: String, _ takenOn: String, _ v: Int) -> PracticeExam {
        PracticeExam(id: "\(form)-\(takenOn)", exam: exam, form: form, takenOn: takenOn,
                     percentCorrect: exam == .step1 || form == "free_120" ? v : nil,
                     predictedScore: exam == .step2ck && form != "free_120" ? v : nil)
    }

    @Test func normalCdfMatchesTheStandardNormalTable() {
        #expect(abs(R.normalCdf(0) - 0.5) < 1e-6)
        #expect(abs(R.normalCdf(1) - 0.841345) < 1e-5)
        #expect(abs(R.normalCdf(-1.96) - 0.024998) < 1e-5)
    }

    // The iPhone must produce exactly these numbers.
    @Test func passEstimateSharedVectors() {
        func one(_ v: Int) -> Int? { R.passEstimate([pe(.step1, "nbme_30", "2026-12-01", v)], exam: .step1)?.chance }
        #expect(one(45) == 5)
        #expect(one(55) == 15)
        #expect(one(61) == 50)
        #expect(one(62) == 55)
        #expect(one(70) == 90)
        #expect(one(80) == 95)
        let days = ["2026-11-10", "2026-11-20", "2026-11-30", "2026-12-10"]
        let values = [50, 58, 63, 66]
        let rising = R.passEstimate(days.indices.map { pe(.step1, "nbme_\(26 + $0)", days[$0], values[$0]) }, exam: .step1)
        #expect(rising == PassEstimate(chance: 60, average: 61.9, passing: 61, basedOn: 4, change: 16, version: 1))
        #expect(R.passEstimate([pe(.step2ck, "uwsa_2", "2026-12-01", 230)], exam: .step2ck)?.chance == 85)
        #expect(R.passEstimate([pe(.step2ck, "nbme_13", "2026-12-01", 210)], exam: .step2ck)?.chance == 25)
    }

    @Test func passEstimateOnlyCountedFormsTheNewest4Within8WeeksOfTheNewest() {
        // Free 120 and UWSA are on other scales for Step 1: no estimate from them alone.
        #expect(R.passEstimate([pe(.step1, "free_120", "2026-12-01", 80), pe(.step1, "uwsa_1", "2026-12-02", 70)], exam: .step1) == nil)
        // An old low score more than 8 weeks before the newest is left out.
        let est = R.passEstimate([pe(.step1, "nbme_25", "2026-09-01", 40), pe(.step1, "nbme_30", "2026-12-01", 66)], exam: .step1)
        #expect(est?.basedOn == 1)
        #expect(est?.average == 66)
        // Five recent exams: only the newest four count.
        let days = ["2026-11-01", "2026-11-08", "2026-11-15", "2026-11-22", "2026-11-29"]
        let five = R.passEstimate(days.indices.map { pe(.step1, "nbme_\(25 + $0)", days[$0], 60 + $0) }, exam: .step1)
        #expect(five?.basedOn == 4)
        // The other exam's scores are ignored.
        #expect(R.passEstimate([pe(.step2ck, "nbme_13", "2026-12-01", 240)], exam: .step1) == nil)
    }

    @Test func estimateWords() {
        #expect(R.estimateWords(90) == "On track to pass")
        #expect(R.estimateWords(60) == "Likely to pass")
        #expect(R.estimateWords(50) == "Close to the line")
        #expect(R.estimateWords(15) == "Not there yet")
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
        // Which forms count toward the estimate, as in the web's PRACTICE_FORMS.
        #expect(R.practiceForms(.step1).filter(\.counts).map(\.id) == (25...33).map { "nbme_\($0)" })
        #expect(R.practiceForms(.step2ck).filter(\.counts).map(\.id) == (9...15).map { "nbme_\($0)" } + ["uwsa_1", "uwsa_2", "uwsa_3"])
        #expect(R.formOf(.step2ck, "free_120")?.reports == .percent)
    }
}
