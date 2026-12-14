//
//  StudyProfileStore.swift
//  Rounds
//
//  The study settings the web keeps on the server, read and written the same
//  way the web does, so a change on one app shows on the other:
//
//  | What                         | Server                                   | Web                                  |
//  |------------------------------|------------------------------------------|--------------------------------------|
//  | Exam date + countdown        | `profiles.exam_date` (date)              | profile form, home greeting line     |
//  | Target score                 | `profiles.target_score` (1–300)          | profile form                         |
//  | Show me in community activity| `profiles.show_in_activity`              | profile form                         |
//  | Include me in research       | `profiles.research_opt_out` (inverted)   | profile form                         |
//  | Count me in my class report  | `set_cohort_reporting(p_on)` RPC         | Settings → School                    |
//  | Daily goal ring              | today's `case_history` rows, goal of 3   | `GoalRing` on the daily card         |
//  | Faculty assignments          | `my_faculty_assignments()` RPC           | home panel + /app/assignments        |
//
//  Nothing here is kept on the phone: the server's answer wins every time it
//  loads. The one local number is today's case count, used only so a play
//  that is still queued for upload already moves the ring (the higher of the
//  two counts is shown, which is the generous answer).
//

import Foundation
import SwiftUI
import SwiftData
import Supabase

/// One assignment from the student's faculty, as `my_faculty_assignments` returns it.
struct FacultyAssignment: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case `case`, topic }
    /// Worked out by the server from `case_history`: played on or before the
    /// due day is done, played after it is late, not played yet is open.
    enum Status: String, Sendable { case done, late, open }

    let id: String
    let kind: Kind
    let caseID: UUID?
    let topic: String
    let title: String
    /// `YYYY-MM-DD`, the day it is due.
    let dueOn: String
    let status: Status
}

@MainActor
@Observable
final class StudyProfileStore {

    static let shared = StudyProfileStore()

    /// Same constant as the web's `DAILY_GOAL` in components/app/GoalRing.tsx.
    static let dailyGoal = 3

    // MARK: - State

    /// `YYYY-MM-DD`, or nil when not set.
    private(set) var examDate: String?
    /// `profiles.cohort_reporting`; the column defaults to true.
    private(set) var countedInClass = true
    /// `profiles.target_score`, 1–300, or nil.
    private(set) var targetScore: Int?
    /// `profiles.show_in_activity`; the column defaults to true.
    private(set) var showInActivity = true
    /// `profiles.research_opt_out`; nil until read (or if the column is missing).
    private(set) var researchOptOut: Bool?
    private(set) var assignments: [FacultyAssignment] = []
    /// Cases played today according to the server's `case_history`.
    private(set) var serverTodayCount: Int?
    /// True once the profile columns have been read for this account.
    private(set) var profileLoaded = false

    /// Sample data for screenshots: nothing is read from or written to the server.
    let isSample: Bool

    private init() {
        #if DEBUG
        isSample = ProcessInfo.processInfo.arguments.contains("-studyProfileSample")
        if isSample { loadSample() }
        #else
        isSample = false
        #endif
    }

    private var account: AccountManager { AccountManager.shared }
    private var supabase: SupabaseClient { account.supabase }

    /// Remote off switch (`app_config.enable_ios_study_profile`). On when the
    /// row is missing, since the web already ships all of this unswitched;
    /// setting it to false hides the home row and the Settings section.
    var isEnabled: Bool {
        isSample || ServerConfig.shared.bool("enable_ios_study_profile", default: true)
    }

    /// The research toggle stays hidden until players may update
    /// `profiles.research_opt_out` in production (the grant is missing, so the
    /// web's own toggle fails today). Turn on with `enable_ios_research_opt_out`.
    var researchToggleEnabled: Bool {
        isSample || ServerConfig.shared.bool("enable_ios_research_opt_out", default: false)
    }

    /// Profile fields are written only for real accounts, like
    /// `AccountManager.saveProfileDetails`: an anonymous profile row is thrown
    /// away when the player signs in (the claim doesn't carry these columns).
    var canEdit: Bool { isSample || account.accountEmail != nil }

    /// Days until the exam on the player's calendar, or nil when unset or past.
    var daysUntilExam: Int? { Self.daysUntil(examDate, today: LocalDay.key()) }

    var openAssignmentCount: Int { assignments.filter { $0.status == .open }.count }

    // MARK: - Rules shared with the web

    /// Port of `daysUntil` in rounds-web lib/profile-constants.ts: both days at
    /// noon UTC, rounded, and nothing once the day has passed.
    static func daysUntil(_ examDate: String?, today: String) -> Int? {
        guard let examDate, let exam = noonUTC(examDate), let now = noonUTC(today) else { return nil }
        let days = Int((exam.timeIntervalSince(now) / 86_400).rounded())
        return days >= 0 ? days : nil
    }

    static func noonUTC(_ day: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: "\(day)T12:00")
    }

    /// A `YYYY-MM-DD` day as a date on the player's own calendar (for pickers and labels).
    static func localDate(_ day: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: "\(day)T12:00")
    }

    /// "Apr 12", as the web's assignment list writes due days.
    static func shortLabel(_ day: String) -> String {
        guard let date = localDate(day) else { return day }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "April 12, 2027".
    static func longLabel(_ day: String) -> String {
        guard let date = localDate(day) else { return day }
        return date.formatted(.dateTime.month(.wide).day().year())
    }

    /// Today's goal progress: the server's count, or the phone's when that is
    /// higher (a play still waiting to upload). Capped at the goal like the web.
    func todayCount(local: Int) -> Int {
        max(serverTodayCount ?? 0, local)
    }

    // MARK: - Loading

    /// Reads everything for the signed-in account. Safe to call often.
    func refresh() async {
        if isSample { return }
        guard let uid = account.authUserID else { return }
        async let profile: Void = loadProfile(uid: uid)
        async let assigned: Void = loadAssignments()
        async let today: Void = loadTodayCount(uid: uid)
        _ = await (profile, assigned, today)
    }

    private struct ProfileRow: Decodable, Sendable {
        let exam_date: String?
        let cohort_reporting: Bool?
        let target_score: Int?
        let show_in_activity: Bool?
    }
    private struct ResearchRow: Decodable, Sendable { let research_opt_out: Bool? }

    private func loadProfile(uid: UUID) async {
        do {
            let rows: [ProfileRow] = try await supabase
                .from("profiles")
                .select("exam_date, cohort_reporting, target_score, show_in_activity")
                .eq("id", value: uid.uuidString)
                .limit(1)
                .execute()
                .value
            examDate = rows.first?.exam_date
            countedInClass = rows.first?.cohort_reporting != false
            targetScore = rows.first?.target_score
            showInActivity = rows.first?.show_in_activity != false
            profileLoaded = true
            // Its own read, as on the web, so a missing column can't break the rest.
            let research: [ResearchRow]? = try? await supabase
                .from("profiles")
                .select("research_opt_out")
                .eq("id", value: uid.uuidString)
                .limit(1)
                .execute()
                .value
            researchOptOut = research?.first.map { $0.research_opt_out ?? false }
        } catch {
            print("⚠️ study profile load failed: \(error.localizedDescription)")
        }
    }

    private struct AssignmentRow: Decodable, Sendable {
        let id: String?
        let kind: String?
        let case_id: String?
        let topic: String?
        let title: String?
        let due_on: String?
        let status: String?
    }

    private func loadAssignments() async {
        do {
            let rows: [AssignmentRow] = try await supabase
                .rpc("my_faculty_assignments")
                .execute()
                .value
            // Same filtering as the web's mapFacultyRows: drop anything malformed.
            assignments = rows.compactMap { row in
                guard let id = row.id, let title = row.title, let due = row.due_on,
                      let kind = row.kind.flatMap(FacultyAssignment.Kind.init(rawValue:)),
                      let status = row.status.flatMap(FacultyAssignment.Status.init(rawValue:))
                else { return nil }
                return FacultyAssignment(
                    id: id, kind: kind,
                    caseID: row.case_id.flatMap(UUID.init(uuidString:)),
                    topic: row.topic ?? title,
                    title: title, dueOn: due, status: status
                )
            }
        } catch {
            // Keep what was shown; a failed read is not "nothing assigned".
            print("⚠️ assignments load failed: \(error.localizedDescription)")
        }
    }

    private struct PlayedRow: Decodable, Sendable { let played_at: String? }

    /// Today's plays on the server, between the player's local midnights, the
    /// same window the web counts for its goal ring.
    private func loadTodayCount(uid: UUID) async {
        let start = Calendar.current.startOfDay(for: Date())
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return }
        let iso = ISO8601DateFormatter()
        do {
            let rows: [PlayedRow] = try await supabase
                .from("case_history")
                .select("played_at")
                .eq("user_id", value: uid.uuidString)
                .gte("played_at", value: iso.string(from: start))
                .lt("played_at", value: iso.string(from: end))
                .limit(200)
                .execute()
                .value
            serverTodayCount = rows.count
        } catch {
            print("⚠️ today count load failed: \(error.localizedDescription)")
        }
    }

    /// Forget the previous account's answers (sign-out, account switch).
    func reset() {
        if isSample { return }
        examDate = nil
        countedInClass = true
        targetScore = nil
        showInActivity = true
        researchOptOut = nil
        assignments = []
        serverTodayCount = nil
        profileLoaded = false
    }

    // MARK: - Writing (same columns and RPC as the web)

    enum SaveError: LocalizedError {
        case notSignedIn, noProfile, badScore
        var errorDescription: String? {
            switch self {
            case .badScore: return "Enter a score between 1 and 300."
            case .notSignedIn: return "Save your progress to an account first."
            case .noProfile: return "We couldn't find your profile. Please try again."
            }
        }
    }

    private struct ExamRow: Decodable, Sendable { let exam_date: String? }

    /// Writes `profiles.exam_date` (nil clears it), as the web's profile form does.
    func saveExamDate(_ day: String?) async throws {
        if isSample { examDate = day; return }
        guard canEdit, let uid = account.authUserID else { throw SaveError.notSignedIn }
        // An explicit null, so clearing the date really clears it.
        let value: AnyJSON = day.map { .string($0) } ?? .null
        let rows: [ExamRow] = try await supabase
            .from("profiles")
            .update(["exam_date": value])
            .eq("id", value: uid.uuidString)
            .select("exam_date")
            .execute()
            .value
        guard let row = rows.first else { throw SaveError.noProfile }
        examDate = row.exam_date
        AnalyticsManager.shared.track("exam_date_saved", properties: ["has_date": row.exam_date != nil])
    }

    private struct ScoreRow: Decodable, Sendable { let target_score: Int? }

    /// Writes `profiles.target_score` (nil clears it). Same 1–300 rule as the web.
    func saveTargetScore(_ score: Int?) async throws {
        if let score, !(1...300).contains(score) { throw SaveError.badScore }
        if isSample { targetScore = score; return }
        guard canEdit, let uid = account.authUserID else { throw SaveError.notSignedIn }
        let value: AnyJSON = score.map { .integer($0) } ?? .null
        let rows: [ScoreRow] = try await supabase
            .from("profiles")
            .update(["target_score": value])
            .eq("id", value: uid.uuidString)
            .select("target_score")
            .execute()
            .value
        guard let row = rows.first else { throw SaveError.noProfile }
        targetScore = row.target_score
    }

    private struct ActivityRow: Decodable, Sendable { let show_in_activity: Bool? }

    /// Writes `profiles.show_in_activity`, as the web's profile form does.
    func setShowInActivity(_ on: Bool) async throws {
        if isSample { showInActivity = on; return }
        guard canEdit, let uid = account.authUserID else { throw SaveError.notSignedIn }
        let rows: [ActivityRow] = try await supabase
            .from("profiles")
            .update(["show_in_activity": AnyJSON.bool(on)])
            .eq("id", value: uid.uuidString)
            .select("show_in_activity")
            .execute()
            .value
        guard let row = rows.first else { throw SaveError.noProfile }
        showInActivity = row.show_in_activity != false
    }

    private struct OptOutRow: Decodable, Sendable { let research_opt_out: Bool? }

    /// Writes `profiles.research_opt_out`. Needs the update grant (see researchToggleEnabled).
    func setResearchOptOut(_ optOut: Bool) async throws {
        if isSample { researchOptOut = optOut; return }
        guard canEdit, let uid = account.authUserID else { throw SaveError.notSignedIn }
        let rows: [OptOutRow] = try await supabase
            .from("profiles")
            .update(["research_opt_out": AnyJSON.bool(optOut)])
            .eq("id", value: uid.uuidString)
            .select("research_opt_out")
            .execute()
            .value
        guard let row = rows.first else { throw SaveError.noProfile }
        researchOptOut = row.research_opt_out ?? false
    }

    /// Calls `set_cohort_reporting`, then shows whatever the server kept.
    /// Mirrors the web: a null answer counts as on.
    func setCountedInClass(_ on: Bool) async throws {
        if isSample { countedInClass = on; return }
        guard canEdit else { throw SaveError.notSignedIn }
        let kept: Bool? = try await supabase
            .rpc("set_cohort_reporting", params: ["p_on": AnyJSON.bool(on)])
            .execute()
            .value
        countedInClass = kept != false
        AnalyticsManager.shared.track("cohort_reporting_changed", properties: ["on": countedInClass])
    }

    // MARK: - Sample data (DEBUG screenshots)

    #if DEBUG
    private func loadSample() {
        let cal = Calendar.current
        func day(_ offset: Int) -> String { LocalDay.key(cal.date(byAdding: .day, value: offset, to: Date()) ?? Date()) }
        examDate = day(42)
        countedInClass = true
        targetScore = 250
        showInActivity = true
        researchOptOut = false
        serverTodayCount = 2
        profileLoaded = true
        let cases = CaseLibrary.getSampleCases()
        let first = cases.first
        let second = cases.dropFirst().first
        assignments = [
            FacultyAssignment(id: "s1", kind: .case, caseID: first?.id, topic: first?.diagnosis ?? "Case",
                              title: first?.diagnosis ?? "Case", dueOn: day(-3), status: .done),
            FacultyAssignment(id: "s2", kind: .topic, caseID: nil, topic: "Cardiology",
                              title: "Cardiology", dueOn: day(-1), status: .late),
            FacultyAssignment(id: "s3", kind: .case, caseID: second?.id, topic: second?.diagnosis ?? "Case",
                              title: second?.diagnosis ?? "Case", dueOn: day(2), status: .open),
            FacultyAssignment(id: "s4", kind: .topic, caseID: nil, topic: "Renal",
                              title: "Renal", dueOn: day(6), status: .open),
        ]
    }
    #endif
}
