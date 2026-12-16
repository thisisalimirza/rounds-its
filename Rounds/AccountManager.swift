//
//  AccountManager.swift
//  Rounds
//
//  Account identity + referral loop, backed by Supabase and RevenueCat.
//
//  Everyone gets a silent anonymous Supabase account at launch. That account id
//  is used as the RevenueCat App User ID (via Purchases.logIn), so Pro follows
//  the person across devices and the web. Codes are redeemed and referrals are
//  tracked by Supabase edge functions; RevenueCat remains the source of truth
//  for Pro entitlement.
//

import Foundation
import SwiftUI
import Supabase
import RevenueCat
import AuthenticationServices
import CryptoKit

@MainActor
@Observable
final class AccountManager {

    // MARK: - Singleton

    static let shared = AccountManager()

    // MARK: - Supabase client
    //
    // The publishable (anon) key is designed to be shipped in the client; it is
    // NOT a secret. All privileged actions happen server-side in edge functions.

    // Internal (not private) so other backend-facing services — e.g. the
    // feedback / feature-request board — can reuse the same authenticated
    // anonymous session instead of spinning up a second client.
    static let supabaseURL = URL(string: "https://gvbycponexvxsbrlaejw.supabase.co")!
    /// The publishable (public) key; shipped in every client by design.
    static let supabaseKey = "sb_publishable_uzzk3B8lDJfrx51_Ab9iLA_7qjkJZr-"

    let supabase = SupabaseClient(
        supabaseURL: AccountManager.supabaseURL,
        supabaseKey: AccountManager.supabaseKey
    )

    // MARK: - Observable state (for the UI)

    private(set) var userID: String?
    private(set) var referralCode: String?
    private(set) var invitesRemaining: Int?
    private(set) var maxReferrals: Int = 3
    private(set) var proSource: String = "none"
    private(set) var accountEmail: String?
    private(set) var isReady = false

    /// Open-invite state from `my-status`. Nil when the server has not shipped
    /// the field (or the call failed). Nil and `invitesOpenToAll == false`
    /// both keep today's Pro-only invite.
    private(set) var inviteState: InviteState?

    /// `qualify_by` from a referral that was just accepted as pending, used
    /// when the following status refresh has not filled `friend_invite` yet.
    private(set) var acceptedQualifyBy: String?

    /// True when the last `refreshStatus()` failed.
    ///
    /// Without this the UI had no way to tell "still loading" from "gave up":
    /// refreshStatus swallowed its error, `referralCode` stayed nil, and the
    /// invite row span a spinner forever with no retry and no explanation.
    private(set) var statusLoadFailed = false

    /// Whether this account is still anonymous (no email/Apple linked yet).
    var isAnonymousAccount: Bool { accountEmail == nil }

    /// The same answer, read from the session stored on the device, so it is
    /// known the instant the app opens rather than after `bootstrap()`'s
    /// network round trip. The account gate uses it so the home screen is
    /// never briefly playable before the gate appears. No stored session
    /// (first launch) counts as anonymous.
    var storedSessionIsAnonymous: Bool {
        Self.normalizedEmail(supabase.auth.currentSession?.user.email) == nil
    }

    // MARK: - "Secure your account" nudge

    private static let securePromptedKey = "hasPromptedSecureAccount"   // legacy one-shot
    private static let promptCountKey    = "secureAccountPromptCount"
    private static let lastPromptKey     = "secureAccountLastPromptedAt"
    private static let lastReasonKey     = "secureAccountLastReason"

    /// Why we are asking. Carried into the sheet so the copy can name the thing
    /// the user is about to lose, and into analytics so we can see which moment
    /// actually converts rather than guessing.
    enum SecurePromptReason: String {
        case bestStreak      // just set a personal record
        case milestone       // crossed 25 / 50 / 100 cases
        case leaderboard     // appeared on their school's board
        case proUnlocked     // has Pro, which is the most expensive thing to lose
        case generic
    }

    /// At most four asks, never closer than a fortnight apart.
    ///
    /// The old policy was one prompt, ever, spent after the user's first game —
    /// their least invested moment, when the honest answer to "protect your
    /// progress" is "what progress?". Once spent, someone on a forty-day streak
    /// could never be asked again. Meanwhile the home banner said the same
    /// sentence on every launch forever, which is how a banner becomes
    /// furniture.
    ///
    /// Four and fourteen are a judgement, not a finding. They are here to be
    /// moved once `identity_health` says whether any of this works.
    private static let maxPrompts = 4
    private static let cooldown: TimeInterval = 14 * 24 * 60 * 60

    var securePromptCount: Int {
        // Anyone carrying the old one-shot flag has been asked exactly once.
        let stored = UserDefaults.standard.integer(forKey: Self.promptCountKey)
        if stored == 0, UserDefaults.standard.bool(forKey: Self.securePromptedKey) { return 1 }
        return stored
    }

    /// Whether this is a reasonable moment to ask at all.
    ///
    /// Deliberately does not consider *what* is at stake — that is the caller's
    /// job, because only the caller knows a record was just set. This answers
    /// the narrower question of whether asking would be rude.
    var canOfferAccountSecuring: Bool {
        guard isAnonymousAccount else { return false }
        guard securePromptCount < Self.maxPrompts else { return false }

        guard let last = UserDefaults.standard.object(forKey: Self.lastPromptKey) as? Date else {
            return true
        }
        return Date().timeIntervalSince(last) >= Self.cooldown
    }

    /// Records that a nudge was actually seen.
    ///
    /// Called on dismissal rather than on presentation, for the reason the
    /// original code documented: ContentView stacks nineteen sheet modifiers
    /// and only one can be up at a time, so a prompt marked before presenting
    /// can be spent without ever appearing.
    func markAccountSecuringPrompted(reason: SecurePromptReason = .generic) {
        let defaults = UserDefaults.standard
        defaults.set(securePromptCount + 1, forKey: Self.promptCountKey)
        defaults.set(Date(), forKey: Self.lastPromptKey)
        defaults.set(reason.rawValue, forKey: Self.lastReasonKey)
        defaults.set(true, forKey: Self.securePromptedKey)

        AnalyticsManager.shared.track("secure_account_prompt_dismissed", properties: [
            "reason": reason.rawValue,
            "prompt_number": securePromptCount,
        ])
    }

    /// The moment a link actually succeeds, attributed to whatever prompted it.
    /// Without this we can count prompts and count linked accounts but never
    /// join the two, which is the only question worth asking.
    func trackAccountLinked(method: String) {
        AnalyticsManager.shared.track("account_linked", properties: [
            "method": method,
            "prompts_seen": securePromptCount,
            "last_reason": UserDefaults.standard.string(forKey: Self.lastReasonKey) ?? "none",
        ])
    }

    private init() {}

    // MARK: - Bootstrap (call once at app launch)

    /// Ensures the user has a Supabase account (creating an anonymous one if
    /// needed), ties it to RevenueCat, and loads referral status. Safe to call
    /// repeatedly; it reuses an existing session.
    /// Tracks the in-flight bootstrap so concurrent callers await the same work
    /// instead of each starting their own.
    ///
    /// This matters for more than tidiness. Two concurrent calls would both see
    /// `currentSession == nil` and both call `signInAnonymously()`, creating two
    /// anonymous accounts for one person — the second silently orphaning the
    /// first along with its progress and any Pro grant.
    private var bootstrapTask: Task<Void, Never>?

    func bootstrap() async {
        if let inFlight = bootstrapTask {
            await inFlight.value
            return
        }
        let task = Task { await performBootstrap() }
        bootstrapTask = task
        await task.value
    }

    private func performBootstrap() async {
        #if DEBUG
        // Screenshots on a fresh simulator without creating an anonymous
        // account in the production project. Nothing that writes runs while
        // isReady stays false.
        // The demo player implies it: its fake history must never reach an
        // account.
        if ProcessInfo.processInfo.arguments.contains("-skipAccount") || DemoPlayer.requested { return }
        #endif
        do {
            let session: Session
            if let existing = supabase.auth.currentSession {
                session = existing
            } else {
                session = try await supabase.auth.signInAnonymously()
            }
            await handleSignedIn(user: session.user)
        } catch {
            print("⚠️ AccountManager.bootstrap error: \(error.localizedDescription)")
        }
        isReady = true
    }

    /// Normalizes an auth email to nil when it carries no actual address.
    ///
    /// Supabase/GoTrue reports an anonymous user's email as an **empty string**
    /// rather than null. Assigning that straight to `accountEmail` made
    /// `isAnonymousAccount` (which tests `== nil`) return false for every
    /// anonymous user, with two consequences:
    ///
    ///   * Settings → Account showed "Synced & signed in" — with a blank line
    ///     where the address should be — to users who had never signed in.
    ///   * the securing nudge's gate was false for everyone, so it could never
    ///     fire regardless of timing. (That gate is now
    ///     `canOfferAccountSecuring`.)
    ///
    /// Together with the ContentView `.task` race, that is why all 28 production
    /// accounts were anonymous. Fixing the race alone would not have been enough.
    private static func normalizedEmail(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func handleSignedIn(user: User) async {
        let id = user.id.uuidString.lowercased()
        self.userID = id
        self.accountEmail = Self.normalizedEmail(user.email)

        // Tie RevenueCat identity to this account so Pro syncs everywhere.
        do {
            _ = try await Purchases.shared.logIn(id)
        } catch {
            print("⚠️ RevenueCat logIn error: \(error.localizedDescription)")
        }
        // Same ID in PostHog, so analytics joins with RevenueCat and Supabase.
        AnalyticsManager.shared.identify(userID: id)

        // Set the email attribute so this customer is searchable in RevenueCat.
        // Normalized, so anonymous users don't get an empty-string email
        // attribute written against their RevenueCat customer.
        if let email = Self.normalizedEmail(user.email) {
            Purchases.shared.attribution.setEmail(email)
        }

        await SubscriptionManager.shared.refreshCustomerInfo()
        await refreshStatus()

        // Name and school only exist for real accounts. Loaded here so the
        // account gate knows, on launch, whether a signed-in player still owes
        // us the "About you" step.
        if accountEmail != nil {
            await loadProfileDetails()
        } else {
            profileDetails = nil
            profileDetailsLoaded = true
        }
    }

    // MARK: - Referral / Pro status

    /// Refreshes the user's referral code and remaining invites from the backend.
    ///
    /// `my-status` also qualifies and grants an open invite, so this is the
    /// call that turns a finished case into 7 days of Pro.
    func refreshStatus() async {
        do {
            let status: AccountStatusResponse = try await supabase.functions.invoke("my-status")
            self.referralCode = status.referral_code
            self.proSource = status.pro_source
            self.invitesRemaining = status.invites_remaining
            self.maxReferrals = status.max_referrals
            self.inviteState = status.invite
            if status.invite?.friendInvite?.qualifyBy != nil {
                self.acceptedQualifyBy = status.invite?.friendInvite?.qualifyBy
            }
            self.statusLoadFailed = false
            noteInviteRewards(current: status.invite)
        } catch {
            self.statusLoadFailed = true
            print("⚠️ my-status error: \(error.localizedDescription)")
        }
    }

    /// After a case lands on the server, refresh while a friend invite is still
    /// waiting. The server counts the case and grants a reward that is due.
    func refreshInviteProgressAfterCaseIfNeeded() async {
        let status = inviteState?.friendInvite?.status
        guard inviteState?.invitesOpenToAll == true,
              status == "pending" || status == "qualified" else { return }
        await refreshStatus()
    }

    private func noteInviteRewards(current: InviteState?) {
        let id = userID ?? supabase.auth.currentSession?.user.id.uuidString.lowercased()
        guard let id else { return }
        // The stored baseline is what makes a reward that lands between launches
        // count once, on the refresh that first sees it.
        let signals = InviteRewardMemory.note(defaults: .standard, userID: id, invite: current)
        if signals.earnFriend {
            AnalyticsManager.shared.track("invite_reward_earned", properties: ["side": "friend", "days": 7])
        }
        if signals.earnInviter {
            AnalyticsManager.shared.track("invite_reward_earned", properties: ["side": "inviter", "days": 7])
        }
        if signals.expireFriend {
            AnalyticsManager.shared.track("invite_reward_expired", properties: ["side": "friend"])
        }
    }

    // MARK: - Redeem a code

    /// Mirrors the `status` values returned by the `redeem-code` edge function,
    /// which in turn come from `public.claim_code()`. Any status added there
    /// must be added here too — an unmapped status degrades to `.error`, which
    /// tells the user "something went wrong" for what is really an ordinary,
    /// explainable refusal.
    enum RedeemOutcome: String {
        case granted
        case alreadyPro = "already_pro"
        case invalidCode = "invalid_code"
        case ownCode = "own_code"
        case codeExhausted = "code_exhausted"
        case codeInactive = "code_inactive"
        case codeExpired = "code_expired"
        case codeNotStarted = "code_not_started"
        case inviterNotPro = "inviter_not_pro"
        case pending
        case tooOldAccount = "too_old_account"
        case botFiltered = "bot_filtered"
        case missingCode = "missing_code"
        case error

        /// A code the server accepted. `pending` has not granted Pro yet; it
        /// is still not an error.
        var succeeded: Bool { self == .granted || self == .alreadyPro || self == .pending }

        /// PostHog `invite_redeemed` status. An immediate grant is `accepted`.
        var analyticsStatus: String {
            switch self {
            case .granted: return "accepted"
            default: return rawValue
            }
        }

        /// `invitesOpenToAll` only changes `inviter_not_pro`. `qualifyBy` fills
        /// the date in the pending clock sentence.
        func message(invitesOpenToAll: Bool = false, qualifyBy: String? = nil, timeZone: TimeZone = .current) -> String {
            switch self {
            case .granted:        return InviteCopy.immediateGrantMessage
            case .alreadyPro:     return InviteCopy.legacyAlreadyPro
            case .invalidCode:    return InviteCopy.legacyInvalidCode
            case .ownCode:        return InviteCopy.legacyOwnCode
            // Quotas vary per code (an invite allows 3, a campaign code can
            // allow thousands), so this stays deliberately unquantified.
            case .codeExhausted:  return InviteCopy.legacyExhausted
            case .codeInactive:   return "That code is no longer active."
            case .codeExpired:    return "That code has expired."
            case .codeNotStarted: return "That code isn't active yet."
            case .inviterNotPro:  return InviteCopy.inviterNotProMessage(invitesOpenToAll: invitesOpenToAll)
            case .pending:        return InviteCopy.pendingClockMessage(qualifyBy: qualifyBy, timeZone: timeZone)
            case .tooOldAccount:  return InviteCopy.tooOldAccountMessage
            case .botFiltered:    return InviteCopy.inactiveInviteMessage
            case .missingCode:    return "Please enter a code."
            case .error:          return "Something went wrong. Please try again."
            }
        }
    }

    /// Redeems a master or referral code. On success, refreshes Pro state.
    func redeem(code: String) async -> RedeemOutcome {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missingCode }

        AnalyticsManager.shared.track("invite_redeem_attempted")
        do {
            let resp: RedeemCodeResponse = try await supabase.functions.invoke(
                "redeem-code",
                options: .init(body: ["code": trimmed])
            )
            let outcome = RedeemOutcome(rawValue: resp.status ?? "error") ?? .error
            AnalyticsManager.shared.track("invite_redeemed", properties: ["status": outcome.analyticsStatus])
            if outcome == .granted || outcome == .alreadyPro {
                // Record attribution before refreshing, so the campaign is
                // attached to the RevenueCat customer by the time the refreshed
                // CustomerInfo (and any later purchase) is reported.
                if let slug = resp.campaignSlug {
                    applyCampaignAttribution(slug: slug, source: resp.source)
                }
                await SubscriptionManager.shared.refreshCustomerInfo()
                await refreshStatus()
            } else if outcome == .pending {
                // Nothing is granted yet. Status refresh records the deadline
                // and any reward the server can already settle.
                acceptedQualifyBy = resp.qualifyBy
                await refreshStatus()
            }
            return outcome
        } catch {
            print("⚠️ redeem error: \(error.localizedDescription)")
            AnalyticsManager.shared.track("invite_redeemed", properties: ["status": RedeemOutcome.error.analyticsStatus])
            return .error
        }
    }

    // MARK: - Campaign attribution

    /// Mirrors a redeemed campaign into RevenueCat and PostHog.
    ///
    /// The authoritative record is the `redemptions` row written server-side by
    /// `claim_code()`; this exists so the same campaign label shows up in the
    /// two places we actually read numbers from — RevenueCat's revenue reporting
    /// and PostHog's retention cohorts. Without it we can count installs per
    /// creator but never revenue per creator, which is the number that decides
    /// whether a campaign paid for itself.
    ///
    /// `$campaign` / `$mediaSource` / `$creative` are RevenueCat's reserved
    /// attribution attribute names; using the reserved names is what makes them
    /// appear in RevenueCat's own charts rather than as arbitrary custom fields.
    private func applyCampaignAttribution(slug: String, source: String?) {
        Purchases.shared.attribution.setCampaign(slug)
        Purchases.shared.attribution.setMediaSource(source ?? "campaign")

        AnalyticsManager.shared.setUserProperties([
            "campaign": slug,
            "campaign_source": source ?? "campaign",
            "attributed_at": ISO8601DateFormatter().string(from: Date()),
        ])
        AnalyticsManager.shared.track("campaign_attributed", properties: [
            "campaign": slug,
            "source": source ?? "campaign",
        ])
    }

    // MARK: - Differential diagnosis (Claude, via the `ddx` edge function)

    /// Sends free-text clinical findings to the `ddx` edge function, which calls
    /// Claude server-side (the API key lives as a Supabase secret, never in the
    /// app) and returns a structured differential. The authenticated client
    /// attaches the user's JWT automatically, so the function can gate on a
    /// signed-in user.
    func requestDifferential(findings: String, context: String? = nil) async throws -> DifferentialResult {
        let ctx = context?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await supabase.functions.invoke(
            "ddx",
            options: .init(body: DifferentialRequest(
                findings: findings.trimmingCharacters(in: .whitespacesAndNewlines),
                context: (ctx?.isEmpty ?? true) ? nil : ctx
            ))
        )
    }

    // MARK: - Study plan (Claude, via the `study-plan` edge function)

    /// Sends the user's aggregated weak spots to the `study-plan` edge function,
    /// which calls Claude server-side and returns a targeted, teaching-rich plan.
    func requestStudyPlan(weakSpots: [StudyWeakSpot], practiced: [StudyPracticed]) async throws -> StudyPlanResult {
        return try await supabase.functions.invoke(
            "study-plan",
            options: .init(body: StudyPlanRequest(weakSpots: weakSpots, practiced: practiced))
        )
    }

    // MARK: - Illness scripts (globally cached; Claude via `illness-script`)

    /// Fetch (or, on the first global request, generate) the illness script for
    /// a condition. `reason` = "miss" attributes the request to a missed case
    /// (feeds the global difficulty counter). Served from the shared cache when
    /// available, so repeat requests across users cost no API call.
    func illnessScript(condition: String, reason: String = "review") async throws -> IllnessScript {
        return try await supabase.functions.invoke(
            "illness-script",
            options: .init(body: IllnessScriptRequest(condition: condition, reason: reason))
        )
    }

    /// The comprehensive library of already-generated scripts, most-missed first.
    func fetchIllnessLibrary(limit: Int = 300) async throws -> [IllnessScriptSummary] {
        return try await supabase
            .from("illness_scripts")
            .select("condition, condition_key, system, one_liner, miss_count")
            .order("miss_count", ascending: false)
            .limit(limit)
            .execute()
            .value
    }

    /// Bulk-download FULL scripts on the current schema (v2 or newer) updated
    /// after `since`, for incrementally mirroring the global library onto the
    /// device. Older rows are skipped so a regenerated script replaces the
    /// device copy instead of leaving the previous text cached.
    func fetchFullIllnessScripts(since: String?, limit: Int = 200) async throws -> [IllnessScriptFull] {
        let sinceStr = since ?? "1970-01-01T00:00:00Z"
        return try await supabase
            .from("illness_scripts")
            .select("condition_key, condition, system, one_liner, predisposing, pathophysiology, presentation, diagnostics, management, pivots, updated_at")
            .gte("schema_version", value: 2)
            .gt("updated_at", value: sinceStr)
            .order("updated_at", ascending: true)
            .limit(limit)
            .execute()
            .value
    }

    // MARK: - Feedback & feature requests (Supabase)

    private static var appVersionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// Submit private feedback / a bug report. Insert-only; you read these in the
    /// Supabase dashboard.
    func submitFeedback(category: String, message: String) async throws {
        struct Row: Encodable { let category: String; let message: String; let app_version: String }
        try await supabase.from("feedback")
            .insert(Row(category: category,
                        message: message.trimmingCharacters(in: .whitespacesAndNewlines),
                        app_version: Self.appVersionString))
            .execute()
    }

    /// Load the public feature-request board plus this user's own votes.
    func fetchFeatureRequests() async throws -> (requests: [FeatureRequest], myVotes: [String: Int]) {
        let requests: [FeatureRequest] = try await supabase
            .from("feature_requests")
            .select("id,title,detail,status,upvotes,downvotes,score")
            .order("score", ascending: false)
            .order("created_at", ascending: false)
            .execute()
            .value
        let voteRows: [FeatureVoteRow] = try await supabase
            .from("feature_votes")
            .select("request_id,value")
            .execute()
            .value
        var votes: [String: Int] = [:]
        for row in voteRows { votes[row.request_id] = row.value }
        return (requests, votes)
    }

    /// Submit a new idea to the public board.
    func submitFeatureRequest(title: String, detail: String) async throws {
        struct Row: Encodable { let title: String; let detail: String? }
        let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        try await supabase.from("feature_requests")
            .insert(Row(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                        detail: d.isEmpty ? nil : d))
            .execute()
    }

    /// Cast (or toggle off) a vote. Pass the user's current vote for this
    /// request so tapping the same direction again clears it.
    func voteFeatureRequest(id: String, value: Int, current: Int?) async throws {
        if current == value {
            try await supabase.from("feature_votes").delete().eq("request_id", value: id).execute()
        } else {
            guard let uid = userID else { return }
            struct Row: Encodable { let request_id: String; let user_id: String; let value: Int }
            try await supabase.from("feature_votes")
                .upsert(Row(request_id: id, user_id: uid, value: value), onConflict: "request_id,user_id")
                .execute()
        }
    }

    // MARK: - Convert anonymous account -> real account (email magic link)

    /// Attaches an email to the current (possibly anonymous) account. Supabase
    /// sends a confirmation link; the account id is unchanged, so Pro/referrals
    /// carry over. This is the subtle anonymous → permanent conversion.
    /// Sends a one-time code to `email` so the user can claim or create an
    /// account.
    ///
    /// Replaces `auth.update(user:)`, which converted the anonymous user in
    /// place and therefore **failed outright when the address already had an
    /// account** — exactly what happens to anyone who signs up on getrounds.app
    /// before installing the app. They were left permanently unable to link,
    /// with a misleading "check the address" error.
    ///
    /// Code entry also matches the web flow, so the two surfaces behave
    /// identically.
    func sendEmailCode(_ email: String) async throws {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        // Same rule as the web: while sign-ups are paused, existing players can
        // still sign in, but no new account is created. Like the web, an
        // unknown address gets the usual "code sent" screen rather than an
        // error, so the form never reveals which emails have accounts.
        let paused = ServerConfig.shared.signupsPaused
        do {
            try await supabase.auth.signInWithOTP(email: trimmed, shouldCreateUser: !paused)
        } catch where paused && Self.isSignupRefusal(error) {
            AnalyticsManager.shared.track("signup_blocked_paused")
        }
    }

    /// GoTrue's refusal when `shouldCreateUser` is false and the address has
    /// no account ("Signups not allowed for otp", code `otp_disabled`).
    private static func isSignupRefusal(_ error: Error) -> Bool {
        let text = "\(error)".lowercased()
        return text.contains("signups not allowed") || text.contains("otp_disabled")
    }

    enum LinkOutcome {
        /// Signed in and any anonymous progress was carried across.
        case linked(mergedProgress: Bool)
        case invalidCode
        case error(String)

        var message: String {
            switch self {
            case .linked(let merged):
                return merged
                    ? "You're signed in. Your progress has been saved to your account."
                    : "You're signed in. Your progress is now backed up."
            case .invalidCode:
                return "That code is incorrect or has expired. Check the latest email or request a new code."
            case .error(let detail):
                return detail
            }
        }
    }

    /// Verifies the emailed code, then folds the device's anonymous account
    /// into whichever account that email belongs to.
    ///
    /// Order matters throughout:
    ///  1. capture the anonymous id *before* verifying, since verifying
    ///     replaces the session and we would otherwise lose the reference;
    ///  2. push local progress up under the anonymous id, so nothing played
    ///     before signing in is stranded;
    ///  3. verify, which signs us in as the email's account (created if new);
    ///  4. claim the anonymous account server-side, merging progress, any
    ///     redeemed Pro, and campaign attribution;
    ///  5. re-point RevenueCat at the new id so entitlements follow.
    func verifyEmailCode(_ email: String, code: String) async -> LinkOutcome {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)

        let anonymousID = supabase.auth.currentSession?.user.id

        // Step 2: get local progress onto the server while we still are the
        // anonymous user. If this fails we continue anyway — losing the sync is
        // recoverable on the next launch, failing the sign-in is not.
        //
        // Forced past the debounce: this is the one moment where a skipped push
        // is not recoverable on the next launch. Anything still unsent belongs
        // to the anonymous account, and after the claim below that account is
        // sealed — a later push would write to the new id, leaving the
        // anonymous rows behind for good.
        await ProgressSyncManager.shared.pushIfPossible(force: true)

        do {
            // The code must be verified under the same type GoTrue stored it
            // as, which depends on the template that sent it:
            //
            //   existing user -> Magic Link template -> .magiclink
            //   new user      -> Confirm signup      -> .signup
            //
            // `.magiclink` is first because it is the common case and was the
            // one previously missing: trying `.email` then `.signup` produced
            // two 403s about 120ms apart in the Supabase auth logs, and a
            // perfectly correct code was reported as invalid. The same token
            // worked through the emailed link, which carries type=magiclink —
            // that mismatch is what identified the bug.
            var verified = false
            var lastError: Error?

            for type in [EmailOTPType.magiclink, .email, .signup] {
                do {
                    _ = try await supabase.auth.verifyOTP(
                        email: trimmedEmail, token: trimmedCode, type: type
                    )
                    verified = true
                    break
                } catch {
                    lastError = error
                }
            }

            if !verified, let lastError {
                throw lastError
            }
        } catch {
            let text = error.localizedDescription.lowercased()
            if text.contains("expired") || text.contains("invalid") || text.contains("token") {
                return .invalidCode
            }
            print("⚠️ verifyEmailCode error: \(error.localizedDescription)")
            return .error("We couldn't verify that code. Please try again.")
        }

        guard let user = supabase.auth.currentSession?.user else {
            return .error("Signed in, but the session didn't stick. Please reopen the app.")
        }

        var mergedProgress = false

        // Step 4: only meaningful when the account we landed on differs from
        // the anonymous one. If Supabase converted the same user, there's
        // nothing to claim.
        if let anonymousID, anonymousID != user.id {
            do {
                let result: ClaimResult = try await supabase
                    .rpc("claim_anonymous_account", params: ["p_anonymous_id": anonymousID.uuidString])
                    .execute()
                    .value
                mergedProgress = result.status == "claimed"
            } catch {
                // The account is still usable; only the old device's history
                // failed to carry over.
                print("⚠️ claim_anonymous_account failed: \(error.localizedDescription)")
            }
        }

        // Step 5.
        await handleSignedIn(user: user)
        Purchases.shared.attribution.setEmail(trimmedEmail)

        // Pull the merged server state back down so the device reflects the
        // combined history rather than only what it played locally.
        await ProgressSyncManager.shared.pullAndMerge()

        return .linked(mergedProgress: mergedProgress)
    }

    private struct ClaimResult: Decodable {
        let status: String
    }

    // MARK: - Player details (first name, school, school year)
    //
    // First name and school year live on `public.profiles`, the same columns
    // the web's profile form writes.
    //
    // School goes through `set_web_school`, exactly as the web saves it, and is
    // read back from `leaderboard_entries` where the web reads it. Players may
    // not update `profiles.school` / `school_id` / `school_source` any more
    // (migration 20261020250000_web_school_shared revoked it), so the old
    // direct write was refused and a school picked on the phone never reached
    // the web. The RPC can create a leaderboard row with an empty display
    // name; `web_leaderboard` and the phone's restore both skip unnamed rows,
    // and v1.4 reads its board from CloudKit, so nobody shows up as "Unknown".
    // Joining the board (picking a display name) stays its own, explicit choice.

    struct PlayerDetails: Equatable {
        var firstName: String?
        var schoolID: String?
        var schoolName: String?
        var schoolYear: String?

        var isComplete: Bool {
            !(firstName ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                && !(schoolName ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// Mirrors `profiles_school_year_valid` on the server. Keep in step.
    static let schoolYears = ["MS1", "MS2", "MS3", "MS4", "Resident", "Other"]

    private(set) var profileDetails: PlayerDetails?

    /// False until the first load attempt for the current account finishes,
    /// so the gate never asks for details it simply hasn't fetched yet.
    private(set) var profileDetailsLoaded = false

    /// A signed-in player whose profile is missing a name or a school.
    var needsProfileDetails: Bool {
        guard accountEmail != nil, profileDetailsLoaded else { return false }
        return !(profileDetails?.isComplete ?? false)
    }

    private struct ProfileDetailsRow: Codable {
        let first_name: String?
        let school: String?
        let school_id: String?
        let school_year: String?
    }

    func loadProfileDetails() async {
        guard let uid = supabase.auth.currentSession?.user.id else { return }
        struct SchoolRow: Decodable { let school_id: String?; let school_name: String? }
        do {
            let rows: [ProfileDetailsRow] = try await supabase
                .from("profiles")
                .select("first_name, school, school_id, school_year")
                .eq("id", value: uid.uuidString)
                .limit(1)
                .execute()
                .value
            // Where the web reads school (lib/profile-details.ts).
            let entries: [SchoolRow] = (try? await supabase
                .from("leaderboard_entries")
                .select("school_id, school_name")
                .eq("user_id", value: uid.uuidString)
                .limit(1)
                .execute()
                .value) ?? []
            let row = rows.first
            let entry = entries.first.flatMap { ($0.school_id ?? "").isEmpty ? nil : $0 }
            profileDetails = PlayerDetails(
                firstName: row?.first_name,
                // The shared school first; an answer saved before the move
                // to set_web_school still counts rather than being asked again.
                schoolID: entry?.school_id ?? row?.school_id,
                schoolName: entry?.school_name ?? row?.school,
                schoolYear: row?.school_year
            )
            profileDetailsLoaded = true
        } catch {
            // Leave `profileDetailsLoaded` false: on a failed read we can't tell
            // a complete profile from an empty one, and asking someone who
            // already answered is worse than asking a little later.
            print("⚠️ loadProfileDetails error: \(error.localizedDescription)")
        }
    }

    enum SchoolSource: String {
        case picker        // chosen from MedicalSchoolDatabase (ids shared with web)
        case custom        // typed in because it wasn't listed
    }

    /// Saves the "About you" answers to the signed-in player's profile.
    func saveProfileDetails(
        firstName: String,
        schoolID: String,
        schoolName: String,
        source: SchoolSource,
        schoolYear: String?
    ) async throws {
        // Only for real accounts. An anonymous session also has a uid and an
        // updatable profile row, and writing answers there would attach them
        // to an account that may be thrown away at the next claim.
        guard accountEmail != nil, let uid = supabase.auth.currentSession?.user.id else {
            throw NSError(domain: "Rounds", code: 401,
                          userInfo: [NSLocalizedDescriptionKey: "You're not signed in."])
        }

        /// A nil year is left out of the update, so it never erases one set earlier.
        struct Update: Encodable {
            let first_name: String
            let school_year: String?
        }
        struct UpdatedRow: Decodable { let first_name: String? }

        let name = String(firstName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let school = String(schoolName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let year = schoolYear.flatMap { Self.schoolYears.contains($0) ? $0 : nil }

        // `.select()` so an update that matched no row (no profile yet) is
        // reported instead of silently succeeding.
        let updated: [UpdatedRow] = try await supabase
            .from("profiles")
            .update(Update(first_name: name, school_year: year))
            .eq("id", value: uid.uuidString)
            .select("first_name")
            .execute()
            .value

        guard updated.first != nil else {
            throw NSError(domain: "Rounds", code: 404,
                          userInfo: [NSLocalizedDescriptionKey: "We couldn't find your profile. Please try again."])
        }

        // School through the web's own function (listed schools are all US;
        // a typed-in school has no state, as on the web).
        let state = source == .picker ? (MedicalSchoolDatabase.school(withID: schoolID)?.state ?? "") : ""
        try await LeaderboardService.setSchool(id: schoolID, name: school, state: state, country: "US")

        profileDetails = PlayerDetails(firstName: name, schoolID: schoolID,
                                       schoolName: school, schoolYear: year)
        profileDetailsLoaded = true

        // School and year are what segment the player base; the name and
        // email stay in Supabase and are never sent to analytics.
        AnalyticsManager.shared.setUserProperties([
            "school_id": schoolID,
            "school_name": school,
            "school_source": source.rawValue,
            "school_year": year ?? "unknown",
            "has_account": true,
        ])
    }

    // MARK: - Delete account
    //
    // Required by App Store Review Guideline 5.1.1(v) for any app that lets
    // people create an account. Uses the same server function as the web app,
    // then starts this device over with a fresh anonymous session.

    func deleteAccount() async throws {
        _ = try await supabase.rpc("delete_own_account").execute()
        AnalyticsManager.shared.track("account_deleted")
        // Before the new anonymous account exists, so nothing of the deleted
        // player can be uploaded into it.
        ProgressSyncManager.shared.wipeLocalPlayerData()
        try? await supabase.auth.signOut()
        _ = try? await Purchases.shared.logOut()
        AnalyticsManager.shared.reset()
        accountEmail = nil
        profileDetails = nil
        profileDetailsLoaded = false
        bootstrapTask = nil
        await bootstrap()
    }

    // MARK: - Progress mirror

    /// The signed-in account's id, or nil before bootstrap finishes.
    ///
    /// `userID` is the same value as a lowercased string for display; this is
    /// what row-level writes need, since every synced table stores `user_id`
    /// as a uuid and RLS checks it against `auth.uid()`.
    var authUserID: UUID? { supabase.auth.currentSession?.user.id }

    /// Uploads a progress snapshot. The server merges rather than overwrites,
    /// so this is safe to call from any device at any time.
    @discardableResult
    func syncProgress(_ snapshot: ProgressSnapshot) async throws -> RemoteProgress {
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = Calendar(identifier: .gregorian)
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        // The player's own calendar day, the same rule the daily case and the
        // web's record_case_play (p_local_day) use. This was UTC, so a US
        // player finishing a case in the evening was recorded as playing
        // tomorrow, and the web then read their streak as broken.
        dayFormatter.timeZone = .current
        dayFormatter.dateFormat = "yyyy-MM-dd"

        return try await supabase
            .rpc("sync_progress", params: [
                "p_games_played":       AnyJSON.integer(snapshot.gamesPlayed),
                "p_games_won":          AnyJSON.integer(snapshot.gamesWon),
                "p_total_score":        AnyJSON.integer(snapshot.totalScore),
                "p_current_streak":     AnyJSON.integer(snapshot.currentStreak),
                "p_max_streak":         AnyJSON.integer(snapshot.maxStreak),
                "p_guess_distribution": AnyJSON.array(snapshot.guessDistribution.map { AnyJSON.integer($0) }),
                "p_completed_case_ids": AnyJSON.array(snapshot.completedCaseIDs.map { AnyJSON.string($0) }),
                "p_last_played_date":   snapshot.lastPlayedDate.map { AnyJSON.string(dayFormatter.string(from: $0)) } ?? .null,
                "p_last_daily_case":    snapshot.lastDailyCasePlayed.map { AnyJSON.string($0) } ?? .null,
                "p_device_updated_at":  AnyJSON.string(ISO8601DateFormatter().string(from: snapshot.deviceUpdatedAt)),
            ])
            .execute()
            .value
    }

    /// Reads this user's mirrored progress, or nil when they've never synced.
    func fetchProgress() async throws -> RemoteProgress? {
        guard let userID = supabase.auth.currentSession?.user.id else { return nil }
        // Every column, deliberately, rather than a hand-maintained list.
        //
        // The list was the bug. `last_daily_case_played` was added to
        // RemoteProgress, to its CodingKeys, and to the merge in pullAndMerge —
        // and none of it did anything, because the query never asked Postgres
        // for the column. A missing key decodes to nil on an Optional without
        // raising, so the merge simply saw nil and skipped, silently, on every
        // sync. The phone kept offering a daily the account had already played.
        //
        // This is one row. The saving from naming columns is a few dozen bytes;
        // the cost is a failure that is invisible in the type system, at the
        // call site, and at runtime. Not worth it.
        let rows: [RemoteProgress] = try await supabase
            .from("player_progress")
            .select()
            .eq("user_id", value: userID.uuidString)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    // MARK: - Sign in with Apple
    //
    // Signs the user in with Apple via a verified OIDC id token. This gives the
    // account a durable identity (so Pro/progress survive reinstalls and reach
    // the web). Note: if the user redeemed a code while purely anonymous and
    // then signs in to a *different* existing Apple-backed account, that grant
    // stays on the anonymous id — email linking (above) is the id-preserving
    // path. For most users who sign in early this is a non-issue.

    @ObservationIgnored private var appleSignInNonce: String?

    /// Configure the Apple authorization request (attach a hashed nonce + scopes).
    /// Call from `SignInWithAppleButton`'s `onRequest`.
    func configureAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = Self.randomNonceString()
        appleSignInNonce = nonce
        request.requestedScopes = [.fullName, .email]
        request.nonce = Self.sha256(nonce)
    }

    /// Handle the result from `SignInWithAppleButton`'s `onCompletion`.
    func handleAppleSignIn(_ result: Result<ASAuthorization, Error>) async {
        guard case let .success(authorization) = result,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let idToken = String(data: tokenData, encoding: .utf8),
              let nonce = appleSignInNonce
        else {
            print("⚠️ Apple sign-in: missing credential or nonce")
            return
        }

        do {
            try await supabase.auth.signInWithIdToken(
                credentials: .init(provider: .apple, idToken: idToken, nonce: nonce)
            )
            if let session = supabase.auth.currentSession {
                await handleSignedIn(user: session.user)
            }
        } catch {
            print("⚠️ Apple sign-in error: \(error.localizedDescription)")
        }
        appleSignInNonce = nil
    }

    // MARK: - Sharing

    /// Text to share when inviting friends. Same cleared text whether invites
    /// are open or still Pro-only. Leads with the App Store link so a friend
    /// who doesn't have Rounds yet can install it, then redeem the code.
    var inviteShareText: String? {
        guard let code = referralCode else { return nil }
        return InviteCopy.shareText(code: code)
    }

    // MARK: - Nonce helpers (Sign in with Apple)

    nonisolated private static func randomNonceString(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        var remaining = length
        while remaining > 0 {
            var random: UInt8 = 0
            let status = SecRandomCopyBytes(kSecRandomDefault, 1, &random)
            if status == errSecSuccess, random < charset.count {
                result.append(charset[Int(random)])
                remaining -= 1
            }
        }
        return result
    }

    nonisolated private static func sha256(_ input: String) -> String {
        let hashed = SHA256.hash(data: Data(input.utf8))
        return hashed.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Backend response types
//
// File-scope (non-isolated) so their Decodable conformance is usable from the
// SDK's background decoding, per Swift 6 concurrency rules.

nonisolated struct AccountStatusResponse: Decodable {
    let referral_code: String?
    let pro_source: String
    let is_pro: Bool
    let invites_used: Int
    let invites_remaining: Int
    let max_referrals: Int
    /// Nil when this server has not applied the open-invite migration.
    let invite: InviteState?

    enum CodingKeys: String, CodingKey {
        case referral_code, pro_source, is_pro, invites_used, invites_remaining, max_referrals, invite
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        referral_code = try c.decodeIfPresent(String.self, forKey: .referral_code)
        pro_source = try c.decode(String.self, forKey: .pro_source)
        is_pro = try c.decode(Bool.self, forKey: .is_pro)
        invites_used = try c.decode(Int.self, forKey: .invites_used)
        invites_remaining = try c.decode(Int.self, forKey: .invites_remaining)
        max_referrals = try c.decode(Int.self, forKey: .max_referrals)
        // A bad `invite` object must not take the referral code down with it.
        if c.contains(.invite), (try? c.decodeNil(forKey: .invite)) != true {
            invite = try? c.decode(InviteState.self, forKey: .invite)
        } else {
            invite = nil
        }
    }
}

nonisolated private struct RedeemCodeResponse: Decodable {
    let status: String?
    let source: String?
    /// Set when the redeemed code belonged to a marketing campaign. Used to
    /// mirror attribution into RevenueCat and PostHog from the client.
    let campaignId: String?
    let campaignSlug: String?
    let grantDuration: String?
    /// Set on an open-loop referral accepted as pending. Redemption plus 14 days.
    let qualifyBy: String?

    enum CodingKeys: String, CodingKey {
        case status
        case source
        case campaignId = "campaign_id"
        case campaignSlug = "campaign_slug"
        case grantDuration = "grant_duration"
        case qualifyBy = "qualify_by"
    }
}

// MARK: - Differential diagnosis types

nonisolated struct DifferentialRequest: Encodable {
    let findings: String
    let context: String?
}

/// The structured differential returned by the `ddx` edge function. Keys match
/// the JSON Schema the function constrains Claude to (camelCase, no key mapping).
nonisolated struct DifferentialResult: Codable, Sendable {
    let summary: String
    let chiefComplaint: String
    let system: String
    let differential: [DifferentialDx]
    let redFlags: [String]
}

nonisolated struct DifferentialDx: Codable, Sendable, Identifiable {
    var id: String { diagnosis }
    let diagnosis: String
    let likelihood: String            // "high" | "moderate" | "low"
    let cantMiss: Bool
    let supporting: [String]          // findings the student mentioned that support this dx
    let toConfirm: [String]           // next steps to raise suspicion / confirm this dx
    let rationale: String
}

// MARK: - Study plan types

nonisolated struct StudyWeakSpot: Encodable, Sendable {
    let topic: String
    let item: String
    let count: Int
    let sources: [String]
}

nonisolated struct StudyPracticed: Encodable, Sendable {
    let complaint: String
    let system: String
    let count: Int
}

nonisolated struct StudyPlanRequest: Encodable {
    let weakSpots: [StudyWeakSpot]
    let practiced: [StudyPracticed]
}

nonisolated struct StudyPlanResult: Codable, Sendable {
    let headline: String
    let focusAreas: [StudyFocusArea]
}

nonisolated struct StudyFocusArea: Codable, Sendable, Identifiable {
    var id: String { area }
    let area: String
    let priority: String          // high | medium | low
    let summary: String
    let keyFacts: [String]
    let cantMiss: [String]
    let review: [String]
}

// MARK: - Illness script types

nonisolated struct IllnessScriptRequest: Encodable {
    let condition: String
    let reason: String
}

nonisolated struct IllnessScript: Codable, Sendable {
    let condition: String
    let system: String
    let definition: String
    let predisposing: [String]
    let pathophysiology: [String]
    let presentation: [String]
    let diagnostics: [String]
    let management: [String]
    let pivots: [IllnessPivot]
}

nonisolated struct IllnessPivot: Codable, Sendable, Identifiable {
    var id: String { condition }
    let condition: String
    let distinguisher: String
}

/// A full script row from the table (for bulk device sync).
nonisolated struct IllnessScriptFull: Decodable, Sendable {
    let conditionKey: String
    let condition: String
    let system: String?
    let definition: String?
    let predisposing: [String]
    let pathophysiology: [String]
    let presentation: [String]
    let diagnostics: [String]
    let management: [String]
    let pivots: [IllnessPivot]
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case conditionKey = "condition_key"
        case condition, system
        case definition = "one_liner"
        case predisposing, pathophysiology, presentation, diagnostics, management, pivots
        case updatedAt = "updated_at"
    }

    var script: IllnessScript {
        IllnessScript(condition: condition, system: system ?? "", definition: definition ?? "",
                      predisposing: predisposing, pathophysiology: pathophysiology, presentation: presentation,
                      diagnostics: diagnostics, management: management, pivots: pivots)
    }

    var summary: IllnessScriptSummary {
        IllnessScriptSummary(condition: condition, conditionKey: conditionKey, system: system,
                             oneLiner: definition, missCount: 0)
    }
}

nonisolated struct IllnessScriptSummary: Codable, Sendable, Identifiable {
    var id: String { conditionKey }
    let condition: String
    let conditionKey: String
    let system: String?
    let oneLiner: String?
    let missCount: Int

    enum CodingKeys: String, CodingKey {
        case condition
        case conditionKey = "condition_key"
        case system
        case oneLiner = "one_liner"
        case missCount = "miss_count"
    }
}
