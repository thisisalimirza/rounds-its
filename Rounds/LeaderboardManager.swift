//
//  LeaderboardManager.swift
//  Rounds
//
//  Leaderboard state for the UI: the boards that have been loaded, the
//  player's own row, and joining, renaming and leaving.
//
//  Everything goes through LeaderboardService, which talks to the same
//  Supabase functions as the web. CloudKit is no longer read: every player
//  with a CloudKit leaderboard record already had a Supabase row (all of them
//  carry `legacy_player_id`), so the CloudKit half added only stale duplicates.
//  The one CloudKit call left removes a player's old record when they leave,
//  so older app versions, which still read CloudKit, stop listing them too.
//

import Foundation
import CloudKit
import SwiftData

@Observable
@MainActor
final class LeaderboardManager {

    static let shared = LeaderboardManager()
    private init() {}

    // MARK: - State

    struct BoardKey: Hashable {
        let board: LeaderboardBoard
        let group: LeaderboardGroup
    }

    private(set) var boards: [BoardKey: [BoardRow]] = [:]
    private(set) var loading: Set<BoardKey> = []
    private(set) var failed: Set<BoardKey> = []

    /// The player's own server row. nil until loaded, or when they have none.
    private(set) var myEntry: MyLeaderboardEntry?
    private(set) var schoolYear: SchoolYear?
    private(set) var hasLoadedMe = false

    /// Set when the server refused the name the local profile holds, so the
    /// board can ask for a new one instead of quietly never listing them.
    private(set) var nameProblem: LeaderboardWriteError?

    /// The player's rank this week among everyone, for the home screen card.
    var homeRank: Int? {
        boards[BoardKey(board: .week, group: .everyone)]?.first(where: \.isMe)?.rank
    }

    func rows(_ board: LeaderboardBoard, _ group: LeaderboardGroup) -> [BoardRow]? {
        boards[BoardKey(board: board, group: group)]
    }

    func isLoading(_ board: LeaderboardBoard, _ group: LeaderboardGroup) -> Bool {
        loading.contains(BoardKey(board: board, group: group))
    }

    func didFail(_ board: LeaderboardBoard, _ group: LeaderboardGroup) -> Bool {
        failed.contains(BoardKey(board: board, group: group))
    }

    /// The groups this player can see. Matches the web: "year" only once a
    /// year is set, "school" only once a school is.
    func availableGroups(profile: LeaderboardProfile?) -> [LeaderboardGroup] {
        var groups: [LeaderboardGroup] = [.everyone]
        if schoolYear != nil { groups.append(.year) }
        let hasSchool = !(myEntry?.schoolID ?? profile?.schoolID ?? "").isEmpty
        if hasSchool { groups.append(.school) }
        return groups
    }

    // MARK: - Loading

    func load(_ board: LeaderboardBoard, _ group: LeaderboardGroup) async {
        let key = BoardKey(board: board, group: group)
        loading.insert(key)
        defer { loading.remove(key) }

        do {
            let rows = try await LeaderboardService.board(board, group: group)
            boards[key] = rows
            failed.remove(key)
            noteRank(rows: rows, board: board, group: group)
        } catch {
            if boards[key] == nil { failed.insert(key) }
            print("⚠️ leaderboard load failed: \(error.localizedDescription)")
        }
    }

    /// Reads the player's row and school year, and if this device has no
    /// profile but the account does (joined on the web, or on another phone),
    /// restores it so the board treats them as joined.
    func refreshMe(context: ModelContext) async {
        do {
            async let entry = LeaderboardService.myEntry()
            async let year = LeaderboardService.schoolYear()
            myEntry = try await entry
            schoolYear = try await year
            hasLoadedMe = true
        } catch {
            print("⚠️ leaderboard me failed: \(error.localizedDescription)")
            return
        }

        let local = try? context.fetch(FetchDescriptor<LeaderboardProfile>()).first
        if local == nil, let entry = myEntry, entry.isListed {
            context.insert(LeaderboardProfile(
                displayName: entry.displayName,
                schoolID: entry.schoolID,
                schoolName: entry.schoolName,
                state: "",
                country: "US",
                isInternational: entry.schoolID.hasPrefix("intl_"),
                visibilityLevel: LeaderboardVisibility(rawValue: entry.visibility) ?? .global
            ))
            try? context.save()
        }

        // A local profile with no listed row means the server refused or never
        // got the name. Try once more; if it refuses, say why.
        if let profile = local, myEntry?.isListed != true {
            nameProblem = await LeaderboardService.reconcile(profile: profile)
            if nameProblem == nil { myEntry = try? await LeaderboardService.myEntry() }
        } else {
            nameProblem = nil
        }
    }

    /// Called by ProgressSyncManager after each push.
    func reconcile(profile: LeaderboardProfile) async {
        let problem = await LeaderboardService.reconcile(profile: profile)
        if let problem, problem.isNameProblem { nameProblem = problem }
    }

    // MARK: - Joining and editing

    struct JoinRequest {
        let displayName: String
        let schoolID: String
        let schoolName: String
        let state: String
        let country: String
        let isInternational: Bool
        let visibility: LeaderboardVisibility
        let schoolYear: SchoolYear?
    }

    /// Writes everything to the server first and only then saves the profile
    /// on the device, so a refused name can't leave a player who thinks they
    /// joined but appears nowhere — the old flow saved locally, closed the
    /// sheet, and wrote (unchecked) up to a minute later.
    func join(_ request: JoinRequest, context: ModelContext) async throws -> LeaderboardProfile {
        // Name first: it's the step most likely to be refused, and a refusal
        // there should leave nothing half-written.
        try await LeaderboardService.setDisplayName(request.displayName)
        try await LeaderboardService.setSchool(id: request.schoolID, name: request.schoolName,
                                               state: request.state, country: request.country)
        if request.visibility != .global {
            try await LeaderboardService.setVisibility(request.visibility)
        }
        if let year = request.schoolYear {
            try? await LeaderboardService.setSchoolYear(year)
            schoolYear = year
        }

        // A profile left over from before (left and rejoining) is replaced.
        for old in (try? context.fetch(FetchDescriptor<LeaderboardProfile>())) ?? [] {
            context.delete(old)
        }
        let profile = LeaderboardProfile(
            displayName: request.displayName,
            schoolID: request.schoolID,
            schoolName: request.schoolName,
            state: request.state,
            country: request.country,
            isInternational: request.isInternational,
            visibilityLevel: request.visibility
        )
        context.insert(profile)
        try context.save()

        nameProblem = nil
        myEntry = try? await LeaderboardService.myEntry()
        AnalyticsManager.shared.track("leaderboard_joined", properties: [
            "visibility": request.visibility.rawValue,
            "international": request.isInternational,
            "school_year": request.schoolYear?.rawValue ?? "none",
        ])
        boards.removeAll()
        return profile
    }

    func rename(_ profile: LeaderboardProfile, to name: String, context: ModelContext) async throws {
        let saved = try await LeaderboardService.setDisplayName(name)
        profile.displayName = saved
        try? context.save()
        nameProblem = nil
        myEntry = try? await LeaderboardService.myEntry()
        boards.removeAll()
    }

    func setVisibility(_ visibility: LeaderboardVisibility, profile: LeaderboardProfile, context: ModelContext) async throws {
        try await LeaderboardService.setVisibility(visibility)
        profile.visibilityLevel = visibility
        try? context.save()
        boards.removeAll()
    }

    func setSchoolYear(_ year: SchoolYear?) async throws {
        try await LeaderboardService.setSchoolYear(year)
        schoolYear = year
        boards.removeAll()
    }

    /// Leaves every board. The server write goes first: if it fails the
    /// player is still listed, so the local profile must stay to say so.
    func leave(_ profile: LeaderboardProfile, context: ModelContext) async throws {
        try await LeaderboardService.leave()
        if let record = profile.cloudKitRecordID {
            await Self.deleteLegacyCloudKitRecord(named: record)
        }
        context.delete(profile)
        try? context.save()
        myEntry = try? await LeaderboardService.myEntry()
        nameProblem = nil
        boards.removeAll()
        AnalyticsManager.shared.track("leaderboard_left")
    }

    // MARK: - Helpers

    /// Older app versions still read the CloudKit board; remove the player
    /// there too. Best effort — Supabase is what this version shows.
    private static func deleteLegacyCloudKitRecord(named name: String) async {
        let database = CKContainer(identifier: "iCloud.com.braskgroup.Rounds").publicCloudDatabase
        _ = try? await database.deleteRecord(withID: CKRecord.ID(recordName: name))
    }

    /// Keeps the "you moved up/down at your school" notifications working,
    /// now fed by the all-time school board.
    private func noteRank(rows: [BoardRow], board: LeaderboardBoard, group: LeaderboardGroup) {
        guard board == .allTime, group == .school,
              let me = rows.first(where: \.isMe),
              let school = myEntry?.schoolName ?? rows.first?.schoolName else { return }

        SmartNotificationManager.shared.checkForRankChange(newRank: me.rank, schoolName: school)
        if me.rank > 1, let ahead = rows.last(where: { $0.rank < me.rank }) {
            SmartNotificationManager.shared.scheduleCloseCompetitionNotification(
                currentRank: me.rank,
                pointsBehind: ahead.score - me.score,
                schoolName: school
            )
        }
    }
}
