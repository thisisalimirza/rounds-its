//
//  InviteState.swift
//  Rounds
//
//  D-032 open invites. The server (`my-status`'s `invite` object) is the source
//  of truth. While that object is missing, or `invites_open_to_all` is false,
//  every screen keeps today's Pro-only invite.
//

import Foundation

/// One optional `invite` object from `my-status`. Every field decodes on its
/// own, so a partial or older payload cannot fail the rest of the response.
nonisolated struct InviteState: Decodable, Equatable, Sendable {
    var invitesOpenToAll: Bool
    var completedCases: Int?
    var canInvite: Bool
    var invitesRemaining: Int?
    var rewardedInvites: Int?
    /// `nil`, `"earned"`, or `"thanks"`. The server decides; the app only displays.
    var inviterEarnedState: String?
    var friendInvite: FriendInvite?

    init(
        invitesOpenToAll: Bool = false,
        completedCases: Int? = nil,
        canInvite: Bool = false,
        invitesRemaining: Int? = nil,
        rewardedInvites: Int? = nil,
        inviterEarnedState: String? = nil,
        friendInvite: FriendInvite? = nil
    ) {
        self.invitesOpenToAll = invitesOpenToAll
        self.completedCases = completedCases
        self.canInvite = canInvite
        self.invitesRemaining = invitesRemaining
        self.rewardedInvites = rewardedInvites
        self.inviterEarnedState = inviterEarnedState
        self.friendInvite = friendInvite
    }

    enum CodingKeys: String, CodingKey {
        case invitesOpenToAll = "invites_open_to_all"
        case completedCases = "completed_cases"
        case canInvite = "can_invite"
        case invitesRemaining = "invites_remaining"
        case rewardedInvites = "rewarded_invites"
        case inviterEarnedState = "inviter_earned_state"
        case friendInvite = "friend_invite"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        invitesOpenToAll = Self.bool(c, .invitesOpenToAll)
        completedCases = Self.int(c, .completedCases)
        canInvite = Self.bool(c, .canInvite)
        invitesRemaining = Self.int(c, .invitesRemaining)
        rewardedInvites = Self.int(c, .rewardedInvites)
        inviterEarnedState = Self.string(c, .inviterEarnedState)
        if c.contains(.friendInvite), (try? c.decodeNil(forKey: .friendInvite)) != true {
            friendInvite = try? c.decode(FriendInvite.self, forKey: .friendInvite)
        } else {
            friendInvite = nil
        }
    }

    private static func bool(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool {
        guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return false }
        return (try? c.decode(Bool.self, forKey: key)) ?? false
    }

    private static func int(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
        if let value = try? c.decode(Int.self, forKey: key) { return value }
        if let value = try? c.decode(Double.self, forKey: key) { return Int(value) }
        return nil
    }

    private static func string(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
        return try? c.decode(String.self, forKey: key)
    }
}

/// The friend's own open-loop invite, when they have redeemed one.
nonisolated struct FriendInvite: Decodable, Equatable, Sendable {
    var status: String?
    var casesDone: Int?
    var daysDone: Int?
    var qualifyBy: String?
    var friendOutcome: String?
    var friendExpiresAt: String?

    init(
        status: String? = nil,
        casesDone: Int? = nil,
        daysDone: Int? = nil,
        qualifyBy: String? = nil,
        friendOutcome: String? = nil,
        friendExpiresAt: String? = nil
    ) {
        self.status = status
        self.casesDone = casesDone
        self.daysDone = daysDone
        self.qualifyBy = qualifyBy
        self.friendOutcome = friendOutcome
        self.friendExpiresAt = friendExpiresAt
    }

    enum CodingKeys: String, CodingKey {
        case status
        case casesDone = "cases_done"
        case daysDone = "days_done"
        case qualifyBy = "qualify_by"
        case friendOutcome = "friend_outcome"
        case friendExpiresAt = "friend_expires_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = Self.string(c, .status)
        casesDone = Self.int(c, .casesDone)
        daysDone = Self.int(c, .daysDone)
        qualifyBy = Self.string(c, .qualifyBy)
        friendOutcome = Self.string(c, .friendOutcome)
        friendExpiresAt = Self.string(c, .friendExpiresAt)
    }

    private static func int(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
        if let value = try? c.decode(Int.self, forKey: key) { return value }
        if let value = try? c.decode(Double.self, forKey: key) { return Int(value) }
        return nil
    }

    private static func string(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
        return try? c.decode(String.self, forKey: key)
    }
}

/// Which invite block Account shows. The view switches on this and nothing else,
/// so a hidden section cannot fall through to the Pro upsell.
nonisolated enum InviteSectionVisibility: Equatable, Sendable {
    /// The code, the remaining count, and Share.
    case code
    /// Today's "Invite friends with Rounds Pro" row. Switch off or unknown only.
    case upsell
    /// Switch on, and this person has not finished a case yet. No upsell.
    case hidden
}

/// Cleared invite copy, and the decision of which of today's strings survive.
nonisolated enum InviteCopy {
    /// Account footer while invites are open. Head of Communications, Dec 16.
    static let openSettingsLine = "Invite up to 3 friends. Once a friend finishes 3 cases in the Rounds app on 2 different days within 14 days of joining, you both get 7 days of Rounds Pro."

    /// Body of the share, and the invite body, while invites are open.
    static let openShareBody = "Send your code to a friend. Once they finish 3 cases in the Rounds app on 2 different days, you each get 7 days of Rounds Pro."

    static let openSectionTitle = "Invite a friend"
    static let legacySectionTitle = "Invite friends"

    static let pendingMessage = "Code accepted. Finish 3 cases on 2 different days to unlock 7 days of Rounds Pro for you and the friend who invited you."

    /// Immediate grant: campaign, master, or a referral while invites are still Pro-only.
    static let immediateGrantMessage = "Code applied. Rounds Pro is on this account."
    static let tooOldAccountMessage = "Invite codes can be redeemed within 3 days of creating an account."
    static let inactiveInviteMessage = "That invite code isn't active right now."
    static let legacyInviterNotProMessage = "That invite code isn't active. The person who shared it needs Rounds Pro for their invites to work."

    static let inviterEarned = "Your friend finished the cases. You both have 7 days of Rounds Pro."
    static let inviterThanks = "Thanks for bringing a friend."
    static let friendRewarded = "You finished the cases. You have 7 days of Rounds Pro."

    static let legacyInvalidCode = "That code isn't valid."
    static let legacyOwnCode = "You can't redeem your own invite code."
    static let legacyAlreadyPro = "You already have Rounds Pro."
    static let legacyExhausted = "That code has been fully claimed."

    static func legacyFooter(maxReferrals: Int) -> String {
        "Share your code with up to \(maxReferrals) friends. Each one unlocks Rounds Pro free."
    }

    static func sectionTitle(invitesOpenToAll: Bool) -> String {
        invitesOpenToAll ? openSectionTitle : legacySectionTitle
    }

    static func sectionFooter(invitesOpenToAll: Bool, maxReferrals: Int) -> String {
        invitesOpenToAll ? openSettingsLine : legacyFooter(maxReferrals: maxReferrals)
    }

    static func inviterNotProMessage(invitesOpenToAll: Bool) -> String {
        invitesOpenToAll ? inactiveInviteMessage : legacyInviterNotProMessage
    }

    /// Nil or the switch off: today's Pro rule. Switch on: `can_invite`, and
    /// never the Pro upsell.
    static func sectionVisibility(invite: InviteState?, hasProAccess: Bool) -> InviteSectionVisibility {
        if invite?.invitesOpenToAll == true {
            return invite?.canInvite == true ? .code : .hidden
        }
        return hasProAccess ? .code : .upsell
    }

    /// The share sheet on both switch states. The em dash and the emoji are retired.
    static func shareText(code: String) -> String {
        """
        Join me on Rounds, the daily medical case game for med students.

        1. Download the app: \(AppLinks.appStoreURL)
        2. Open Rounds, go to Account, then Redeem, and enter my code: \(code)

        \(openShareBody)
        """
    }

    /// Redeem result when the code starts the 3-case clock instead of granting Pro.
    static func pendingClockMessage(qualifyBy: String?, timeZone: TimeZone = .current) -> String {
        let day = monthDay(from: qualifyBy, timeZone: timeZone) ?? ""
        if day.isEmpty {
            return "Code applied. Finish 3 cases in the app on 2 different days, and you and the friend who invited you each get 7 days of Rounds Pro."
        }
        return "Code applied. Finish 3 cases in the app on 2 different days by \(day), and you and the friend who invited you each get 7 days of Rounds Pro."
    }

    struct FriendLine: Equatable, Sendable {
        var text: String
        var isDeadline: Bool
    }

    /// Lines under Redeem for this person's own invite. Empty for expired,
    /// review, and bot-filtered: no copy was cleared for those.
    static func friendLines(
        for friend: FriendInvite?,
        timeZone: TimeZone = .current
    ) -> [FriendLine] {
        switch friend?.status {
        case "pending":
            var lines = [FriendLine(text: pendingMessage, isDeadline: false)]
            if let deadline = finishByLine(qualifyBy: friend?.qualifyBy, timeZone: timeZone) {
                lines.append(FriendLine(text: deadline, isDeadline: true))
            }
            return lines
        case "qualified":
            return [FriendLine(text: pendingMessage, isDeadline: false)]
        case "rewarded":
            if friend?.friendOutcome == "granted" || friend?.friendOutcome == "extended" {
                return [FriendLine(text: friendRewarded, isDeadline: false)]
            }
            return []
        default:
            return []
        }
    }

    /// `You have until January 2 to finish in the app.` Same sentence on the
    /// redeem result and on the pending friend row.
    static func finishByLine(qualifyBy: String?, timeZone: TimeZone = .current) -> String? {
        guard let day = monthDay(from: qualifyBy, timeZone: timeZone) else { return nil }
        return "You have until \(day) to finish in the app."
    }

    static func monthDay(from qualifyBy: String?, timeZone: TimeZone = .current) -> String? {
        guard let qualifyBy, let date = qualifyDate(from: qualifyBy) else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMMM d"
        return formatter.string(from: date)
    }

    static func qualifyDate(from raw: String) -> Date? {
        if let date = SyncTime.date(from: raw) { return date }
        let swapped = raw.replacingOccurrences(of: " ", with: "T")
        guard swapped != raw else { return nil }
        return SyncTime.date(from: swapped)
    }
}

/// Fires invite reward analytics once per transition, on this device.
nonisolated enum InviteRewardMemory {
    struct Signals: Equatable, Sendable {
        var earnFriend = false
        var earnInviter = false
        var expireFriend = false
    }

    static func note(defaults: UserDefaults, userID: String, invite: InviteState?) -> Signals {
        guard let invite, invite.invitesOpenToAll else { return Signals() }

        let friendKey = "rounds.invite.friendStatus.\(userID)"
        let inviterKey = "rounds.invite.inviterEarned.\(userID)"
        let hadFriend = defaults.object(forKey: friendKey) != nil
        let hadInviter = defaults.object(forKey: inviterKey) != nil
        let priorFriend = defaults.string(forKey: friendKey) ?? ""
        let priorInviter = defaults.string(forKey: inviterKey) ?? ""
        let friend = invite.friendInvite?.status ?? ""
        let inviter = invite.inviterEarnedState ?? ""

        let signals = Signals(
            earnFriend: hadFriend && priorFriend != "rewarded" && friend == "rewarded",
            earnInviter: hadInviter && priorInviter != "earned" && inviter == "earned",
            expireFriend: hadFriend && priorFriend != "expired" && friend == "expired"
        )
        defaults.set(friend, forKey: friendKey)
        defaults.set(inviter, forKey: inviterKey)
        return signals
    }
}
