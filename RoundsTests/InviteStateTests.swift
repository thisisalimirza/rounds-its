//
//  InviteStateTests.swift
//  RoundsTests
//
//  Open invites stay behind my-status's `invite` object. Missing, or the
//  switch off, keeps today's Pro-only section. The share sheet is the
//  cleared text on both switch states.
//

import Testing
import Foundation
@testable import Rounds

@MainActor
struct InviteStateTests {

    private let utc = TimeZone(secondsFromGMT: 0)!

    // MARK: - Section

    @Test func missingInviteFollowsProAndUsesTheClearedShareText() {
        #expect(InviteCopy.sectionVisibility(invite: nil, hasProAccess: true) == .code)
        #expect(InviteCopy.sectionVisibility(invite: nil, hasProAccess: false) == .upsell)
        #expect(InviteCopy.shareText(code: "ABCD") == clearedShare("ABCD"))
        #expect(!InviteCopy.shareText(code: "ABCD").contains("🎉"))
        #expect(!InviteCopy.shareText(code: "ABCD").contains("—"))
        #expect(InviteCopy.sectionTitle(invitesOpenToAll: false) == "Invite friends")
        #expect(InviteCopy.sectionFooter(invitesOpenToAll: false, maxReferrals: 3) == "Share your code with up to 3 friends. Each one unlocks Rounds Pro free.")
    }

    @Test func switchOffFollowsProEvenWhenTheServerSendsCanInvite() {
        let invite = InviteState(invitesOpenToAll: false, completedCases: 4, canInvite: true)
        #expect(InviteCopy.sectionVisibility(invite: invite, hasProAccess: true) == .code)
        #expect(InviteCopy.sectionVisibility(invite: invite, hasProAccess: false) == .upsell)
        #expect(InviteCopy.shareText(code: "ABCD") == clearedShare("ABCD"))
    }

    @Test func switchOnShowsTheSectionForAFreePlayerWithOneCase() {
        let invite = InviteState(invitesOpenToAll: true, completedCases: 1, canInvite: true, invitesRemaining: 3)
        #expect(InviteCopy.sectionVisibility(invite: invite, hasProAccess: false) == .code)
        #expect(InviteCopy.sectionTitle(invitesOpenToAll: true) == "Invite a friend")
        #expect(InviteCopy.sectionFooter(invitesOpenToAll: true, maxReferrals: 3) == InviteCopy.openSettingsLine)
    }

    @Test func switchOnWithNoCompletedCaseHidesTheProUpsell() {
        let invite = InviteState(invitesOpenToAll: true, completedCases: 0, canInvite: false)
        #expect(InviteCopy.sectionVisibility(invite: invite, hasProAccess: false) == .hidden)
        #expect(InviteCopy.sectionVisibility(invite: invite, hasProAccess: true) == .hidden)
        let openCopy = InviteCopy.openSettingsLine + InviteCopy.openShareBody
        #expect(!openCopy.contains("Invite friends with Rounds Pro"))
        #expect(!openCopy.contains("lifetime"))
        #expect(!openCopy.localizedCaseInsensitiveContains("free pro"))
    }

    // MARK: - Decode

    @Test func decodesAFullStatusAndAnOldStatusWithoutInvite() throws {
        let full = """
        {
          "referral_code": "ABCD2345",
          "pro_source": "none",
          "is_pro": false,
          "invites_used": 1,
          "invites_remaining": 2,
          "max_referrals": 3,
          "invite": {
            "invites_open_to_all": true,
            "completed_cases": 4,
            "can_invite": true,
            "invites_remaining": 2,
            "rewarded_invites": 1,
            "inviter_earned_state": "earned",
            "friend_invite": {
              "status": "pending",
              "cases_done": 1,
              "days_done": 1,
              "qualify_by": "2026-12-30T17:00:00+00:00",
              "friend_outcome": null,
              "friend_expires_at": null
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode(AccountStatusResponse.self, from: Data(full.utf8))
        #expect(decoded.referral_code == "ABCD2345")
        #expect(decoded.invites_remaining == 2)
        #expect(decoded.invite?.invitesOpenToAll == true)
        #expect(decoded.invite?.completedCases == 4)
        #expect(decoded.invite?.canInvite == true)
        #expect(decoded.invite?.rewardedInvites == 1)
        #expect(decoded.invite?.inviterEarnedState == "earned")
        #expect(decoded.invite?.friendInvite?.status == "pending")
        #expect(decoded.invite?.friendInvite?.casesDone == 1)
        #expect(decoded.invite?.friendInvite?.daysDone == 1)
        #expect(decoded.invite?.friendInvite?.qualifyBy == "2026-12-30T17:00:00+00:00")
        #expect(decoded.invite?.friendInvite?.friendOutcome == nil)

        let old = """
        {"referral_code":"ABCD","pro_source":"none","is_pro":false,"invites_used":0,"invites_remaining":3,"max_referrals":3}
        """
        let legacy = try JSONDecoder().decode(AccountStatusResponse.self, from: Data(old.utf8))
        #expect(legacy.invite == nil)
        #expect(legacy.referral_code == "ABCD")
        #expect(InviteCopy.sectionVisibility(invite: legacy.invite, hasProAccess: false) == .upsell)

        let explicitNull = """
        {"referral_code":"ABCD","pro_source":"referral","is_pro":true,"invites_used":0,"invites_remaining":3,"max_referrals":3,"invite":null}
        """
        let nulled = try JSONDecoder().decode(AccountStatusResponse.self, from: Data(explicitNull.utf8))
        #expect(nulled.invite == nil)

        let brokenInvite = """
        {"referral_code":"KEEP","pro_source":"none","is_pro":false,"invites_used":0,"invites_remaining":3,"max_referrals":3,"invite":"nope"}
        """
        let kept = try JSONDecoder().decode(AccountStatusResponse.self, from: Data(brokenInvite.utf8))
        #expect(kept.referral_code == "KEEP")
        #expect(kept.invite == nil)
    }

    // MARK: - Redeem

    @Test func pendingTooOldAndBotFilteredMapAndPendingIsAccepted() {
        #expect(AccountManager.RedeemOutcome(rawValue: "pending") == .pending)
        #expect(AccountManager.RedeemOutcome(rawValue: "too_old_account") == .tooOldAccount)
        #expect(AccountManager.RedeemOutcome(rawValue: "bot_filtered") == .botFiltered)
        #expect(AccountManager.RedeemOutcome.pending.succeeded)
        #expect(AccountManager.RedeemOutcome.pending.analyticsStatus == "pending")
        #expect(AccountManager.RedeemOutcome.granted.analyticsStatus == "accepted")
        #expect(!AccountManager.RedeemOutcome.tooOldAccount.succeeded)
        #expect(!AccountManager.RedeemOutcome.botFiltered.succeeded)
        #expect(AccountManager.RedeemOutcome.tooOldAccount.analyticsStatus == "too_old_account")
        #expect(AccountManager.RedeemOutcome.botFiltered.analyticsStatus == "bot_filtered")
    }

    @Test func messagesMatchTheClearedStrings() {
        #expect(AccountManager.RedeemOutcome.granted.message() == "Code applied. Rounds Pro is on this account.")
        #expect(!AccountManager.RedeemOutcome.granted.message().contains("🎉"))
        let qualifyBy = "2026-01-02T17:00:00+00:00"
        #expect(AccountManager.RedeemOutcome.pending.message(qualifyBy: qualifyBy, timeZone: utc) == "Code applied. Finish 3 cases in the app on 2 different days by January 2, and you and the friend who invited you each get 7 days of Rounds Pro.")
        #expect(AccountManager.RedeemOutcome.tooOldAccount.message() == "Invite codes can be redeemed within 3 days of creating an account.")
        #expect(AccountManager.RedeemOutcome.botFiltered.message() == "That invite code isn't active right now.")
        #expect(AccountManager.RedeemOutcome.inviterNotPro.message(invitesOpenToAll: false) == "That invite code isn't active. The person who shared it needs Rounds Pro for their invites to work.")
        #expect(AccountManager.RedeemOutcome.inviterNotPro.message(invitesOpenToAll: true) == "That invite code isn't active right now.")
        #expect(AccountManager.RedeemOutcome.invalidCode.message() == "That code isn't valid.")
        #expect(AccountManager.RedeemOutcome.ownCode.message() == "You can't redeem your own invite code.")
        #expect(AccountManager.RedeemOutcome.alreadyPro.message() == "You already have Rounds Pro.")
        #expect(AccountManager.RedeemOutcome.codeExhausted.message() == "That code has been fully claimed.")
    }

    @Test func openShareTextMatchesTheClearedBody() {
        let code = "ABCD2345"
        #expect(InviteCopy.openSettingsLine == "Invite up to 3 friends. Once a friend finishes 3 cases in the Rounds app on 2 different days within 14 days of joining, you both get 7 days of Rounds Pro.")
        #expect(InviteCopy.openShareBody == "Send your code to a friend. Once they finish 3 cases in the Rounds app on 2 different days, you each get 7 days of Rounds Pro.")
        #expect(InviteCopy.shareText(code: code) == clearedShare(code))
        #expect(InviteCopy.shareText(code: code).hasSuffix(InviteCopy.openShareBody))
    }

    // MARK: - Friend

    @Test func friendStatesMapToTheClearedLines() {
        let pending = FriendInvite(status: "pending", qualifyBy: "2026-01-02T17:00:00+00:00")
        #expect(InviteCopy.friendLines(for: pending, timeZone: utc).map(\.text) == [
            "Code accepted. Finish 3 cases on 2 different days to unlock 7 days of Rounds Pro for you and the friend who invited you.",
            "You have until January 2 to finish in the app.",
        ])

        let fractional = FriendInvite(status: "pending", qualifyBy: "2026-01-02T17:00:00.123456+00:00")
        #expect(InviteCopy.finishByLine(qualifyBy: fractional.qualifyBy, timeZone: utc) == "You have until January 2 to finish in the app.")

        let qualified = FriendInvite(status: "qualified", qualifyBy: "2026-01-02T17:00:00+00:00")
        #expect(InviteCopy.friendLines(for: qualified, timeZone: utc).map(\.text) == [
            "Code accepted. Finish 3 cases on 2 different days to unlock 7 days of Rounds Pro for you and the friend who invited you.",
        ])

        #expect(InviteCopy.friendLines(for: FriendInvite(status: "rewarded", friendOutcome: "granted")).map(\.text) == [
            "You finished the cases. You have 7 days of Rounds Pro.",
        ])
        #expect(InviteCopy.friendLines(for: FriendInvite(status: "rewarded", friendOutcome: "extended")).map(\.text) == [
            "You finished the cases. You have 7 days of Rounds Pro.",
        ])
        #expect(InviteCopy.friendLines(for: FriendInvite(status: "rewarded", friendOutcome: "skipped_longer_access")).isEmpty)
        #expect(InviteCopy.friendLines(for: FriendInvite(status: "expired")).isEmpty)
        #expect(InviteCopy.inviterEarned == "Your friend finished the cases. You both have 7 days of Rounds Pro.")
        #expect(InviteCopy.inviterThanks == "Thanks for bringing a friend.")
    }

    @Test func rewardEventsFireOnTheFirstTransitionOnly() {
        let suite = "InviteRewardMemoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let pending = InviteState(
            invitesOpenToAll: true,
            canInvite: true,
            friendInvite: FriendInvite(status: "pending")
        )
        let first = InviteRewardMemory.note(defaults: defaults, userID: "user-1", invite: pending)
        #expect(first == InviteRewardMemory.Signals())

        let rewarded = InviteState(
            invitesOpenToAll: true,
            canInvite: true,
            inviterEarnedState: "earned",
            friendInvite: FriendInvite(status: "rewarded", friendOutcome: "granted")
        )
        let earned = InviteRewardMemory.note(defaults: defaults, userID: "user-1", invite: rewarded)
        #expect(earned.earnFriend)
        #expect(earned.earnInviter)
        #expect(!earned.expireFriend)

        let again = InviteRewardMemory.note(defaults: defaults, userID: "user-1", invite: rewarded)
        #expect(again == InviteRewardMemory.Signals())

        let expired = InviteState(
            invitesOpenToAll: true,
            friendInvite: FriendInvite(status: "expired")
        )
        let other = UserDefaults(suiteName: suite + ".b")!
        other.removePersistentDomain(forName: suite + ".b")
        defer { other.removePersistentDomain(forName: suite + ".b") }
        _ = InviteRewardMemory.note(defaults: other, userID: "user-2", invite: pending)
        let didExpire = InviteRewardMemory.note(defaults: other, userID: "user-2", invite: expired)
        #expect(didExpire.expireFriend)
        #expect(!didExpire.earnFriend)
    }

    private func clearedShare(_ code: String) -> String {
        """
        Join me on Rounds, the daily medical case game for med students.

        1. Download the app: \(AppLinks.appStoreURL)
        2. Open Rounds, go to Account, then Redeem, and enter my code: \(code)

        Send your code to a friend. Once they finish 3 cases in the Rounds app on 2 different days, you each get 7 days of Rounds Pro.
        """
    }
}
