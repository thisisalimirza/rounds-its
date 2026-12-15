//
//  ExamResults.swift
//  Rounds
//
//  Practice exam tracker and real exam results. Port of rounds-web
//  lib/exam-results (rules.ts, actions.ts, server.ts) and
//  components/app/ExamResults.tsx; contract in rounds-web docs/exam-results.md.
//  The web wins any disagreement. RoundsTests/ExamResultsTests.swift runs the
//  web's scripts/exam-results.test.ts cases, including the shared estimate
//  vectors, which must give the same numbers on both apps.
//
//  For the player: log NBME, UWSA and Free 120 scores, see them over time, and
//  get an estimated chance of passing. After the exam we ask how it went; those
//  answers let us check and improve the estimate.
//
//  | What                           | Server                                        |
//  |--------------------------------|-----------------------------------------------|
//  | Practice exams                 | `save_practice_exam`, `delete_practice_exam`  |
//  | Step 1 pass/fail, Step 2 CK    | `save_exam_result` → `planner_exams`          |
//  | When we offered/asked, declined| `profiles.nudges.examResults` (local days)    |
//  | On/off                         | `app_config.enable_exam_results` (off)        |
//
//  Only for accounts with an email, like the web's `ready()`: an anonymous
//  profile is thrown away when the player signs in.
//
//  The pieces:
//    • ExamResultRules: when to offer or ask, input checks, the pass estimate.
//    • ExamResultsStore: reads and writes, through the same calls as the web.
//    • ExamResultsHomeCard: one slim row on the Play tab (it doesn't scroll).
//    • PracticeExamsView: the tracker (More tab, Settings → Study).
//

import Foundation
import SwiftUI
import Charts
import Supabase

/// The exams we track are the same two a player can target.
typealias ResultExam = TargetExam

// MARK: - Rules (port of lib/exam-results/rules.ts)

enum ExamResultStatus: String, CaseIterable, Sendable {
    case taken, passed, failed
}

/// `profiles.nudges.examResults`. Days are the player's local day, `YYYY-MM-DD`.
struct ExamAskMemory: Equatable, Sendable {
    struct PerExam: Equatable, Sendable {
        var waitingOn: String?
        var declinedOn: String?
    }
    var step1 = PerExam()
    var step2ck = PerExam()
    var practiceAskedOn: String?
    var practiceOffOn: String?

    subscript(exam: ResultExam) -> PerExam {
        get { exam == .step1 ? step1 : step2ck }
        set { if exam == .step1 { step1 = newValue } else { step2ck = newValue } }
    }

    init(step1: PerExam = PerExam(), step2ck: PerExam = PerExam(),
         practiceAskedOn: String? = nil, practiceOffOn: String? = nil) {
        self.step1 = step1
        self.step2ck = step2ck
        self.practiceAskedOn = practiceAskedOn
        self.practiceOffOn = practiceOffOn
    }

    /// Reads `examResults` from raw JSON (an empty memory when it isn't an object).
    init(jsonData: Data) {
        let object = (try? JSONDecoder().decode([String: AnyJSON].self, from: jsonData)) ?? [:]
        self.init(json: object)
    }

    /// Reads the `examResults` object, ignoring anything it doesn't know.
    init(json: [String: AnyJSON]) {
        func str(_ v: AnyJSON?) -> String? { if case let .string(s)? = v { return s }; return nil }
        func per(_ v: AnyJSON?) -> PerExam {
            guard case let .object(o)? = v else { return PerExam() }
            return PerExam(waitingOn: str(o["waitingOn"]), declinedOn: str(o["declinedOn"]))
        }
        step1 = per(json["step1"])
        step2ck = per(json["step2ck"])
        practiceAskedOn = str(json["practiceAskedOn"])
        practiceOffOn = str(json["practiceOffOn"])
    }
}

/// The player's latest Step 1 / Step 2 CK row in the exam log (`planner_exams`).
struct ExamLogRow: Equatable, Sendable {
    let exam: ResultExam
    /// planned / taken / passed / failed (the Kit also writes "planned").
    let status: String
    let score: Int?
    let examDate: String?
}

struct PracticeExam: Identifiable, Equatable, Sendable {
    let id: String
    let exam: ResultExam
    let form: String
    let takenOn: String
    let percentCorrect: Int?
    let predictedScore: Int?
}

/// An answer that passed the checks, or the message to show.
enum Checked<Value: Equatable>: Equatable {
    case ok(Value)
    case failed(String)

    var isOK: Bool { if case .ok = self { return true }; return false }
}

struct CheckedResult: Equatable, Sendable {
    let exam: ResultExam
    let status: ExamResultStatus
    let score: Int?
}

/// What a score report gives: percent correct, or a three-digit score.
enum PracticeReports: Sendable { case percent, score }

struct PracticeForm: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let reports: PracticeReports
    /// Used for the pass estimate. Only forms on the passing mark's scale count.
    let counts: Bool
}

struct PassEstimate: Equatable, Sendable {
    /// Estimated chance of passing, 5 to 95, in steps of 5.
    let chance: Int
    /// Recent average on the passing mark's scale, one decimal.
    let average: Double
    let passing: Int
    /// How many practice exams it is based on.
    let basedOn: Int
    /// Newest minus oldest of those used; nil with one exam.
    let change: Int?
    let version: Int
}

enum ExamResultRules {
    /// Ask how the exam went this many days after the exam date (results take 3 to 4 weeks).
    static let askAfterDays = 21
    /// "Still waiting" (or closing the card): ask again after this many days.
    static let askAgainDays = 14
    /// Stop asking this long after the exam date.
    static let stopAskingDays = 365
    /// Offer the tracker on Home in this many days before the exam date.
    static let practiceWindowDays = 70
    /// At most once in this many days, and not if one was added in that time.
    static let practiceEveryDays = 7

    /// The one line about research, wherever scores are entered. Word for word as on the web.
    static let privacyLine = "Your scores are private. Without your name, they help us check and improve the estimate. You can opt out in Settings."

    /// Beside every estimate (owner-approved wording, Dec 14).
    static let estimateDisclaimer = "For educational purposes only. Don’t use it to decide when or whether to sit your exam: trust your NBME score report and its analysis. We’re still gathering data to make this estimate better."
    /// The short form, for one-line summaries.
    static let estimateDisclaimerShort = "For educational purposes only. Trust your NBME score report."
    /// The Play tab's slim row, where "estimated" can't fit beside the percentage.
    static let estimateDisclaimerHome = "Estimate for educational purposes only. Trust your NBME score report."
    /// Before there is an estimate.
    static let estimateDisclaimerBefore = "The estimate is for educational purposes only."

    // MARK: Forms

    /// Practice exam forms, by exam. Stored as the id; "other" covers anything new.
    /// Step 1 NBME reports percent correct (EPC), the passing mark's scale, so it
    /// counts; UWSA and Free 120 are on other scales (charted, not counted).
    /// Step 2 CK NBME and UWSA report a three-digit score, so they count.
    static func practiceForms(_ exam: ResultExam) -> [PracticeForm] {
        switch exam {
        case .step1:
            return (25...33).map { PracticeForm(id: "nbme_\($0)", label: "NBME \($0)", reports: .percent, counts: true) } + [
                PracticeForm(id: "uwsa_1", label: "UWSA 1", reports: .percent, counts: false),
                PracticeForm(id: "uwsa_2", label: "UWSA 2", reports: .percent, counts: false),
                PracticeForm(id: "uwsa_3", label: "UWSA 3", reports: .percent, counts: false),
                PracticeForm(id: "free_120", label: "Free 120", reports: .percent, counts: false),
                PracticeForm(id: "other", label: "Other", reports: .percent, counts: false),
            ]
        case .step2ck:
            return (9...15).map { PracticeForm(id: "nbme_\($0)", label: "NBME \($0)", reports: .score, counts: true) } + [
                PracticeForm(id: "uwsa_1", label: "UWSA 1", reports: .score, counts: true),
                PracticeForm(id: "uwsa_2", label: "UWSA 2", reports: .score, counts: true),
                PracticeForm(id: "uwsa_3", label: "UWSA 3", reports: .score, counts: true),
                PracticeForm(id: "free_120", label: "Free 120", reports: .percent, counts: false),
                PracticeForm(id: "other", label: "Other", reports: .score, counts: false),
            ]
        }
    }

    static func formOf(_ exam: ResultExam, _ id: String) -> PracticeForm? {
        practiceForms(exam).first { $0.id == id }
    }

    static func formLabel(_ exam: ResultExam, _ id: String) -> String {
        formOf(exam, id)?.label ?? id
    }

    // MARK: Passing marks

    /// The passing marks the estimate measures against. Step 1: about 61% correct
    /// on an NBME practice exam, on average. Step 2 CK: 218 (from July 1, 2025).
    static func passing(_ exam: ResultExam) -> (value: Int, reports: PracticeReports, label: String) {
        switch exam {
        case .step1: return (61, .percent, "About 61% correct on an NBME practice exam is what it takes to pass, on average.")
        case .step2ck: return (218, .score, "Step 2 CK passes at 218.")
        }
    }

    /// Step 2 CK's passing score by exam date, newest first (usmle.org).
    static let step2ckPassingScores: [(from: String, score: Int)] = [
        (from: "2025-07-01", score: 218),
        (from: "2022-07-01", score: 214),
    ]

    /// The passing score on that exam date; today's (218) without a date.
    static func step2ckPassingScore(examDate: String?) -> Int {
        guard let examDate, isDay(examDate) else { return step2ckPassingScores[0].score }
        return (step2ckPassingScores.first { $0.from <= examDate } ?? step2ckPassingScores[step2ckPassingScores.count - 1]).score
    }

    /// Step 2 CK is scored: the score and the passing score on its date decide.
    static func step2ckStatus(score: Int, examDate: String?) -> ExamResultStatus {
        score >= step2ckPassingScore(examDate: examDate) ? .passed : .failed
    }

    // MARK: Days

    static func isDay(_ s: String?) -> Bool {
        guard let s else { return false }
        return s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }

    private static let utcDay: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Whole days from a to b (b − a). Both `YYYY-MM-DD`; 0 when either isn't a day.
    static func dayDiff(_ a: String, _ b: String) -> Int {
        guard let da = utcDay.date(from: a), let db = utcDay.date(from: b) else { return 0 }
        return Int((db.timeIntervalSince(da) / 86_400).rounded())
    }

    static func isFinal(_ status: String?) -> Bool { status == "passed" || status == "failed" }

    // MARK: When to offer or ask

    /// Which exam to ask "How did it go?" about today, or nil. The target exam,
    /// 3 weeks to a year after its date, with no final result yet, not declined,
    /// and not answered "still waiting" (or closed) in the last 2 weeks.
    static func dueResultAsk(targetExam: ResultExam?, examDate: String?, today: String,
                             resultStatus: String?, memory: ExamAskMemory?) -> ResultExam? {
        guard let targetExam, let examDate, isDay(examDate) else { return nil }
        let since = dayDiff(examDate, today)
        if since < askAfterDays || since > stopAskingDays { return nil }
        if isFinal(resultStatus) { return nil }
        let mem = memory?[targetExam]
        if mem?.declinedOn != nil { return nil }
        if let waiting = mem?.waitingOn, isDay(waiting), dayDiff(waiting, today) < askAgainDays { return nil }
        return targetExam
    }

    /// Whether to offer the tracker on Home today: in the 10 weeks before the
    /// exam, at most once a week, never after "Don't show this on Home", and not
    /// in a week when the player already added one.
    static func duePracticeAsk(targetExam: ResultExam?, examDate: String?, today: String,
                               lastTakenOn: String?, memory: ExamAskMemory?) -> Bool {
        guard targetExam != nil, let examDate, isDay(examDate) else { return false }
        let until = dayDiff(today, examDate)
        if until <= 0 || until > practiceWindowDays { return false }
        if memory?.practiceOffOn != nil { return false }
        if let asked = memory?.practiceAskedOn, isDay(asked), dayDiff(asked, today) < practiceEveryDays { return false }
        if let last = lastTakenOn, isDay(last), dayDiff(last, today) < practiceEveryDays { return false }
        return true
    }

    // MARK: Checks

    /// The web's `asInt`: blank is nothing, a number is rounded, anything else is invalid.
    fileprivate enum Parsed: Equatable { case none, invalid, value(Int) }
    fileprivate static func asInt(_ raw: String?) -> Parsed {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return .none }
        guard let d = Double(s), d.isFinite else { return .invalid }
        return .value(Int(jsRound(d)))
    }

    /// JavaScript's `Math.round`: halves go up. Both apps must round the same way.
    static func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    /// The after-the-exam answer, checked the way `save_exam_result` checks it.
    /// Step 1 is pass/fail: passed, failed or taken (still waiting). Step 2 CK is
    /// a score: give the score (pass or fail follows from it and the exam date),
    /// or taken with no score for "still waiting".
    static func checkResult(exam rawExam: String?, status rawStatus: String?, score rawScore: String?,
                            examDate: String? = nil) -> Checked<CheckedResult> {
        guard let exam = rawExam.flatMap(ResultExam.init(rawValue:)) else { return .failed("Pick Step 1 or Step 2 CK.") }
        if exam == .step1 {
            guard let status = rawStatus.flatMap(ExamResultStatus.init(rawValue:)) else { return .failed("Pick an answer.") }
            return .ok(CheckedResult(exam: exam, status: status, score: nil))
        }
        if rawStatus == ExamResultStatus.taken.rawValue { return .ok(CheckedResult(exam: exam, status: .taken, score: nil)) }
        switch asInt(rawScore) {
        case .none: return .failed("Enter your score.")
        case .invalid: return .failed("Enter a score between 1 and 300.")
        case .value(let n):
            guard (1...300).contains(n) else { return .failed("Enter a score between 1 and 300.") }
            return .ok(CheckedResult(exam: exam, status: step2ckStatus(score: n, examDate: examDate), score: n))
        }
    }

    /// A practice exam, checked the way `save_practice_exam` checks it. Each form
    /// keeps only the number its score report gives; the other is dropped.
    static func checkPractice(id rawID: String?, exam rawExam: String?, form rawForm: String?, takenOn rawTakenOn: String?,
                              percentCorrect rawPercent: String?, predictedScore rawPredicted: String?,
                              today: String) -> Checked<PracticeExam> {
        let id = rawID ?? ""
        guard id.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#,
                       options: .regularExpression) != nil
        else { return .failed("Something went wrong. Reload and try again.") }
        guard let exam = rawExam.flatMap(ResultExam.init(rawValue:)) else { return .failed("Pick Step 1 or Step 2 CK.") }
        let form = (rawForm ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if form.isEmpty || form.count > 60 { return .failed("Pick which practice exam.") }
        let takenOn = rawTakenOn ?? ""
        guard isDay(takenOn) else { return .failed("Add the date you took it.") }
        // Tomorrow is allowed: a player ahead of the server's idea of "today".
        if dayDiff(today, takenOn) > 1 { return .failed("That date is in the future.") }
        var percentValue: Int?
        var predictedValue: Int?
        switch asInt(rawPercent) {
        case .invalid: return .failed("Percent correct is between 0 and 100.")
        case .value(let n):
            guard (0...100).contains(n) else { return .failed("Percent correct is between 0 and 100.") }
            percentValue = n
        case .none: break
        }
        switch asInt(rawPredicted) {
        case .invalid: return .failed("Enter a score between 1 and 300.")
        case .value(let n):
            guard (1...300).contains(n) else { return .failed("Enter a score between 1 and 300.") }
            predictedValue = n
        case .none: break
        }
        let reports = formOf(exam, form)?.reports
        let pct = reports == .score ? nil : percentValue
        let score = reports == .percent ? nil : predictedValue
        if pct == nil && score == nil {
            return .failed(reports == .score ? "Add your score." : "Add your percent correct.")
        }
        return .ok(PracticeExam(id: id.lowercased(), exam: exam, form: form, takenOn: takenOn,
                                percentCorrect: pct, predictedScore: score))
    }

    /// "62%" or "248", whichever the practice exam reported.
    static func practiceValue(percentCorrect: Int?, predictedScore: Int?) -> String {
        if let p = percentCorrect { return "\(p)%" }
        return predictedScore.map(String.init) ?? ""
    }

    // MARK: Pass estimate

    /// Bump when the method or its numbers change, so research can tell estimates apart.
    static let estimateVersion = 1
    /// Use at most this many recent practice exams that count…
    static let estimateMaxExams = 4
    /// …taken within this many days of the newest one.
    static let estimateWindowDays = 56

    /// How far one practice exam can land from the real result (perExam), and
    /// how far the method can be off (method), on the exam's own scale.
    /// Starting values, to be replaced by what players' real results show.
    static func estimateSpread(_ exam: ResultExam) -> (perExam: Double, method: Double) {
        exam == .step1 ? (5, 4) : (9, 7)
    }

    /// Standard normal CDF (Abramowitz and Stegun 7.1.26), so both apps get the same number.
    static func normalCdf(_ z: Double) -> Double {
        let t = 1 / (1 + 0.3275911 * abs(z) / 2.0.squareRoot())
        let y = 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-(z * z) / 2)
        return z >= 0 ? (1 + y) / 2 : (1 - y) / 2
    }

    /// Estimated chance of passing from the player's recent practice exams: up to
    /// 4 that count, from the 8 weeks before the newest, weighted 4, 3, 2, 1
    /// (newest most), against the passing mark given how far practice exams and
    /// this method can be off. Rounded to 5 and kept between 5 and 95.
    static func passEstimate(_ practice: [PracticeExam], exam: ResultExam) -> PassEstimate? {
        let passing = passing(exam)
        func valueOf(_ p: PracticeExam) -> Int? { passing.reports == .percent ? p.percentCorrect : p.predictedScore }
        // Newest first; ties keep their order, as JavaScript's stable sort does.
        let usable = practice.enumerated()
            .filter { $0.element.exam == exam && formOf(exam, $0.element.form)?.counts == true && valueOf($0.element) != nil }
            .sorted { $0.element.takenOn != $1.element.takenOn ? $0.element.takenOn > $1.element.takenOn : $0.offset < $1.offset }
            .map(\.element)
        guard let newest = usable.first else { return nil }
        let used = Array(usable.filter { dayDiff($0.takenOn, newest.takenOn) <= estimateWindowDays }.prefix(estimateMaxExams))
        let weights = used.indices.map { Double(estimateMaxExams - $0) }
        let total = weights.reduce(0, +)
        let average = zip(used, weights).reduce(0.0) { $0 + Double(valueOf($1.0) ?? 0) * $1.1 } / total
        let spreadParts = estimateSpread(exam)
        let spread = ((spreadParts.perExam * spreadParts.perExam) / Double(used.count) + spreadParts.method * spreadParts.method).squareRoot()
        let raw = normalCdf((average - Double(passing.value)) / spread) * 100
        let chance = min(95, max(5, Int(jsRound(raw / 5)) * 5))
        let oldest = used[used.count - 1]
        return PassEstimate(
            chance: chance,
            average: jsRound(average * 10) / 10,
            passing: passing.value,
            basedOn: used.count,
            change: used.count > 1 ? (valueOf(newest) ?? 0) - (valueOf(oldest) ?? 0) : nil,
            version: estimateVersion)
    }

    /// Plain words for the estimate.
    static func estimateWords(_ chance: Int) -> String {
        if chance >= 85 { return "On track to pass" }
        if chance >= 60 { return "Likely to pass" }
        if chance >= 40 { return "Close to the line" }
        return "Not there yet"
    }
}

// MARK: - Store (port of actions.ts and server.ts)

/// The one card the Play tab shows, in the web Home's order: how the exam went
/// comes before the tracker offer (the two windows never overlap anyway).
enum ExamHomeCard: Equatable {
    case result(ResultExam)
    case practice(ResultExam)
    /// `opensTracker`: tapping it opens the tracker ("See your progress").
    case thanks(String, opensTracker: Bool)
}

@MainActor
@Observable
final class ExamResultsStore {

    static let shared = ExamResultsStore()

    // MARK: State

    private(set) var memory = ExamAskMemory()
    /// The latest row for each exam, a final result winning over a newer "planned" one.
    private(set) var results: [ResultExam: ExamLogRow] = [:]
    /// Newest first.
    private(set) var practice: [PracticeExam] = []
    private(set) var loaded = false
    /// The card picked for today. Kept while it's on screen, because showing
    /// the practice card writes `practiceAskedOn`, which would otherwise hide it.
    private(set) var homeCard: ExamHomeCard?
    private var homeCardDay: String?
    private var shownNudges: Set<String> = []

    /// `profiles.target_exam` / `exam_date`, read with the rest (as the web's
    /// loadExamState does) for when StudyProfileStore hasn't loaded.
    private var loadedTarget: ResultExam?
    private var loadedExamDate: String?
    private var loadedUser: UUID?

    /// DEBUG only: everything stays on the phone. `-examResultsSample after`
    /// puts Step 1 25 days ago; `before` puts it 30 days ahead with practice
    /// exams; add `step2ck` for Step 2 CK (e.g. `before-step2ck`).
    let isSample: Bool
    private var sampleTarget: ResultExam?
    private var sampleExamDate: String?

    private init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-examResultsSample") {
            isSample = true
            let mode = i + 1 < args.count ? args[i + 1] : "after"
            let exam: ResultExam = mode.contains("step2ck") ? .step2ck : .step1
            sampleTarget = exam
            let offset = mode.contains("before") ? 30 : -25
            func day(_ n: Int) -> String { LocalDay.key(Calendar.current.date(byAdding: .day, value: n, to: Date()) ?? Date()) }
            sampleExamDate = day(offset)
            if mode.contains("before") {
                func pe(_ form: String, _ d: Int, _ v: Int) -> PracticeExam {
                    let reports = ExamResultRules.formOf(exam, form)?.reports ?? .percent
                    return PracticeExam(id: UUID().uuidString.lowercased(), exam: exam, form: form, takenOn: day(d),
                                        percentCorrect: reports == .percent ? v : nil, predictedScore: reports == .score ? v : nil)
                }
                practice = exam == .step1
                    ? [pe("uwsa_1", -9, 70), pe("nbme_30", -12, 64), pe("nbme_28", -26, 58), pe("nbme_27", -40, 52)]
                    : [pe("uwsa_1", -9, 236), pe("nbme_13", -12, 231), pe("nbme_11", -26, 222)]
            }
            loaded = true
        } else {
            isSample = false
        }
        #else
        isSample = false
        #endif
    }

    private var account: AccountManager { AccountManager.shared }
    private var supabase: SupabaseClient { account.supabase }
    private var study: StudyProfileStore { StudyProfileStore.shared }

    /// `app_config.enable_exam_results`, off by default. DEBUG builds can force
    /// it on with `-examResultsOn` (or the sample).
    var isEnabled: Bool {
        #if DEBUG
        if isSample || ProcessInfo.processInfo.arguments.contains("-examResultsOn") { return true }
        #endif
        return ServerConfig.shared.bool("enable_exam_results", default: false)
    }

    /// On, and an account with an email (the web skips anonymous players).
    var isAvailable: Bool { isEnabled && (isSample || account.accountEmail != nil) }

    var targetExam: ResultExam? {
        if isSample { return sampleTarget }
        return study.profileLoaded ? study.targetExam : loadedTarget
    }

    var examDate: String? {
        if isSample { return sampleExamDate }
        return study.profileLoaded ? study.examDate : loadedExamDate
    }

    /// The date of that exam: its own row's, else the profile's when it's the
    /// target exam. Decides Step 2 CK's passing score, and goes with the result.
    func resultExamDate(_ exam: ResultExam) -> String? {
        results[exam]?.examDate ?? (targetExam == exam ? examDate : nil)
    }

    func estimate(_ exam: ResultExam) -> PassEstimate? {
        ExamResultRules.passEstimate(practice, exam: exam)
    }

    // MARK: Reading

    private struct ProfileRow: Decodable, Sendable {
        let target_exam: String?
        let exam_date: String?
        let nudges: AnyJSON?
    }
    private struct LogRow: Decodable, Sendable {
        let exam: String
        let status: String
        let score: Int?
        let exam_date: String?
    }
    private struct PracticeRow: Decodable, Sendable {
        let id: String
        let exam: String
        let form: String
        let taken_on: String
        let percent_correct: Int?
        let predicted_score: Int?
    }

    /// The player's targets, results and practice exams. RLS keeps every read to their own rows.
    func refresh() async {
        guard isAvailable else { reset(); return }
        if isSample { pickHomeCard(); return }
        guard let uid = account.authUserID else { reset(); return }
        // Another account on this phone: nothing of the last one carries over.
        if loadedUser != uid { reset(); loadedUser = uid }
        async let profile: [ProfileRow]? = try? supabase
            .from("profiles")
            .select("target_exam, exam_date, nudges")
            .eq("id", value: uid.uuidString)
            .limit(1)
            .execute()
            .value
        async let log: [LogRow]? = try? supabase
            .from("planner_exams")
            .select("exam, status, score, exam_date, updated_at")
            .in("exam", values: ["step1", "step2ck"])
            .filter("deleted_at", operator: "is", value: "null")
            .order("updated_at", ascending: false)
            .execute()
            .value
        async let practiceRows: [PracticeRow]? = try? supabase
            .from("practice_exams")
            .select("id, exam, form, taken_on, percent_correct, predicted_score")
            .filter("deleted_at", operator: "is", value: "null")
            .order("taken_on", ascending: false)
            .order("created_at", ascending: false)
            .limit(200)
            .execute()
            .value
        let (p, l, pr) = await (profile, log, practiceRows)

        if let row = p?.first {
            loadedTarget = row.target_exam.flatMap(ResultExam.init(rawValue:))
            loadedExamDate = row.exam_date
            memory = ExamAskMemory(json: Self.examResultsObject(row.nudges))
        }
        if let l {
            var picked: [ResultExam: ExamLogRow] = [:]
            for r in l {
                guard let exam = ResultExam(rawValue: r.exam) else { continue }
                let row = ExamLogRow(exam: exam, status: r.status, score: r.score, examDate: r.exam_date)
                // Same pick as save_exam_result: a final result wins over a newer "planned" row.
                if let had = picked[exam], !(ExamResultRules.isFinal(row.status) && !ExamResultRules.isFinal(had.status)) { continue }
                picked[exam] = row
            }
            results = picked
        }
        if let pr {
            practice = pr.compactMap { r in
                ResultExam(rawValue: r.exam).map {
                    PracticeExam(id: r.id, exam: $0, form: r.form, takenOn: r.taken_on,
                                 percentCorrect: r.percent_correct, predictedScore: r.predicted_score)
                }
            }
        }
        // A failed read is not "nothing there": only offer or ask once everything loaded.
        if p != nil, l != nil, pr != nil { loaded = true }
        pickHomeCard()
    }

    /// Forget the previous account's answers (sign-out, account switch).
    func reset() {
        if isSample { return }
        memory = ExamAskMemory()
        results = [:]
        practice = []
        loaded = false
        homeCard = nil
        homeCardDay = nil
        loadedTarget = nil
        loadedExamDate = nil
        loadedUser = nil
    }

    // MARK: Home card

    /// Which card is due today, by the shared rules.
    func dueHomeCard(today: String) -> ExamHomeCard? {
        guard isAvailable, loaded else { return nil }
        let target = targetExam
        if let exam = ExamResultRules.dueResultAsk(targetExam: target, examDate: examDate, today: today,
                                                   resultStatus: target.flatMap { results[$0]?.status }, memory: memory) {
            return .result(exam)
        }
        if let target, ExamResultRules.duePracticeAsk(targetExam: target, examDate: examDate, today: today,
                                                      lastTakenOn: practice.first { $0.exam == target }?.takenOn, memory: memory) {
            return .practice(target)
        }
        return nil
    }

    private func pickHomeCard() {
        let today = LocalDay.key()
        if homeCard != nil, homeCardDay == today { return }
        homeCard = dueHomeCard(today: today)
        homeCardDay = today
    }

    /// The card is gone: answered, declined or closed.
    func closeHomeCard() { homeCard = nil }

    /// A short "thank you" in the card's place, which fades by itself.
    func thank(_ text: String, opensTracker: Bool = false) {
        let card = ExamHomeCard.thanks(text, opensTracker: opensTracker)
        homeCard = card
        Task {
            try? await Task.sleep(for: .seconds(5))
            if homeCard == card { homeCard = nil }
        }
    }

    /// `nudge_shown` once per card per launch; the practice card also notes
    /// that it was shown this week (the web's `practice_shown`).
    func cardShown(_ card: ExamHomeCard) {
        let nudge: String
        switch card {
        case .result(let exam): nudge = "exam_result_\(exam.rawValue)"
        // As on the web: the shown event is per exam, the others say "practice_exam".
        case .practice(let exam): nudge = "practice_exam_\(exam.rawValue)"
        case .thanks: return
        }
        guard !shownNudges.contains(nudge) else { return }
        shownNudges.insert(nudge)
        AnalyticsManager.shared.track("nudge_shown", properties: ["nudge": nudge])
        if case .practice = card { Task { await remember(.practiceShown) } }
    }

    // MARK: Writing (same calls as the web)

    enum SaveError: LocalizedError {
        case notSignedIn, invalid(String), failed
        var errorDescription: String? {
            switch self {
            case .notSignedIn: return "Sign in to save this."
            case .invalid(let message): return message
            case .failed: return "Could not save that. Try again."
            }
        }
    }

    /// The real result, through `save_exam_result`. Step 2 CK sends the score and
    /// its exam date: the score and the passing score on that date decide passed or
    /// failed (as the web's `saveExamResult`). "Still waiting" never carries a score,
    /// and remembers today, so we ask again in two weeks. Returns the status saved.
    @discardableResult
    func saveResult(exam: ResultExam, status: ExamResultStatus, score: String?) async throws -> ExamResultStatus {
        guard isAvailable else { throw SaveError.notSignedIn }
        let date = exam == .step2ck ? resultExamDate(.step2ck) : nil
        let checked = ExamResultRules.checkResult(exam: exam.rawValue, status: status.rawValue,
                                                  score: exam == .step2ck && status != .taken ? score : nil,
                                                  examDate: date)
        guard case let .ok(value) = checked else {
            if case let .failed(message) = checked { throw SaveError.invalid(message) }
            throw SaveError.failed
        }
        if !isSample {
            do {
                try await supabase
                    .rpc("save_exam_result", params: [
                        "p_exam": AnyJSON.string(value.exam.rawValue),
                        "p_status": AnyJSON.string(value.status.rawValue),
                        "p_score": value.score.map { AnyJSON.integer($0) } ?? .null,
                        "p_exam_date": date.map { AnyJSON.string($0) } ?? .null,
                    ])
                    .execute()
            } catch {
                print("⚠️ save_exam_result failed: \(error.localizedDescription)")
                throw SaveError.failed
            }
        }
        results[value.exam] = ExamLogRow(exam: value.exam, status: value.status.rawValue,
                                         score: value.score, examDate: date ?? results[value.exam]?.examDate)
        if value.status == .taken { await remember(.snoozed(value.exam)) }
        return value.status
    }

    /// Adds a practice exam. The value goes in as whatever that form reports.
    /// The id is made by the caller, so a retry never adds a second row.
    func savePractice(id: String, exam: ResultExam, form: String, takenOn: String, value: String) async throws {
        guard isAvailable else { throw SaveError.notSignedIn }
        let reports = ExamResultRules.formOf(exam, form)?.reports ?? ExamResultRules.passing(exam).reports
        let checked = ExamResultRules.checkPractice(
            id: id, exam: exam.rawValue, form: form, takenOn: takenOn,
            percentCorrect: reports == .percent ? value : nil,
            predictedScore: reports == .score ? value : nil,
            today: LocalDay.key())
        guard case let .ok(p) = checked else {
            if case let .failed(message) = checked { throw SaveError.invalid(message) }
            return
        }
        if !isSample {
            do {
                try await supabase
                    .rpc("save_practice_exam", params: [
                        "p_id": AnyJSON.string(p.id),
                        "p_exam": AnyJSON.string(p.exam.rawValue),
                        "p_form": AnyJSON.string(p.form),
                        "p_taken_on": AnyJSON.string(p.takenOn),
                        "p_percent_correct": p.percentCorrect.map { AnyJSON.integer($0) } ?? .null,
                        "p_predicted_score": p.predictedScore.map { AnyJSON.integer($0) } ?? .null,
                    ])
                    .execute()
            } catch {
                print("⚠️ save_practice_exam failed: \(error.localizedDescription)")
                throw SaveError.failed
            }
        }
        practice.removeAll { $0.id == p.id }
        practice.insert(p, at: 0)
        practice.sort { $0.takenOn > $1.takenOn }
        AnalyticsManager.shared.track("practice_exam_saved", properties: ["exam": p.exam.rawValue, "form": p.form])
    }

    /// Soft delete through `delete_practice_exam`. Hidden at once, put back if it fails.
    func deletePractice(_ item: PracticeExam) async throws {
        guard isAvailable else { throw SaveError.notSignedIn }
        let before = practice
        practice.removeAll { $0.id == item.id }
        if isSample { return }
        do {
            try await supabase
                .rpc("delete_practice_exam", params: ["p_id": AnyJSON.string(item.id)])
                .execute()
        } catch {
            print("⚠️ delete_practice_exam failed: \(error.localizedDescription)")
            practice = before
            throw SaveError.failed
        }
    }

    enum AskMemoryChange {
        /// "Rather not say": never ask about that exam again.
        case declined(ResultExam)
        /// "Not now" or "Still waiting": ask again in two weeks.
        case snoozed(ResultExam)
        case practiceShown
        /// "Don't show this on Home".
        case practiceOff
    }

    /// Remembers an answer that is not a result, in `profiles.nudges.examResults`.
    /// Read-modify-write of `nudges`, keeping every other key, as the web does.
    func remember(_ change: AskMemoryChange) async {
        let today = LocalDay.key()
        func apply(_ m: inout [String: AnyJSON]) {
            func setPer(_ exam: ResultExam, _ key: String) {
                var per: [String: AnyJSON] = [:]
                if case let .object(o)? = m[exam.rawValue] { per = o }
                per[key] = .string(today)
                m[exam.rawValue] = .object(per)
            }
            switch change {
            case .declined(let exam): setPer(exam, "declinedOn")
            case .snoozed(let exam): setPer(exam, "waitingOn")
            case .practiceShown: m["practiceAskedOn"] = .string(today)
            case .practiceOff: m["practiceOffOn"] = .string(today)
            }
        }

        // Locally first, so the card doesn't come back while the write is out.
        var local = Self.memoryJSON(memory)
        apply(&local)
        memory = ExamAskMemory(json: local)

        guard isAvailable, !isSample, let uid = account.authUserID else { return }
        struct NudgesRow: Decodable, Sendable { let nudges: AnyJSON? }
        do {
            let rows: [NudgesRow] = try await supabase
                .from("profiles")
                .select("nudges")
                .eq("id", value: uid.uuidString)
                .limit(1)
                .execute()
                .value
            var nudges: [String: AnyJSON] = [:]
            if case let .object(o)? = rows.first?.nudges { nudges = o }
            var exam = Self.examResultsObject(rows.first?.nudges)
            apply(&exam)
            nudges["examResults"] = .object(exam)
            try await supabase
                .from("profiles")
                .update(["nudges": AnyJSON.object(nudges)])
                .eq("id", value: uid.uuidString)
                .execute()
        } catch {
            print("⚠️ rememberExamAsk failed: \(error.localizedDescription)")
        }
    }

    private static func examResultsObject(_ nudges: AnyJSON?) -> [String: AnyJSON] {
        guard case let .object(n)? = nudges, case let .object(e)? = n["examResults"] else { return [:] }
        return e
    }

    private static func memoryJSON(_ m: ExamAskMemory) -> [String: AnyJSON] {
        func per(_ p: ExamAskMemory.PerExam) -> AnyJSON {
            var o: [String: AnyJSON] = [:]
            if let w = p.waitingOn { o["waitingOn"] = .string(w) }
            if let d = p.declinedOn { o["declinedOn"] = .string(d) }
            return .object(o)
        }
        var o: [String: AnyJSON] = ["step1": per(m.step1), "step2ck": per(m.step2ck)]
        if let a = m.practiceAskedOn { o["practiceAskedOn"] = .string(a) }
        if let f = m.practiceOffOn { o["practiceOffOn"] = .string(f) }
        return o
    }
}

// MARK: - Shared bits

private let roundsGradient = LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)

/// "Dec 4", or "Dec 4, 2026" with the year.
private func dayLabel(_ day: String, year: Bool = false) -> String {
    guard let date = StudyProfileStore.localDate(day) else { return day }
    return year ? date.formatted(.dateTime.month(.abbreviated).day().year()) : date.formatted(.dateTime.month(.abbreviated).day())
}

// MARK: - Play tab card

/// One slim row at a time on the Play tab (it doesn't scroll): "How did Step 1
/// go?" after the exam, or the tracker offer before it. Answers open in sheets.
struct ExamResultsHomeCard: View {
    /// Changes when a case finishes, so the card can refresh.
    let refreshKey: Int

    @Environment(\.scenePhase) private var scenePhase
    @State private var answering: ResultExam?
    @State private var addingFor: ResultExam?
    @State private var showingTracker = false
    @State private var confirmingClose: ResultExam?

    private var store: ExamResultsStore { ExamResultsStore.shared }

    var body: some View {
        Group {
            if store.isAvailable, let card = store.homeCard {
                content(card)
                    .padding(.horizontal, 20)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .onAppear { store.cardShown(card) }
            }
        }
        .animation(.spring(duration: 0.35), value: store.homeCard)
        .task(id: "\(refreshKey)-\(AccountManager.shared.authUserID?.uuidString ?? "")-\(store.isAvailable)") {
            await store.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refresh() } }
        }
        .sheet(item: $answering) { exam in
            ExamResultSheet(exam: exam, nudge: ExamResultSheet.Nudge(
                onAnswered: { status in
                    AnalyticsManager.shared.track("nudge_completed", properties: ["nudge": "exam_result_\(exam.rawValue)", "answer": exam == .step2ck && status != .taken ? "score" : status.rawValue])
                    store.thank(status == .taken ? "Good luck. We’ll check back in two weeks." : "Thank you, and congratulations on getting it done.")
                },
                onDeclined: {
                    AnalyticsManager.shared.track("nudge_completed", properties: ["nudge": "exam_result_\(exam.rawValue)", "answer": "declined"])
                    store.closeHomeCard()
                    Task { await store.remember(.declined(exam)) }
                }))
        }
        .sheet(item: $addingFor) { exam in
            PracticeExamSheet(exam: exam, lockExam: true) {
                store.thank("Added. See your progress", opensTracker: true)
            }
        }
        .sheet(isPresented: $showingTracker) {
            PracticeExamsView()
        }
        .confirmationDialog("Practice exams on Home", isPresented: Binding(
            get: { confirmingClose != nil }, set: { if !$0 { confirmingClose = nil } }), titleVisibility: .hidden) {
            Button("Not now") {
                AnalyticsManager.shared.track("nudge_dismissed", properties: ["nudge": "practice_exam"])
                store.closeHomeCard()
            }
            Button("Don’t show this on Home") {
                AnalyticsManager.shared.track("nudge_completed", properties: ["nudge": "practice_exam", "answer": "off"])
                store.closeHomeCard()
                Task { await store.remember(.practiceOff) }
            }
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-practiceExamsPreview") { showingTracker = true }
        }
        #endif
    }

    @ViewBuilder
    private func content(_ card: ExamHomeCard) -> some View {
        switch card {
        case .result(let exam): resultRow(exam)
        case .practice(let exam): practiceRow(exam)
        case .thanks(let text, let opensTracker): thanksRow(text, opensTracker: opensTracker)
        }
    }

    // "How did Step 1 go?" / "Got your Step 2 CK score?"
    private func resultRow(_ exam: ResultExam) -> some View {
        row(icon: "checkmark.seal.fill",
            title: exam == .step1 ? "How did Step 1 go?" : "What was your Step 2 CK score?",
            // Shortened to fit two lines; the sheet has the web's full sentence.
            subtitle: "Your answer makes the pass estimate more accurate. It stays private.",
            onTap: { answering = exam },
            trailing: { EmptyView() },
            onClose: {
                AnalyticsManager.shared.track("nudge_dismissed", properties: ["nudge": "exam_result_\(exam.rawValue)"])
                store.closeHomeCard()
                Task { await store.remember(.snoozed(exam)) }
            })
        .accessibilityIdentifier("home.examResult")
    }

    // "Keep track of your practice exams" / "60% estimated chance of passing Step 1"
    private func practiceRow(_ exam: ResultExam) -> some View {
        let estimate = store.estimate(exam)
        return row(icon: "chart.line.uptrend.xyaxis",
                   // The web's "NN% estimated chance of passing Step 1" doesn't fit one line
                   // on the Play tab (it doesn't scroll), so "estimate" moves to the second line.
                   title: estimate.map { "\($0.chance)% chance of passing \(exam.name)" } ?? "Keep track of your practice exams",
                   subtitle: estimate == nil ? ExamResultRules.estimateDisclaimerBefore : ExamResultRules.estimateDisclaimerHome,
                   onTap: { showingTracker = true },
                   trailing: {
                       Button {
                           addingFor = exam
                       } label: {
                           Image(systemName: "plus")
                               .font(.system(size: 13, weight: .bold))
                               .foregroundStyle(.white)
                               .padding(7)
                               .background(Circle().fill(roundsGradient))
                       }
                       .accessibilityLabel("Add a practice exam")
                   },
                   onClose: { confirmingClose = exam })
        .accessibilityIdentifier("home.practiceExam")
    }

    private func thanksRow(_ text: String, opensTracker: Bool) -> some View {
        Button {
            if opensTracker { showingTracker = true }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                Text(text)
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(opensTracker ? Color.blue : Color.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(rowBackground)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!opensTracker)
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
    }

    private func row<Trailing: View>(icon: String, title: String, subtitle: String,
                                     onTap: @escaping () -> Void,
                                     @ViewBuilder trailing: () -> Trailing,
                                     onClose: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onTap()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(subtitle)
                            .font(.system(.caption, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            trailing()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(Circle().fill(Color(.tertiarySystemFill)))
            }
            .accessibilityLabel("Not now")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(rowBackground)
    }
}

// MARK: - The tracker (port of ExamTracker)

/// Practice exams: the estimate, scores over time, the list, and the real result.
struct PracticeExamsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var exam: ResultExam = .step1
    @State private var adding = false
    @State private var editingResult = false
    @State private var errorMessage: String?

    private var store: ExamResultsStore { ExamResultsStore.shared }
    private var mine: [PracticeExam] { store.practice.filter { $0.exam == exam } }
    private var other: ResultExam { exam == .step1 ? .step2ck : .step1 }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Exam", selection: $exam) {
                        ForEach(ResultExam.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
                    .accessibilityIdentifier("practiceExams.exam")

                    EstimateCard(exam: exam, estimate: store.estimate(exam))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                .listRowSeparator(.hidden)

                if ScoreChart.shows(exam: exam, practice: store.practice) {
                    Section("Your scores") {
                        ScoreChart(exam: exam, practice: store.practice)
                    }
                }

                Section {
                    Button {
                        adding = true
                    } label: {
                        Label("Add a practice exam", systemImage: "plus.circle.fill")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                    }
                    .accessibilityIdentifier("practiceExams.add")
                    if mine.isEmpty {
                        Text("None yet.\(store.practice.contains { $0.exam == other } ? " You have \(other.name) scores on the other tab." : "")")
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(mine) { p in practiceRow(p) }
                            .onDelete { offsets in
                                let items = offsets.map { mine[$0] }
                                for item in items { delete(item) }
                            }
                    }
                } header: {
                    Text("Your \(exam.name) practice exams")
                }

                Section {
                    resultRow
                } header: {
                    Text("Your real result")
                } footer: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Once you have it, adding your result helps us make the estimate more accurate for the next class.")
                        Text(ExamResultRules.privacyLine)
                    }
                }
            }
            .navigationTitle("Practice exams")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .animation(.snappy, value: exam)
            .task { await store.refresh() }
            .onAppear {
                exam = store.targetExam ?? store.practice.first?.exam ?? .step1
                AnalyticsManager.shared.track("practice_tracker_opened", properties: ["exam": exam.rawValue])
            }
            .sheet(isPresented: $adding) {
                PracticeExamSheet(exam: exam, lockExam: true)
            }
            .sheet(isPresented: $editingResult) {
                ExamResultSheet(exam: exam)
            }
            .alert("Couldn't change that", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func practiceRow(_ p: PracticeExam) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(ExamResultRules.formLabel(p.exam, p.form))
                    .lineLimit(1)
                Text(dayLabel(p.takenOn, year: true))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(ExamResultRules.practiceValue(percentCorrect: p.percentCorrect, predictedScore: p.predictedScore))
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(.system(.body, design: .rounded))
        .accessibilityElement(children: .combine)
    }

    private var resultRow: some View {
        let row = store.results[exam]
        let final = ExamResultRules.isFinal(row?.status)
        return Button {
            editingResult = true
        } label: {
            HStack {
                Text(exam.name)
                    .foregroundStyle(Color.primary)
                Spacer()
                Text(ExamResultSheet.summary(exam, row))
                    .foregroundStyle(final ? Color.primary : Color.secondary)
                    .fontWeight(final ? .semibold : .regular)
                Text(final ? "Edit" : "Add")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
            .font(.system(.body, design: .rounded))
        }
        .accessibilityIdentifier("practiceExams.result")
    }

    private func delete(_ p: PracticeExam) {
        Task {
            do { try await store.deletePractice(p) }
            catch { errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save that. Try again." }
        }
    }
}

/// The big number, in words, what it's based on, and what it isn't.
private struct EstimateCard: View {
    let exam: ResultExam
    let estimate: PassEstimate?

    var body: some View {
        let passing = ExamResultRules.passing(exam)
        let unit = passing.reports == .percent ? "%" : ""
        VStack(alignment: .leading, spacing: 6) {
            if let estimate {
                Text("ESTIMATED CHANCE OF PASSING \(exam.name.uppercased())")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Text("\(estimate.chance)%")
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .foregroundStyle(roundsGradient)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(ExamResultRules.estimateWords(estimate.chance))
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                Text(basedOnLine(estimate, passing: passing.value, unit: unit))
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                Text(ExamResultRules.estimateDisclaimer)
                    .font(.system(.caption, design: .rounded).weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .accessibilityIdentifier("practiceExams.disclaimer")
                Text("Practice exams can miss your real result by several points either way, and more of them make the estimate steadier.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.tertiary)
            } else {
                Text("Your \(exam.name) estimate")
                    .font(.system(.headline, design: .rounded))
                Text(exam == .step1
                     ? "Add an NBME practice exam and Rounds will estimate your chance of passing. UWSA and Free 120 are on different scales, so they show on your chart but don’t change the estimate."
                     : "Add an NBME or UWSA practice exam and Rounds will estimate your chance of passing.")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(.secondary)
                Text(ExamResultRules.estimateDisclaimerBefore)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(estimate == nil
                      ? AnyShapeStyle(Color(.secondarySystemGroupedBackground))
                      : AnyShapeStyle(LinearGradient(colors: [.blue.opacity(0.08), .purple.opacity(0.14)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing)))
        )
        .accessibilityIdentifier("practiceExams.estimate")
    }

    private func basedOnLine(_ e: PassEstimate, passing: Int, unit: String) -> String {
        let count = e.basedOn == 1 ? "practice exam" : "\(e.basedOn) practice exams"
        let average = e.average == e.average.rounded() ? String(Int(e.average)) : String(format: "%.1f", e.average)
        var line = "Based on your last \(count), newest counted most: \(average)\(unit) against about \(passing)\(unit) to pass"
        if let change = e.change, change != 0 {
            let n = abs(change)
            line += ", \(change > 0 ? "up" : "down") \(n) \(n == 1 ? "point" : "points") since the first of them"
        }
        return line + "."
    }
}

/// Scores over time, with the passing mark as a dashed line. Counted forms are filled dots.
private struct ScoreChart: View {
    let exam: ResultExam
    let practice: [PracticeExam]

    private struct Point: Identifiable {
        let id: String
        let index: Int
        let value: Int
        let counts: Bool
        let label: String
        let day: String
    }

    /// Drawn once there are two scores on the passing mark's scale.
    static func shows(exam: ResultExam, practice: [PracticeExam]) -> Bool {
        ScoreChart(exam: exam, practice: practice).points.count >= 2
    }

    private var points: [Point] {
        let passing = ExamResultRules.passing(exam)
        return practice
            .filter { $0.exam == exam }
            .compactMap { p -> (PracticeExam, Int)? in
                guard let v = passing.reports == .percent ? p.percentCorrect : p.predictedScore else { return nil }
                return (p, v)
            }
            .sorted { $0.0.takenOn < $1.0.takenOn }
            .enumerated()
            .map { i, pair in
                Point(id: pair.0.id, index: i, value: pair.1,
                      counts: ExamResultRules.formOf(exam, pair.0.form)?.counts ?? false,
                      label: ExamResultRules.formLabel(exam, pair.0.form), day: pair.0.takenOn)
            }
    }

    var body: some View {
        let points = points
        if points.count >= 2 {
            let passing = ExamResultRules.passing(exam)
            let unit = passing.reports == .percent ? "%" : ""
            let values = points.map(\.value) + [passing.value]
            let lo = Int((Double((values.min() ?? 0) - 3) / 5).rounded(.down)) * 5
            let hi = Int((Double((values.max() ?? 0) + 3) / 5).rounded(.up)) * 5
            VStack(alignment: .leading, spacing: 6) {
                Chart {
                    RuleMark(y: .value("Pass", passing.value))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .annotation(position: .top, alignment: .trailing) {
                            Text("Pass ≈ \(passing.value)\(unit)")
                                .font(.system(size: 10, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    ForEach(points) { pt in
                        LineMark(x: .value("Exam", pt.index), y: .value("Score", pt.value))
                            .foregroundStyle(Color.blue)
                            .interpolationMethod(.linear)
                    }
                    ForEach(points) { pt in
                        PointMark(x: .value("Exam", pt.index), y: .value("Score", pt.value))
                            .symbol {
                                Circle()
                                    .strokeBorder(Color.blue, lineWidth: 2)
                                    .background(Circle().fill(pt.counts ? Color.blue : Color(.systemBackground)))
                                    .frame(width: 10, height: 10)
                            }
                            .accessibilityLabel("\(pt.label), \(dayLabel(pt.day))")
                            .accessibilityValue("\(pt.value)\(unit)")
                    }
                }
                .chartYScale(domain: lo...hi)
                .chartXScale(domain: 0...(points.count - 1))
                .chartXAxis {
                    AxisMarks(values: [0, points.count - 1]) { v in
                        // First and last dates, anchored inward so neither is clipped.
                        AxisValueLabel(anchor: v.as(Int.self) == 0 ? .topLeading : .topTrailing) {
                            if let i = v.as(Int.self), points.indices.contains(i) {
                                Text(dayLabel(points[i].day))
                            }
                        }
                    }
                }
                .frame(height: 170)
                .accessibilityLabel("Your \(exam.name) practice scores over time")
                if exam == .step1, points.contains(where: { !$0.counts }) {
                    Text("Open dots (UWSA, Free 120) are on a different scale and don’t change the estimate.")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

// MARK: - Add a practice exam

/// Which form, when, and the number its score report gives.
struct PracticeExamSheet: View {
    let exam: ResultExam
    /// Fixed to `exam` (the tracker's tab, the Home card's exam).
    var lockExam = false
    var onSaved: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var chosen: ResultExam = .step1
    @State private var form = ""
    @State private var date = Date()
    @State private var value = ""
    @State private var saving = false
    @State private var errorMessage: String?
    /// Made once per sheet, so a retry after a dropped connection edits the same row.
    @State private var id = UUID().uuidString.lowercased()
    @FocusState private var valueFocused: Bool

    private var store: ExamResultsStore { ExamResultsStore.shared }

    private var reports: PracticeReports {
        ExamResultRules.formOf(chosen, form)?.reports ?? ExamResultRules.passing(chosen).reports
    }

    private var range: ClosedRange<Date> {
        let today = Date()
        let past = Calendar.current.date(byAdding: .year, value: -3, to: today) ?? today
        return past...today
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if !lockExam {
                        Picker("For", selection: $chosen) {
                            ForEach(ResultExam.allCases) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: chosen) { _, _ in form = ""; value = "" }
                        .accessibilityIdentifier("practiceExam.exam")
                    }

                    VStack(spacing: 0) {
                        HStack {
                            Text("Practice exam")
                            Spacer()
                            Picker("Practice exam", selection: $form) {
                                Text("Choose one").tag("")
                                ForEach(ExamResultRules.practiceForms(chosen)) { Text($0.label).tag($0.id) }
                            }
                            .labelsHidden()
                            .tint(.purple)
                            .accessibilityIdentifier("practiceExam.form")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        Divider().padding(.leading, 16)
                        DatePicker("Date taken", selection: $date, in: range, displayedComponents: .date)
                            .tint(.purple)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        Divider().padding(.leading, 16)
                        HStack {
                            Text(reports == .percent ? "Percent correct" : "Score")
                            Spacer()
                            TextField(reports == .percent ? "e.g. 64" : "e.g. 235", text: $value)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .frame(width: 70)
                                .focused($valueFocused)
                                .accessibilityIdentifier("practiceExam.value")
                            if reports == .percent {
                                Text("%").fontWeight(.semibold).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .font(.system(.body, design: .rounded))
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )

                    if let note = countsNote {
                        Text(note)
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    GatePrimaryButton(title: "Add score", busyTitle: "Saving…", isBusy: saving, isEnabled: true) {
                        save()
                    }

                    Text(ExamResultRules.privacyLine)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(lockExam ? "Add a \(exam.name) practice exam" : "Add a practice exam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { valueFocused = false }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { chosen = exam }
    }

    /// Says when a form is charted but doesn't change the estimate.
    private var countsNote: String? {
        guard let f = ExamResultRules.formOf(chosen, form), !f.counts else { return nil }
        return "\(f.label) is on a different scale, so it shows on your chart but doesn’t change the estimate."
    }

    private func save() {
        valueFocused = false
        saving = true
        errorMessage = nil
        Task {
            do {
                try await store.savePractice(id: id, exam: chosen, form: form, takenOn: LocalDay.key(date), value: value)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onSaved()
                dismiss()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save that. Try again."
            }
            saving = false
        }
    }
}

// MARK: - The real result

/// "How did Step 1 go?" (pass/fail) or "What was your Step 2 CK score?" (the
/// score, which decides pass or fail by the passing score on the exam's date).
struct ExamResultSheet: View {
    /// Opened from the Play tab card: "Rather not say", and the card's analytics.
    struct Nudge {
        let onAnswered: (ExamResultStatus) -> Void
        let onDeclined: () -> Void
    }

    let exam: ResultExam
    var nudge: Nudge?

    @Environment(\.dismiss) private var dismiss
    @State private var score = ""
    @State private var saving = false
    @State private var errorMessage: String?
    @FocusState private var scoreFocused: Bool

    private var store: ExamResultsStore { ExamResultsStore.shared }

    /// "Passed", "248", "Waiting for results", "Not added yet".
    static func summary(_ exam: ResultExam, _ row: ExamLogRow?) -> String {
        // Step 2 CK is a score; pass/fail only when there's no score (e.g. from the Residency Kit).
        if exam == .step2ck, ExamResultRules.isFinal(row?.status), let score = row?.score { return "\(score)" }
        switch row?.status {
        case "passed": return "Passed"
        case "failed": return "Not passed"
        case "taken": return "Waiting for results"
        default: return "Not added yet"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(spacing: 16) {
                Text(exam == .step1 ? "How did Step 1 go?" : "What was your Step 2 CK score?")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .multilineTextAlignment(.center)
                Text("Your answer makes the pass estimate more accurate for the students who come after you. It stays private.")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if exam == .step1 {
                    GatePrimaryButton(title: "Passed", busyTitle: "Saving…", isBusy: saving, isEnabled: true) { answer(.passed) }
                    HStack(spacing: 12) {
                        secondary("Didn’t pass") { answer(.failed) }
                        secondary(nudge == nil ? "Waiting" : "Still waiting") { answer(.taken) }
                    }
                    .disabled(saving)
                } else {
                    HStack {
                        Text("Your score")
                        Spacer()
                        TextField("e.g. 248", text: $score)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .frame(width: 70)
                            .focused($scoreFocused)
                            .accessibilityIdentifier("examResult.score")
                    }
                    .font(.system(.body, design: .rounded))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
                    GatePrimaryButton(title: "Save score", busyTitle: "Saving…", isBusy: saving, isEnabled: true) { saveScore() }
                    secondary(nudge == nil ? "Waiting" : "Still waiting") { answer(.taken) }
                        .disabled(saving)
                }
                if let nudge {
                    Button("Rather not say") {
                        nudge.onDeclined()
                        dismiss()
                    }
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(.secondary)
                    .disabled(saving)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(.red)
                }
                Text(ExamResultRules.privacyLine)
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(exam.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { score = store.results[exam]?.score.map(String.init) ?? "" }
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.headline, design: .rounded))
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .foregroundStyle(.primary)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.tertiarySystemFill)))
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func saveScore() {
        // The status sent doesn't matter for a score: the score and the exam date decide.
        save(.passed, score: score)
    }

    private func answer(_ status: ExamResultStatus) {
        // "Still waiting" never carries a score.
        save(status, score: nil)
    }

    private func save(_ status: ExamResultStatus, score: String?) {
        scoreFocused = false
        saving = true
        errorMessage = nil
        Task {
            do {
                let saved = try await store.saveResult(exam: exam, status: status, score: score)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                nudge?.onAnswered(saved)
                dismiss()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save that. Try again."
            }
            saving = false
        }
    }
}

// MARK: - Settings row (port of ExamTrackerSummary)

/// Settings → Study: a one-line summary that opens the tracker.
struct PracticeExamsSettingsRow: View {
    @State private var showing = false

    private var store: ExamResultsStore { ExamResultsStore.shared }

    var body: some View {
        let exam = store.targetExam ?? store.practice.first?.exam ?? .step1
        let estimate = store.estimate(exam)
        let count = store.practice.filter { $0.exam == exam }.count
        Button {
            showing = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Practice exams")
                        .font(.body)
                        .foregroundStyle(Color.primary)
                    Group {
                        if let estimate {
                            Text("\(exam.name): \(estimate.chance)% estimated chance of passing · \(count) tracked")
                            Text(ExamResultRules.estimateDisclaimerShort)
                        } else if count > 0 {
                            Text("\(count) \(exam.name) practice \(count == 1 ? "exam" : "exams") tracked")
                        } else {
                            Text("Track your NBME, UWSA and Free 120 scores and see your estimated chance of passing.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .task { await store.refresh() }
        .sheet(isPresented: $showing) {
            PracticeExamsView()
        }
        .accessibilityIdentifier("settings.practiceExams")
    }
}
