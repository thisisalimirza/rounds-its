//
//  LeaderboardService.swift
//  Rounds
//
//  Every leaderboard read and write, through the same server functions the web
//  app uses, so the two can't disagree about who is on top.
//
//  Reads: `web_leaderboard(p_board, p_scope, p_since, p_limit)`. Postgres ranks
//  once, over the whole field, and marks the caller's own row with `is_me`.
//  The previous design fetched up to 100 rows from two stores (CloudKit and
//  Supabase), merged them on the phone and ranked the union, so "your rank"
//  was only ever your rank among whatever that phone happened to download.
//
//  Writes: `set_web_school` and `set_web_display_name`. The second is where the
//  server checks a name (2–20 characters, allowed characters, a blocklist, not
//  already taken). The app used to upsert `leaderboard_entries` directly, which
//  skipped all of that. Scores are not written from here at all: the
//  `player_progress_to_leaderboard` trigger copies totals over whenever
//  `sync_progress` runs, and `leaderboard_enforce_totals` overwrites anything a
//  client sends.
//
//  Two writes have no RPC yet and go to the caller's own row directly, which
//  RLS allows: the visibility column (school-only vs. global) and leaving the
//  board. Neither can carry a name, so neither gets round the name checks.
//  See the hand-over notes for the RPC that would replace them.
//

import Foundation
import Supabase
import SwiftData

// MARK: - Boards and groups

/// What is being counted. Mirrors the web's BOARDS table.
enum LeaderboardBoard: String, CaseIterable, Identifiable, Sendable {
    case today
    case week
    case allTime
    case rapidDaily
    case rapidRandom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .today: return "Today"
        case .week: return "This Week"
        case .allTime: return "All Time"
        case .rapidDaily: return "Daily Rapid"
        case .rapidRandom: return "Random Rapid"
        }
    }

    /// SF Symbol for the board's chip.
    var icon: String {
        switch self {
        case .today: return "sun.max.fill"
        case .week: return "calendar"
        case .allTime: return "trophy.fill"
        case .rapidDaily: return "bolt.fill"
        case .rapidRandom: return "shuffle"
        }
    }

    /// The phrase after "You're #3 …".
    var phrase: String {
        switch self {
        case .today: return "today"
        case .week: return "this week"
        case .allTime: return "all time"
        case .rapidDaily: return "in today's Daily Rapid Fire"
        case .rapidRandom: return "in Random Rapid Fire"
        }
    }

    var isRapid: Bool { self == .rapidDaily || self == .rapidRandom }

    /// `p_board` for web_leaderboard.
    fileprivate var rpcBoard: String {
        switch self {
        case .today, .week: return "period"
        case .allTime: return "all_time"
        case .rapidDaily: return "rapid_daily"
        case .rapidRandom: return "rapid"
        }
    }

    /// `p_since`: the start of the window, matching the web. "Today" is the
    /// device's local midnight, the same rule the Daily Case uses; "This Week"
    /// is a rolling seven days, not a calendar week.
    fileprivate func since(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .today: return calendar.startOfDay(for: now)
        case .week: return now.addingTimeInterval(-7 * 86_400)
        case .allTime, .rapidDaily, .rapidRandom: return nil
        }
    }
}

/// Who is being compared. Mirrors the web's scope chips.
enum LeaderboardGroup: String, CaseIterable, Identifiable, Sendable {
    case everyone = "global"
    case year = "year"
    case school = "school"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .everyone: return "globe.americas.fill"
        case .year: return "graduationcap.fill"
        case .school: return "building.columns.fill"
        }
    }
}

/// Values the web accepts for `profiles.school_year` (lib/profile-constants.ts).
enum SchoolYear: String, CaseIterable, Identifiable, Sendable {
    case ms1 = "MS1", ms2 = "MS2", ms3 = "MS3", ms4 = "MS4"
    case resident = "Resident", other = "Other"

    var id: String { rawValue }

    /// SF Symbol shown beside the year.
    var icon: String {
        switch self {
        case .ms1: return "book.closed.fill"
        case .ms2: return "books.vertical.fill"
        case .ms3: return "stethoscope"
        case .ms4: return "graduationcap.fill"
        case .resident: return "cross.case.fill"
        case .other: return "person.fill"
        }
    }
}

// MARK: - Rows

/// One row of `web_leaderboard`.
nonisolated struct BoardRow: Decodable, Identifiable, Equatable, Sendable {
    let rank: Int
    let displayName: String
    let schoolName: String
    let score: Int
    let isMe: Bool

    /// Names are unique on the server (case-insensitively), so this is stable.
    var id: String { "\(rank)-\(displayName)" }

    enum CodingKeys: String, CodingKey {
        case rank, score
        case displayName = "display_name"
        case schoolName = "school_name"
        case isMe = "is_me"
    }
}

/// The caller's own `leaderboard_entries` row, as far as the board cares.
nonisolated struct MyLeaderboardEntry: Decodable, Equatable, Sendable {
    let displayName: String
    let schoolID: String
    let schoolName: String
    let visibility: String

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
        case schoolID = "school_id"
        case schoolName = "school_name"
        case visibility
    }

    /// The board only lists rows with a name.
    var isListed: Bool { !displayName.isEmpty }
}

// MARK: - Errors

/// Why the server refused a write, in words a student can act on. The cases
/// and copy match the web's NAME_ERRORS so both apps say the same thing.
enum LeaderboardWriteError: LocalizedError, Equatable {
    case notSignedIn
    case nameLength
    case nameCharacters
    case nameNotAllowed
    case nameTaken
    case badSchool
    case network(String)

    init(serverCode: String?) {
        switch serverCode {
        case "not_signed_in": self = .notSignedIn
        case "length": self = .nameLength
        case "characters": self = .nameCharacters
        case "not_allowed": self = .nameNotAllowed
        case "taken": self = .nameTaken
        case "bad_school", "bad_name", "bad_country": self = .badSchool
        default: self = .network(serverCode ?? "unknown")
        }
    }

    var isNameProblem: Bool {
        switch self {
        case .nameLength, .nameCharacters, .nameNotAllowed, .nameTaken: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Couldn't reach your account. Check your connection and try again."
        case .nameLength: return "Use 2 to 20 characters."
        case .nameCharacters: return "Use letters, numbers, spaces, dots, dashes or apostrophes."
        case .nameNotAllowed: return "Pick a different name."
        case .nameTaken: return "That name is taken. Try another."
        case .badSchool: return "That school didn't save. Pick it again."
        case .network: return "Couldn't reach the leaderboard. Check your connection and try again."
        }
    }
}

// MARK: - Service

@MainActor
enum LeaderboardService {

    private static var client: SupabaseClient { AccountManager.shared.supabase }

    /// The account id, creating the anonymous account first if launch hasn't
    /// finished doing so. Every call here needs one: `web_leaderboard` is
    /// granted to `authenticated` only, and anonymous sign-ins count.
    private static func userID() async -> UUID? {
        if let id = AccountManager.shared.authUserID { return id }
        await AccountManager.shared.bootstrap()
        return AccountManager.shared.authUserID
    }

    // MARK: Reads

    static func board(_ board: LeaderboardBoard, group: LeaderboardGroup, limit: Int = 50) async throws -> [BoardRow] {
        guard await userID() != nil else { throw LeaderboardWriteError.notSignedIn }

        var params: [String: AnyJSON] = [
            "p_board": .string(board.rpcBoard),
            "p_scope": .string(group.rawValue),
            "p_limit": .integer(limit),
        ]
        params["p_since"] = board.since().map { .string(SyncTime.string(from: $0)) } ?? .null

        return try await client
            .rpc("web_leaderboard", params: params)
            .execute()
            .value
    }

    /// The caller's own row, or nil when they have never joined anywhere.
    static func myEntry() async throws -> MyLeaderboardEntry? {
        guard let uid = await userID() else { return nil }
        let rows: [MyLeaderboardEntry] = try await client
            .from("leaderboard_entries")
            .select("display_name, school_id, school_name, visibility")
            .eq("user_id", value: uid.uuidString)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    /// `profiles.school_year`, which decides the "year" group. The web keeps
    /// it there, so iOS reads and writes the same column.
    static func schoolYear() async throws -> SchoolYear? {
        guard let uid = await userID() else { return nil }
        struct Row: Decodable { let school_year: String? }
        let rows: [Row] = try await client
            .from("profiles")
            .select("school_year")
            .eq("id", value: uid.uuidString)
            .limit(1)
            .execute()
            .value
        return rows.first?.school_year.flatMap(SchoolYear.init(rawValue:))
    }

    // MARK: Writes

    /// The server validates the name; a refusal comes back as a typed error.
    @discardableResult
    static func setDisplayName(_ name: String) async throws -> String {
        guard await userID() != nil else { throw LeaderboardWriteError.notSignedIn }
        struct Result: Decodable { let ok: Bool; let error: String?; let display_name: String? }
        let rows: [Result]
        do {
            rows = try await client
                .rpc("set_web_display_name", params: ["p_name": AnyJSON.string(name)])
                .execute()
                .value
        } catch {
            throw LeaderboardWriteError.network(error.localizedDescription)
        }
        guard let row = rows.first else { throw LeaderboardWriteError.network("empty") }
        guard row.ok else { throw LeaderboardWriteError(serverCode: row.error) }
        return row.display_name ?? name
    }

    static func setSchool(id: String, name: String, state: String, country: String) async throws {
        guard await userID() != nil else { throw LeaderboardWriteError.notSignedIn }
        struct Result: Decodable { let ok: Bool; let error: String? }
        let rows: [Result]
        do {
            rows = try await client
                .rpc("set_web_school", params: [
                    "p_school_id": AnyJSON.string(id),
                    "p_school_name": AnyJSON.string(name),
                    "p_state": AnyJSON.string(state),
                    "p_country": AnyJSON.string(country),
                ])
                .execute()
                .value
        } catch {
            throw LeaderboardWriteError.network(error.localizedDescription)
        }
        guard let row = rows.first else { throw LeaderboardWriteError.network("empty") }
        guard row.ok else { throw LeaderboardWriteError(serverCode: row.error) }
    }

    /// No RPC takes visibility yet, so this is a direct update of one column
    /// on the caller's own row (RLS: "leaderboard own update").
    static func setVisibility(_ visibility: LeaderboardVisibility) async throws {
        guard let uid = await userID() else { throw LeaderboardWriteError.notSignedIn }
        try await client
            .from("leaderboard_entries")
            .update(["visibility": AnyJSON.string(visibility.rawValue)])
            .eq("user_id", value: uid.uuidString)
            .execute()
    }

    /// Same column and same write the web's profile page makes.
    static func setSchoolYear(_ year: SchoolYear?) async throws {
        guard let uid = await userID() else { throw LeaderboardWriteError.notSignedIn }
        try await client
            .from("profiles")
            .update(["school_year": year.map { AnyJSON.string($0.rawValue) } ?? .null])
            .eq("id", value: uid.uuidString)
            .execute()
    }

    /// Takes the player off every board.
    ///
    /// `leaderboard_entries` has no DELETE policy, so the old
    /// `.delete()` here matched nothing and returned success: "Leave
    /// Leaderboard" left people listed. Clearing the name is what actually
    /// removes a row from `web_leaderboard` (it skips unnamed rows in every
    /// scope), and "private" keeps it out of the table's public read policy.
    /// The school stays, so rejoining doesn't ask for it again.
    static func leave() async throws {
        guard let uid = await userID() else { throw LeaderboardWriteError.notSignedIn }
        try await client
            .from("leaderboard_entries")
            .update([
                "display_name": AnyJSON.string(""),
                "visibility": AnyJSON.string("private"),
            ])
            .eq("user_id", value: uid.uuidString)
            .execute()
    }

    // MARK: Profile sync

    /// Brings the server row in line with the local profile, writing only what
    /// differs. Called from ProgressSyncManager in place of the old upsert.
    ///
    /// A name the server refuses is left as it is on the server and reported
    /// back, so the board can ask the player to pick another instead of
    /// silently never listing them.
    ///
    /// Two-way since the web can edit name and school too (app/app/profile).
    /// The phone remembers the values it last agreed with the server. If the
    /// server moved and the phone didn't, the web's edit is taken; only edits
    /// made on the phone are pushed. Before this, the phone's copy always won
    /// and quietly undid a rename or school change made on the web.
    @discardableResult
    static func reconcile(profile: LeaderboardProfile) async -> LeaderboardWriteError? {
        do {
            let remote = try await myEntry()

            if let remote, remote.isListed {
                let agreed = agreedSignature()
                let local = signature(profile.displayName, profile.schoolID, profile.schoolName)
                let server = signature(remote.displayName, remote.schoolID, remote.schoolName)
                // Phone unchanged since the last agreement (or no record of
                // one, i.e. first run of this version): the server is newer.
                if local != server && (agreed == nil || agreed == local) {
                    profile.displayName = remote.displayName
                    profile.schoolID = remote.schoolID
                    profile.schoolName = remote.schoolName
                    profile.isInternational = remote.schoolID.hasPrefix("intl_")
                    try? profile.modelContext?.save()
                    saveAgreed(server)
                    return nil
                }
            }

            if remote?.schoolID != profile.schoolID || remote?.schoolName != profile.schoolName {
                try await setSchool(id: profile.schoolID, name: profile.schoolName,
                                    state: profile.state, country: profile.country)
            }

            if remote?.displayName != profile.displayName {
                do {
                    try await setDisplayName(profile.displayName)
                } catch let error as LeaderboardWriteError where error.isNameProblem {
                    return error
                }
            }

            // set_web_display_name makes a new row global; respect a
            // school-only choice made in the app.
            let current = try await myEntry()
            if let current, current.visibility != profile.visibilityLevel.rawValue {
                try await setVisibility(profile.visibilityLevel)
            }
            saveAgreed(signature(profile.displayName, profile.schoolID, profile.schoolName))
            return nil
        } catch let error as LeaderboardWriteError {
            return error
        } catch {
            return .network(error.localizedDescription)
        }
    }

    // MARK: Last agreed values (per account)

    private static func agreedKey() -> String {
        "leaderboard.agreed.\(AccountManager.shared.authUserID?.uuidString.lowercased() ?? "none")"
    }
    private static func signature(_ name: String, _ schoolID: String, _ schoolName: String) -> String {
        [name, schoolID, schoolName].joined(separator: "\u{1F}")
    }
    private static func agreedSignature() -> String? {
        UserDefaults.standard.string(forKey: agreedKey())
    }
    private static func saveAgreed(_ sig: String) {
        UserDefaults.standard.set(sig, forKey: agreedKey())
    }

    /// Ids for schools typed in by hand. Same pattern as the web's setSchool
    /// (`intl_` or `custom_` plus eight lowercase hex), which set_web_school's
    /// `^[a-z0-9_-]{2,64}$` check requires. iOS used uppercase hex, which that
    /// check rejects.
    static func customSchoolID(international: Bool) -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8)
        return "\(international ? "intl" : "custom")_\(hex)"
    }
}
