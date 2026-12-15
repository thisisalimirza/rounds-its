//
//  ExamResults.swift
//  Rounds
//
//  Real exam results, for research: how a player's Step 1 / Step 2 CK went,
//  and their practice exam scores before it. Port of rounds-web
//  lib/exam-results (rules.ts, actions.ts, server.ts) and
//  components/app/ExamResults.tsx. The web wins any disagreement; the tests in
//  RoundsTests/ExamResultsTests.swift are the web's scripts/exam-results.test.ts.
//
//  | What                          | Server                                         |
//  |-------------------------------|------------------------------------------------|
//  | Step 1 pass/fail, Step 2 CK   | `save_exam_result` → `planner_exams`           |
//  | Practice exams                | `save_practice_exam`, `delete_practice_exam`   |
//  | When we asked, "rather not say"| `profiles.nudges.examResults` (local days)    |
//  | On/off                        | `app_config.enable_exam_results` (off)         |
//
//  Only for accounts with an email, like the web's `ready()`: an anonymous
//  profile is thrown away when the player signs in.
//
//  The pieces:
//    • ExamResultRules: when to ask, and what counts as a valid answer.
//    • ExamResultsStore: reads and writes, through the same calls as the web.
//    • ExamResultsHomeCard: one card on the Play tab ("How did Step 1 go?" or
//      "Took a practice exam?"), never two at once.
//    • MyExamsView: Settings → Study → My exams.
//

import Foundation
import SwiftUI
import Supabase

/// The exams we ask about are the same two a player can target.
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

enum ExamResultRules {
    /// Ask how the exam went this many days after the exam date (results take 3 to 4 weeks).
    static let askAfterDays = 21
    /// "Still waiting" (or closing the card): ask again after this many days.
    static let askAgainDays = 14
    /// Stop asking this long after the exam date.
    static let stopAskingDays = 365
    /// Ask about practice exams in this many days before the exam date.
    static let practiceWindowDays = 70
    /// At most once in this many days, and not if one was added in that time.
    static let practiceEveryDays = 7

    /// The one line every card shows about research use. Word for word as on the web.
    static let privacyLine = "Used without your name to see whether Rounds helps people pass. You can opt out in Settings."

    struct Form: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
    }

    /// Practice exam forms, by exam. Stored as the id; "other" covers anything new.
    static func practiceForms(_ exam: ResultExam) -> [Form] {
        let nbme = (exam == .step1 ? Array(25...33) : Array(9...15)).map { Form(id: "nbme_\($0)", label: "NBME \($0)") }
        return nbme + [
            Form(id: "uwsa_1", label: "UWSA 1"), Form(id: "uwsa_2", label: "UWSA 2"), Form(id: "uwsa_3", label: "UWSA 3"),
            Form(id: "free_120", label: "Free 120"),
            Form(id: "other", label: "Other"),
        ]
    }

    static func formLabel(_ exam: ResultExam, _ id: String) -> String {
        practiceForms(exam).first { $0.id == id }?.label ?? id
    }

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

    /// Whether to ask "Took a practice exam?" today: in the 10 weeks before the
    /// exam, at most once a week, never after "stop asking", and not in a week
    /// when the player already added one.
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

    /// The web's `asInt`: blank is nothing, a number is rounded, anything else is invalid.
    private enum Parsed: Equatable { case none, invalid, value(Int) }
    private static func asInt(_ raw: String?) -> Parsed {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return .none }
        guard let d = Double(s), d.isFinite else { return .invalid }
        return .value(Int(d.rounded()))
    }

    /// The after-the-exam answer, checked the way `save_exam_result` checks it.
    static func checkResult(exam rawExam: String?, status rawStatus: String?, score rawScore: String?) -> Checked<CheckedResult> {
        guard let exam = rawExam.flatMap(ResultExam.init(rawValue:)) else { return .failed("Pick Step 1 or Step 2 CK.") }
        guard let status = rawStatus.flatMap(ExamResultStatus.init(rawValue:)) else { return .failed("Pick an answer.") }
        // A stray score on Step 1 (pass/fail) is dropped, not sent.
        let parsed: Parsed = exam == .step1 ? .none : asInt(rawScore)
        switch parsed {
        case .none: return .ok(CheckedResult(exam: exam, status: status, score: nil))
        case .invalid: return .failed("Enter a score between 1 and 300.")
        case .value(let n):
            guard (1...300).contains(n) else { return .failed("Enter a score between 1 and 300.") }
            return .ok(CheckedResult(exam: exam, status: status, score: n))
        }
    }

    /// Step 2 CK is scored, so we ask for the score, not pass/fail. The USMLE
    /// minimum passing score (214 since July 2022) turns it into the status
    /// `save_exam_result` needs. Check this number when the USMLE changes it.
    static let step2ckPassingScore = 214

    /// "What was your Step 2 CK score?": a score is required here, and it decides passed or failed.
    static func checkStep2CKScore(_ raw: String?) -> Checked<CheckedResult> {
        let parsed = asInt(raw)
        guard case let .value(n) = parsed else {
            return .failed(parsed == .none ? "Add your score." : "Enter a score between 1 and 300.")
        }
        let status: ExamResultStatus = n >= step2ckPassingScore ? .passed : .failed
        return checkResult(exam: ResultExam.step2ck.rawValue, status: status.rawValue, score: String(n))
    }

    /// A practice exam, checked the way `save_practice_exam` checks it.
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
        let percent = asInt(rawPercent)
        let predicted = asInt(rawPredicted)
        var percentValue: Int?
        var predictedValue: Int?
        switch percent {
        case .invalid: return .failed("Percent correct is between 0 and 100.")
        case .value(let n):
            guard (0...100).contains(n) else { return .failed("Percent correct is between 0 and 100.") }
            percentValue = n
        case .none: break
        }
        switch predicted {
        case .invalid: return .failed("Enter a score between 1 and 300.")
        case .value(let n):
            guard (1...300).contains(n) else { return .failed("Enter a score between 1 and 300.") }
            predictedValue = n
        case .none: break
        }
        if percentValue == nil && predictedValue == nil {
            return .failed(exam == .step1 ? "Add your percent correct." : "Add your score.")
        }
        return .ok(PracticeExam(id: id.lowercased(), exam: exam, form: form, takenOn: takenOn,
                                percentCorrect: percentValue, predictedScore: predictedValue))
    }

    /// "62%" or "248", whichever the practice exam reported.
    static func practiceValue(percentCorrect: Int?, predictedScore: Int?) -> String {
        if let p = percentCorrect { return "\(p)%" }
        return predictedScore.map(String.init) ?? ""
    }
}

// MARK: - Store (port of actions.ts and server.ts)

/// The one card the Play tab shows, in the web Home's order: how the exam went
/// comes before a practice exam (the two windows never overlap anyway).
enum ExamHomeCard: Equatable {
    case result(ResultExam)
    case practice(ResultExam)
    case thanks(String)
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
    private var loadedUser: UUID?
    private var loadedExamDate: String?

    /// DEBUG only: everything stays on the phone. `-examResultsSample after`
    /// puts Step 1 25 days ago; `before` puts it 30 days ahead; add `step2ck`
    /// for Step 2 CK (e.g. `after-step2ck`).
    let isSample: Bool
    private var sampleTarget: ResultExam?
    private var sampleExamDate: String?

    private init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-examResultsSample") {
            isSample = true
            let mode = i + 1 < args.count ? args[i + 1] : "after"
            sampleTarget = mode.contains("step2ck") ? .step2ck : .step1
            let offset = mode.contains("before") ? 30 : -25
            sampleExamDate = LocalDay.key(Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date())
            if mode.contains("before") {
                func day(_ n: Int) -> String { LocalDay.key(Calendar.current.date(byAdding: .day, value: n, to: Date()) ?? Date()) }
                let exam = sampleTarget ?? .step1
                practice = [
                    PracticeExam(id: UUID().uuidString.lowercased(), exam: exam, form: exam == .step1 ? "nbme_30" : "nbme_13", takenOn: day(-12),
                                 percentCorrect: exam == .step1 ? 64 : nil, predictedScore: exam == .step1 ? nil : 241),
                    PracticeExam(id: UUID().uuidString.lowercased(), exam: exam, form: exam == .step1 ? "nbme_28" : "nbme_11", takenOn: day(-26),
                                 percentCorrect: exam == .step1 ? 58 : nil, predictedScore: exam == .step1 ? nil : 233),
                ]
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
        // A failed read is not "nothing there": only ask once everything loaded.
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

    /// Which card is due today, by the shared rules. Only "How did it go?"
    /// for now: the practice exam card is on hold while practice exams become
    /// a tracker players open themselves (owner's call, Dec 14). The rule
    /// (`duePracticeAsk`) stays ported and tested.
    func dueHomeCard(today: String) -> ExamHomeCard? {
        guard isAvailable, loaded else { return nil }
        let target = targetExam
        if let exam = ExamResultRules.dueResultAsk(targetExam: target, examDate: examDate, today: today,
                                                   resultStatus: target.flatMap { results[$0]?.status }, memory: memory) {
            return .result(exam)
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
    func thank(_ text: String) {
        homeCard = .thanks(text)
        Task {
            try? await Task.sleep(for: .seconds(4))
            if homeCard == .thanks(text) { homeCard = nil }
        }
    }

    /// `nudge_shown` once per card per launch; the practice card also notes
    /// that it was shown this week (the web's `practice_shown`).
    func cardShown(_ card: ExamHomeCard) {
        let nudge: String
        switch card {
        case .result(let exam): nudge = "exam_result_\(exam.rawValue)"
        // The web names the shown event per exam, and the others "practice_exam".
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

    /// "How did Step 1 go?" through `save_exam_result`. "Still waiting" also
    /// remembers today, so we ask again in two weeks.
    func saveResult(exam: ResultExam, status: ExamResultStatus, score: String?) async throws {
        guard isAvailable else { throw SaveError.notSignedIn }
        let checked = ExamResultRules.checkResult(exam: exam.rawValue, status: status.rawValue,
                                                  score: exam == .step2ck ? score : nil)
        guard case let .ok(value) = checked else {
            if case let .failed(message) = checked { throw SaveError.invalid(message) }
            return
        }
        if !isSample {
            do {
                try await supabase
                    .rpc("save_exam_result", params: [
                        "p_exam": AnyJSON.string(value.exam.rawValue),
                        "p_status": AnyJSON.string(value.status.rawValue),
                        "p_score": value.score.map { AnyJSON.integer($0) } ?? .null,
                    ])
                    .execute()
            } catch {
                print("⚠️ save_exam_result failed: \(error.localizedDescription)")
                throw SaveError.failed
            }
        }
        let had = results[value.exam]
        results[value.exam] = ExamLogRow(exam: value.exam, status: value.status.rawValue,
                                         score: value.score, examDate: had?.examDate)
        if value.status == .taken { await remember(.snoozed(value.exam)) }
    }

    /// Adds or edits a practice exam. The id is made here, so a retry never adds a second row.
    func savePractice(id: String = UUID().uuidString.lowercased(), exam: ResultExam, form: String, takenOn: String,
                      value: String) async throws {
        guard isAvailable else { throw SaveError.notSignedIn }
        let checked = ExamResultRules.checkPractice(
            id: id, exam: exam.rawValue, form: form, takenOn: takenOn,
            percentCorrect: exam == .step1 ? value : nil,
            predictedScore: exam == .step2ck ? value : nil,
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
        practice.append(p)
        practice.sort { $0.takenOn > $1.takenOn }
        AnalyticsManager.shared.track("practice_exam_saved", properties: ["exam": p.exam.rawValue])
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
        /// "Stop asking about practice exams".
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

// MARK: - Play tab card

/// One card at a time on the Play tab. Kept short, since the Play tab doesn't
/// scroll: the practice form opens in a sheet.
struct ExamResultsHomeCard: View {
    /// Changes when a case finishes, so the card can refresh.
    let refreshKey: Int

    @Environment(\.scenePhase) private var scenePhase
    @State private var showingPracticeForm = false
    @State private var answering: ResultExam?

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
            ExamResultSheet(exam: exam, row: store.results[exam], nudge: ExamResultSheet.Nudge(
                onAnswered: { status in
                    AnalyticsManager.shared.track("nudge_completed", properties: ["nudge": "exam_result_\(exam.rawValue)", "answer": status.rawValue])
                    store.thank(status == .taken ? "Good luck. We'll ask again in two weeks." : "Thank you. Saved to My exams in Settings.")
                },
                onDeclined: {
                    AnalyticsManager.shared.track("nudge_completed", properties: ["nudge": "exam_result_\(exam.rawValue)", "answer": "declined"])
                    store.closeHomeCard()
                    Task { await store.remember(.declined(exam)) }
                }))
        }
        .sheet(isPresented: $showingPracticeForm) {
            if case let .practice(exam) = store.homeCard {
                PracticeExamSheet(exam: exam, onStopAsking: {
                    stopAskingPractice()
                }, onSaved: {
                    store.thank("Saved. Add more any time in Settings → My exams.")
                })
            }
        }
    }

    @ViewBuilder
    private func content(_ card: ExamHomeCard) -> some View {
        switch card {
        case .result(let exam): resultCard(exam)
        case .practice(let exam): practiceCard(exam)
        case .thanks(let text): thanksCard(text)
        }
    }

    // "How did Step 1 go?": one slim row (the Play tab doesn't scroll);
    // the answers open in a sheet.
    private func resultCard(_ exam: ResultExam) -> some View {
        HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                answering = exam
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(exam == .step1 ? "How did Step 1 go?" : "Got your Step 2 CK score?")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(exam == .step1 ? "Passed, didn't pass, or still waiting" : "Add it, or tell us you're still waiting")
                            .font(.system(.caption, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            Button {
                AnalyticsManager.shared.track("nudge_dismissed", properties: ["nudge": "exam_result_\(exam.rawValue)"])
                store.closeHomeCard()
                Task { await store.remember(.snoozed(exam)) }
            } label: {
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
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
        )
        .accessibilityIdentifier("home.examResult")
    }

    // "Took a practice exam? Add your score."
    private func practiceCard(_ exam: ResultExam) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(title: "Took a practice exam? Add your score.", icon: "list.clipboard.fill") {
                AnalyticsManager.shared.track("nudge_dismissed", properties: ["nudge": "practice_exam"])
                store.closeHomeCard()
            }
            Text("You'll see your scores over time in My exams. \(ExamResultRules.privacyLine)")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                answerButton("Add a score", primary: true) { showingPracticeForm = true }
                    .frame(maxWidth: 160)
                Button("Stop asking about practice exams") { stopAskingPractice() }
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
        }
        .modifier(ExamCardBackground())
        .accessibilityIdentifier("home.practiceExam")
    }

    private func stopAskingPractice() {
        AnalyticsManager.shared.track("nudge_completed", properties: ["nudge": "practice_exam", "answer": "off"])
        store.closeHomeCard()
        Task { await store.remember(.practiceOff) }
    }

    private func thanksCard(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
            Text(text)
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .modifier(ExamCardBackground())
        .accessibilityElement(children: .combine)
    }

    private func header(title: String, icon: String, onClose: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(.top, 2)
            Text(title)
                .font(.system(.headline, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(Circle().fill(Color(.tertiarySystemFill)))
            }
            .accessibilityLabel("Not now")
        }
    }

    private func answerButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(primary ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(primary
                              ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                              : AnyShapeStyle(Color(.tertiarySystemFill)))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }
}

private struct ExamCardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
                    .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
            )
    }
}

// MARK: - Practice exam form

/// Add a practice exam: which exam, which form, the date and the number it reported.
struct PracticeExamSheet: View {
    let exam: ResultExam
    /// Shown only from the Play tab card.
    var onStopAsking: (() -> Void)?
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

    private var range: ClosedRange<Date> {
        let today = Date()
        let past = Calendar.current.date(byAdding: .year, value: -3, to: today) ?? today
        return past...today
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Picker("Exam", selection: $chosen) {
                        ForEach(ResultExam.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: chosen) { _, _ in form = ""; value = "" }
                    .accessibilityIdentifier("practiceExam.exam")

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
                            Text(chosen == .step1 ? "Percent correct" : "Score")
                            Spacer()
                            TextField(chosen == .step1 ? "e.g. 64" : "e.g. 245", text: $value)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .frame(width: 70)
                                .focused($valueFocused)
                                .accessibilityIdentifier("practiceExam.value")
                            if chosen == .step1 {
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

                    Text(ExamResultRules.privacyLine)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    GatePrimaryButton(title: "Save", busyTitle: "Saving…", isBusy: saving, isEnabled: true) {
                        save()
                    }

                    if let onStopAsking {
                        Button("Stop asking about practice exams") {
                            onStopAsking()
                            dismiss()
                        }
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.secondary)
                        .disabled(saving)
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Add a practice exam")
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

// MARK: - My exams (Settings → Study)

/// Real results and every practice exam with its score. Only the player sees them.
struct MyExamsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ResultExam?
    @State private var addingPractice = false
    @State private var errorMessage: String?

    private var store: ExamResultsStore { ExamResultsStore.shared }

    /// The target exam first.
    private var exams: [ResultExam] { store.targetExam == .step2ck ? [.step2ck, .step1] : [.step1, .step2ck] }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(exams) { exam in resultRow(exam) }
                } header: {
                    Text("Results")
                } footer: {
                    Text("Your real results and practice exam scores. Only you can see them.")
                }

                Section {
                    if store.practice.isEmpty {
                        Text("No practice exams yet. Add NBME and UWorld self-assessments as you take them to see your progress.")
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.practice) { p in practiceRow(p) }
                            .onDelete { offsets in
                                for i in offsets { delete(store.practice[i]) }
                            }
                    }
                    Button {
                        addingPractice = true
                    } label: {
                        Label("Add a practice exam", systemImage: "plus.circle.fill")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                    }
                    .accessibilityIdentifier("myExams.addPractice")
                } header: {
                    Text("Practice exams")
                } footer: {
                    Text(ExamResultRules.privacyLine)
                }
            }
            .navigationTitle("My exams")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await store.refresh() }
            .sheet(item: $editing) { exam in
                ExamResultSheet(exam: exam, row: store.results[exam])
            }
            .sheet(isPresented: $addingPractice) {
                PracticeExamSheet(exam: store.targetExam ?? .step1)
            }
            .alert("Couldn't change that", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func summary(_ exam: ResultExam, _ row: ExamLogRow?) -> String {
        // Step 2 CK is a score; pass/fail only when there's no score (e.g. from the Residency Kit).
        if exam == .step2ck, ExamResultRules.isFinal(row?.status), let score = row?.score { return "\(score)" }
        switch row?.status {
        case "passed": return "Passed" + (row?.score.map { " · \($0)" } ?? "")
        case "failed": return "Not passed" + (row?.score.map { " · \($0)" } ?? "")
        case "taken": return "Waiting for results"
        default: return "Not added"
        }
    }

    private func resultRow(_ exam: ResultExam) -> some View {
        let row = store.results[exam]
        let final = ExamResultRules.isFinal(row?.status)
        return Button {
            editing = exam
        } label: {
            HStack {
                Text(exam.name)
                    .foregroundStyle(Color.primary)
                Spacer()
                Text(summary(exam, row))
                    .foregroundStyle(final ? Color.primary : Color.secondary)
                    .fontWeight(final ? .semibold : .regular)
                Text(final ? "Edit" : "Add")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
            .font(.system(.body, design: .rounded))
        }
        .accessibilityIdentifier("myExams.result.\(exam.rawValue)")
    }

    private func practiceRow(_ p: PracticeExam) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(p.exam.name) · \(ExamResultRules.formLabel(p.exam, p.form))")
                    .lineLimit(1)
                Text(StudyProfileStore.longLabel(p.takenOn))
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

    private func delete(_ p: PracticeExam) {
        Task {
            do { try await store.deletePractice(p) }
            catch { errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save that. Try again." }
        }
    }
}

/// Add or change a Step 1 / Step 2 CK result.
struct ExamResultSheet: View {
    /// Opened from the Play tab card: "Still waiting" wording, "Rather not say", and the card's analytics.
    struct Nudge {
        let onAnswered: (ExamResultStatus) -> Void
        let onDeclined: () -> Void
    }

    let exam: ResultExam
    let row: ExamLogRow?
    var nudge: Nudge?

    @Environment(\.dismiss) private var dismiss
    @State private var score = ""
    @State private var saving = false
    @State private var errorMessage: String?
    @FocusState private var scoreFocused: Bool

    private var store: ExamResultsStore { ExamResultsStore.shared }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text(exam == .step1 ? "How did Step 1 go?" : "What was your Step 2 CK score?")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                if exam == .step1 {
                    GatePrimaryButton(title: "Passed", busyTitle: "Saving…", isBusy: saving, isEnabled: true) { answer(.passed) }
                    HStack(spacing: 12) {
                        secondary("Didn't pass") { answer(.failed) }
                        secondary(nudge == nil ? "Waiting" : "Still waiting") { answer(.taken) }
                    }
                    .disabled(saving)
                } else {
                    // Scored, not pass/fail: the score decides (step2ckPassingScore).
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
                    secondary("Still waiting") { answer(.taken) }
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
                Spacer()
            }
            .padding(20)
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
        .onAppear { score = row?.score.map(String.init) ?? "" }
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
        switch ExamResultRules.checkStep2CKScore(score) {
        case .ok(let value): answer(value.status)
        case .failed(let message): errorMessage = message
        }
    }

    private func answer(_ status: ExamResultStatus) {
        scoreFocused = false
        saving = true
        errorMessage = nil
        Task {
            do {
                try await store.saveResult(exam: exam, status: status, score: status == .taken ? nil : score)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                nudge?.onAnswered(status)
                dismiss()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save that. Try again."
            }
            saving = false
        }
    }
}
