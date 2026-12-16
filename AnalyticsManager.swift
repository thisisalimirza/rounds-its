//
//  AnalyticsManager.swift
//  Rounds
//
//  Created for launch tracking
//  Integrated with PostHog Analytics
//

import Foundation
import StoreKit
import UIKit
import PostHog

/// Analytics manager with PostHog integration
class AnalyticsManager {
    static let shared = AnalyticsManager()
    
    private init() {
        configurePostHog()
    }
    
    // MARK: - PostHog Configuration
    
    private func configurePostHog() {
        let POSTHOG_API_KEY = "phc_NVtFkrQ9hDhm7Th69dTXo8HiTOLtxPrlwPf0biV4Mql"
        let POSTHOG_HOST = "https://us.i.posthog.com"
        
        let config = PostHogConfig(apiKey: POSTHOG_API_KEY, host: POSTHOG_HOST)
        
        #if DEBUG
        config.debug = true
        print("📊 PostHog configured in DEBUG mode")
        #else
        config.debug = false
        #endif
        
        PostHogSDK.shared.setup(config)
    }
    
    // MARK: - Event Tracking
    
    /// Track a custom event
    /// - Parameters:
    ///   - event: Event name (e.g., "case_completed", "daily_streak_continued")
    ///   - properties: Optional properties dictionary
    func track(_ event: String, properties: [String: Any]? = nil) {
        #if DEBUG
        print("📊 Analytics: \(event)")
        if let properties = properties {
            print("   Properties: \(properties)")
        }
        #endif
        
        // Send to PostHog
        PostHogSDK.shared.capture(event, properties: properties)
    }
    
    // MARK: - User Identification
    
    /// Identify user with custom properties
    func identifyUser(userId: String, properties: [String: Any]? = nil) {
        PostHogSDK.shared.identify(userId, userProperties: properties)
    }
    
    /// Identify the current PostHog person as this Supabase user ID (the same
    /// ID passed to `Purchases.logIn`). Anonymous Supabase users are
    /// identified too. Safe to call repeatedly: a no-op when PostHog already
    /// has this ID. Switching to a different user resets PostHog first so the
    /// two people are never merged.
    func identify(userID: String) {
        guard !userID.isEmpty else { return }
        if PostHogSDK.shared.getDistinctId() == userID {
            lastIdentifiedUserID = userID
            return
        }
        if let previous = lastIdentifiedUserID, previous != userID {
            reset()
        }
        PostHogSDK.shared.identify(userID)
        lastIdentifiedUserID = userID
    }

    /// Start a new anonymous PostHog person (sign-out / account deletion) and
    /// forget cached identity and person properties so they are re-sent.
    func reset() {
        PostHogSDK.shared.reset()
        lastIdentifiedUserID = nil
        sentPersonProperties = [:]
        sentPersonPropertiesOwner = nil
        UserDefaults.standard.removeObject(forKey: Self.sentPersonPropertiesKey)
        UserDefaults.standard.removeObject(forKey: Self.sentPersonPropertiesOwnerKey)
    }

    /// Update user properties without changing user ID. Only keys whose value
    /// differs from the last value sent for the current person are sent, so
    /// calling this repeatedly with unchanged values sends nothing.
    func setUserProperties(_ properties: [String: Any]) {
        let distinctId = PostHogSDK.shared.getDistinctId()
        if sentPersonPropertiesOwner != distinctId {
            // Different person than the cache was built for: start over.
            sentPersonProperties = [:]
            sentPersonPropertiesOwner = distinctId
        }

        var changed: [String: Any] = [:]
        for (key, value) in properties {
            let fingerprint = "\(type(of: value)):\(value)"
            if sentPersonProperties[key] != fingerprint {
                changed[key] = value
                sentPersonProperties[key] = fingerprint
            }
        }
        guard !changed.isEmpty else { return }

        PostHogSDK.shared.identify(distinctId, userProperties: changed)
        UserDefaults.standard.set(sentPersonProperties, forKey: Self.sentPersonPropertiesKey)
        UserDefaults.standard.set(distinctId, forKey: Self.sentPersonPropertiesOwnerKey)
    }

    /// Set a single user property (only sent when the value changed)
    func setUserProperty(key: String, value: Any) {
        setUserProperties([key: value])
    }

    // MARK: - Identity / person-property cache

    private static let lastIdentifiedUserIDKey = "analytics_last_identified_user_id"
    private static let sentPersonPropertiesKey = "analytics_sent_person_properties"
    private static let sentPersonPropertiesOwnerKey = "analytics_sent_person_properties_owner"

    private var lastIdentifiedUserID: String? {
        get { UserDefaults.standard.string(forKey: Self.lastIdentifiedUserIDKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastIdentifiedUserIDKey) }
    }

    /// Last value sent per person-property key, as "Type:value".
    private lazy var sentPersonProperties: [String: String] =
        UserDefaults.standard.dictionary(forKey: Self.sentPersonPropertiesKey) as? [String: String] ?? [:]

    /// PostHog distinct ID the cache above belongs to.
    private lazy var sentPersonPropertiesOwner: String? =
        UserDefaults.standard.string(forKey: Self.sentPersonPropertiesOwnerKey)
    
    // MARK: - Convenience Methods
    
    func trackAppLaunch() {
        track("app_launched")
    }
    
    func trackCaseStarted(caseID: String, isDaily: Bool) {
        track("case_started", properties: [
            "case_id": caseID,
            "is_daily": isDaily
        ])
    }
    
    func trackCaseCompleted(caseID: String, won: Bool, guesses: Int, hints: Int, score: Int, isDaily: Bool) {
        track("case_completed", properties: [
            "case_id": caseID,
            "won": won,
            "guesses": guesses,
            "hints_used": hints,
            "score": score,
            "is_daily": isDaily
        ])
    }
    
    func trackStreakMilestone(streak: Int) {
        track("streak_milestone", properties: [
            "streak_count": streak
        ])
    }
    
    func trackFeatureUsed(_ feature: String) {
        track("feature_used", properties: [
            "feature": feature
        ])
    }
    
    // MARK: - Subscription Tracking
    
    func trackSubscriptionEvent(_ event: String, productId: String? = nil, properties: [String: Any]? = nil) {
        var mergedProperties = properties ?? [:]
        if let productId = productId {
            mergedProperties["product_id"] = productId
        }
        track(event, properties: mergedProperties.isEmpty ? nil : mergedProperties)
    }
    
    func trackPaywallViewed(source: String) {
        track("paywall_viewed", properties: [
            "source": source
        ])
    }
    
    func trackPurchaseStarted(productId: String) {
        trackSubscriptionEvent("subscription_purchase_started", productId: productId)
    }
    
    func trackPurchaseCompleted(productId: String) {
        trackSubscriptionEvent("subscription_purchase_completed", productId: productId)
    }
    
    func trackPurchaseFailed(productId: String, error: String? = nil) {
        var props: [String: Any] = [:]
        if let error = error {
            props["error"] = error
        }
        trackSubscriptionEvent("subscription_purchase_failed", productId: productId, properties: props)
    }
    
    func trackPurchaseRestored() {
        track("subscription_restored")
    }

    /// Purchase completed in a RevenueCatUI paywall. Fires
    /// `subscription_purchase_completed` with product_id, price, currency and
    /// source. Price and currency are looked up from StoreKit via RevenueCat
    /// and omitted if the lookup fails.
    func trackSubscriptionPurchased(productID: String?, source: String) {
        Task {
            var props: [String: Any] = ["source": source]
            if let productID, !productID.isEmpty {
                props["product_id"] = productID
                if let price = await SubscriptionManager.lookupPrice(productID: productID) {
                    props["price"] = price.amount
                    if let currency = price.currency {
                        props["currency"] = currency
                    }
                }
            }
            track("subscription_purchase_completed", properties: props)
        }
    }

    /// Restore completed in a RevenueCatUI paywall. Fires
    /// `subscription_restored` with the active entitlement's product_id.
    func trackSubscriptionRestored(productID: String?, source: String) {
        var props: [String: Any] = ["source": source]
        if let productID, !productID.isEmpty {
            props["product_id"] = productID
        }
        track("subscription_restored", properties: props)
    }
    
    // MARK: - Gameplay Tracking
    
    func trackHintRevealed(hintIndex: Int, caseID: String) {
        track("hint_revealed", properties: [
            "hint_index": hintIndex,
            "case_id": caseID
        ])
    }
    
    func trackDiagnosisSubmitted(guess: String, isCorrect: Bool, guessNumber: Int, hintsRevealed: Int, caseID: String, isDaily: Bool) {
        track("diagnosis_submitted", properties: [
            "case_id": caseID,
            "is_correct": isCorrect,
            "guess_number": guessNumber,
            "hints_revealed": hintsRevealed,
            "is_daily": isDaily
        ])
    }
    
    func trackShareResults(won: Bool, score: Int) {
        track("share_results", properties: [
            "won": won,
            "score": score
        ])
    }
    
    func trackOnboardingCompleted() {
        track("onboarding_completed")
    }

    func trackOnboardingSkipped(step: Int) {
        track("onboarding_skipped", properties: [
            "step": step
        ])
    }

    // MARK: - Leaderboard & Competitive Tracking

    func trackLeaderboardViewed(scope: String, userRank: Int?) {
        track("leaderboard_viewed", properties: [
            "scope": scope,
            "user_rank": userRank ?? -1,
            "has_rank": userRank != nil
        ])
    }

    func trackLeaderboardJoined(schoolName: String, state: String) {
        track("leaderboard_joined", properties: [
            "school_name": schoolName,
            "state": state
        ])
    }

    func trackRankChange(oldRank: Int, newRank: Int, scope: String) {
        let direction = newRank < oldRank ? "up" : "down"
        track("rank_changed", properties: [
            "old_rank": oldRank,
            "new_rank": newRank,
            "direction": direction,
            "change_amount": abs(newRank - oldRank),
            "scope": scope
        ])
    }

    func trackCompetitiveNotificationSent(type: String, rank: Int) {
        track("competitive_notification_sent", properties: [
            "type": type,
            "rank": rank
        ])
    }

    // MARK: - Viral Loop Tracking

    func trackShareInitiated(source: String, won: Bool, score: Int, hasStreak: Bool, hasSchoolRank: Bool) {
        track("share_initiated", properties: [
            "source": source,
            "won": won,
            "score": score,
            "has_streak": hasStreak,
            "has_school_rank": hasSchoolRank
        ])
    }

    func trackShareCompleted(destination: String?) {
        track("share_completed", properties: [
            "destination": destination ?? "unknown"
        ])
    }

    func trackDeepLinkOpened(caseID: String, source: String?) {
        track("deep_link_opened", properties: [
            "case_id": caseID,
            "source": source ?? "unknown"
        ])
    }

    func trackReferralReceived(referrerID: String?) {
        track("referral_received", properties: [
            "has_referrer": referrerID != nil
        ])
    }
}

// MARK: - App Store Review Rules

/// Decision rules for the App Store review prompt. Pure: a clock, stored
/// dates, and counters. No UIKit and no waiting, so tests can call these
/// directly.
enum ReviewPromptRules {
    static let streakMilestones: Set<Int> = [7, 14, 21, 30, 50, 100]
    static let minimumCompletedCases = 5
    static let cooldownDays = 60
    static let windowDays = 365
    static let maxPromptsInWindow = 3
    /// Wait this long after a trigger before the first chance to ask.
    static let initialDelay: TimeInterval = 2
    /// How often to look again while a sheet or the achievement toast is up.
    static let retryInterval: TimeInterval = 1
    /// Extra time, after the initial delay, to wait for that UI to go away.
    static let retryWindow: TimeInterval = 6

    static let resultScreen = "result_screen"
    static let differentialBuilder = "differential_builder"

    static func days(from date: Date, to now: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: date, to: now).day ?? 0
    }

    /// A request counts when it falls on one of the last 365 calendar days,
    /// including a request made 365 days ago. 366 days ago does not count.
    static func isInRollingWindow(_ date: Date, now: Date, calendar: Calendar = .current) -> Bool {
        let age = days(from: date, to: now, calendar: calendar)
        return age >= 0 && age <= windowDays
    }

    static func promptsInLast365Days(_ dates: [Date], now: Date, calendar: Calendar = .current) -> Int {
        dates.reduce(into: 0) { count, date in
            if isInRollingWindow(date, now: now, calendar: calendar) {
                count += 1
            }
        }
    }

    /// Why an ask is blocked, or nil when the limits allow it.
    /// The 365-day cap is checked before the 60-day cooldown, and both before
    /// the completed-case minimum.
    static func blockingSkip(
        gamesCompleted: Int,
        requestDates: [Date],
        now: Date,
        calendar: Calendar = .current
    ) -> String? {
        if promptsInLast365Days(requestDates, now: now, calendar: calendar) >= maxPromptsInWindow {
            return "limit_365_days"
        }
        if let latest = requestDates.max(),
           days(from: latest, to: now, calendar: calendar) < cooldownDays {
            return "cooldown"
        }
        if gamesCompleted < minimumCompletedCases {
            return "too_few_cases"
        }
        return nil
    }

    /// One-time seed for `reviewRequestDates` from the old yearly counter.
    /// Repeating the last request date is deliberate: it never lets someone
    /// be asked more often than the old counter allowed.
    static func migratedRequestDates(
        lastReviewRequestDate: Date?,
        reviewPromptsThisYear: Int,
        lastReviewPromptYear: Int,
        now: Date,
        calendar: Calendar = .current
    ) -> [Date] {
        guard let last = lastReviewRequestDate,
              isInRollingWindow(last, now: now, calendar: calendar) else {
            return []
        }
        let requestYear = calendar.component(.year, from: last)
        if reviewPromptsThisYear > 0 && lastReviewPromptYear == requestYear {
            return Array(repeating: last, count: min(reviewPromptsThisYear, 3))
        }
        // Count is 0, or it belongs to a different year (the January reset
        // already ran). One copy of the last request still counts.
        return [last]
    }
}

protocol ReviewClock: AnyObject {
    var now: Date { get }
}

final class SystemReviewClock: ReviewClock {
    var now: Date { Date() }
}

protocol ReviewPromptScheduling: AnyObject {
    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> UUID
    func cancel(_ id: UUID)
}

/// Production scheduler. A cancelled id never runs its work.
final class MainQueueReviewScheduler: ReviewPromptScheduling {
    private var pending: Set<UUID> = []

    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> UUID {
        let id = UUID()
        pending.insert(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.pending.remove(id) != nil else { return }
            work()
        }
        return id
    }

    func cancel(_ id: UUID) {
        pending.remove(id)
    }
}

// MARK: - App Store Review Manager

/// Asks Apple to show the system review sheet. Nothing here grants a reward.
/// Apple still decides whether the sheet appears.
final class AppStoreReviewManager {
    static let shared = AppStoreReviewManager(
        defaults: .standard,
        clock: SystemReviewClock(),
        scheduler: MainQueueReviewScheduler(),
        isSomethingPresented: { AppStoreReviewManager.foregroundHasPresentedController() },
        performReviewRequest: { AppStoreReviewManager.askApple() },
        track: { event, properties in
            AnalyticsManager.shared.track(event, properties: properties)
        }
    )

    /// GameView sets this from `showingAchievementUnlock`. The achievement
    /// toast is an overlay, so it never shows up as a presented controller.
    var isScreenBusy: () -> Bool = { false }

    private let defaults: UserDefaults
    private let clock: ReviewClock
    private let scheduler: ReviewPromptScheduling
    private let isSomethingPresented: () -> Bool
    private let performReviewRequest: () -> Bool
    private let track: (String, [String: Any]) -> Void
    private var scheduled: [ScheduledAsk] = []

    private struct Trigger {
        var reason: String
        var result: String
        var afterLoss: Bool
        var context: String
        var streak: Int
        /// A streak milestone kept in `pendingStreakReviewMilestone` until the
        /// ask is made, or until a limit that would also block the next try.
        var holdsStreakMilestone: Bool
    }

    private final class ScheduledAsk {
        let id = UUID()
        let trigger: Trigger
        let triggeredAt: Date
        var timerID: UUID?

        init(trigger: Trigger, triggeredAt: Date) {
            self.trigger = trigger
            self.triggeredAt = triggeredAt
        }
    }

    private enum Key {
        static let gamesCompleted = "gamesCompletedCount"
        static let gamesWon = "gamesWonCount"
        static let perfectScores = "perfectScoresCount"
        static let differentialsBuilt = "differentialsBuiltCount"
        static let hasRequestedReview = "hasRequestedReview"
        static let lastReviewRequestDate = "lastReviewRequestDate"
        static let reviewPromptsThisYear = "reviewPromptsThisYear"
        static let lastReviewPromptYear = "lastReviewPromptYear"
        static let reviewRequestDates = "reviewRequestDates"
        static let reviewRequestDatesMigrated = "reviewRequestDatesMigrated"
        static let pendingStreak = "pendingStreakReviewMilestone"
        /// True when the pending milestone was reached on a loss. A sheet or
        /// a left screen keeps this with the milestone so the retry on the
        /// next win still reports `after_loss`.
        static let pendingStreakAfterLoss = "pendingStreakReviewAfterLoss"
    }

    init(
        defaults: UserDefaults,
        clock: ReviewClock,
        scheduler: ReviewPromptScheduling,
        isSomethingPresented: @escaping () -> Bool,
        performReviewRequest: @escaping () -> Bool,
        track: @escaping (String, [String: Any]) -> Void
    ) {
        self.defaults = defaults
        self.clock = clock
        self.scheduler = scheduler
        self.isSomethingPresented = isSomethingPresented
        self.performReviewRequest = performReviewRequest
        self.track = track
        migrateRequestDatesIfNeeded()
    }

    /// Milestone stored on a lost streak day. 0 means none.
    var pendingStreakReviewMilestone: Int {
        defaults.integer(forKey: Key.pendingStreak)
    }

    /// Request dates currently stored, including ones that have aged out of
    /// the rolling window. Tests read this; the limit uses the windowed count.
    var storedReviewRequestDates: [Date] {
        reviewRequestDates
    }

    /// Call this after each recorded case (practice and reviews never call it).
    /// `isFirstWin` is accepted so existing callers still compile. That ask
    /// was removed: it never fired in 90 days of PostHog data.
    func gameCompleted(won: Bool, hintsUsed: Int = 5, isFirstWin: Bool = false, streak: Int = 0) {
        _ = isFirstWin
        gamesCompleted += 1

        guard won else { return }
        gamesWon += 1

        // One higher-priority ask is enough to schedule. A second trigger in
        // the same completion still gets its own timer when this one does not
        // schedule; the fire-time limit check stops both from asking.
        var scheduledHigher = false

        if hintsUsed == 1 {
            perfectScores += 1
            scheduledHigher = consider(Trigger(
                reason: "perfect_score",
                result: "won",
                afterLoss: false,
                context: ReviewPromptRules.resultScreen,
                streak: streak,
                holdsStreakMilestone: false
            ))
        }

        if !scheduledHigher && gamesWon == 5 {
            consider(Trigger(
                reason: "five_wins",
                result: "won",
                afterLoss: false,
                context: ReviewPromptRules.resultScreen,
                streak: streak,
                holdsStreakMilestone: false
            ))
        }

        let milestone = pendingStreakReviewMilestone
        if milestone != 0 && !scheduled.contains(where: { $0.trigger.reason == "streak_\(milestone)" }) {
            consider(Trigger(
                reason: "streak_\(milestone)",
                result: "won",
                afterLoss: pendingStreakWasLoss,
                context: ReviewPromptRules.resultScreen,
                streak: streak,
                holdsStreakMilestone: true
            ))
        }
    }

    /// Call when a finished recorded case lands on a streak milestone.
    /// A loss stores the milestone and asks on the next win instead.
    func streakAchieved(_ streak: Int, won: Bool) {
        guard ReviewPromptRules.streakMilestones.contains(streak) else { return }
        let reason = "streak_\(streak)"

        if !won {
            replacePendingMilestone(with: streak, afterLoss: true)
            trackSkipped(Trigger(
                reason: reason,
                result: "lost",
                afterLoss: false,
                context: ReviewPromptRules.resultScreen,
                streak: streak,
                holdsStreakMilestone: true
            ), skip: "loss")
            return
        }

        replacePendingMilestone(with: streak, afterLoss: false)
        _ = consider(Trigger(
            reason: reason,
            result: "won",
            afterLoss: false,
            context: ReviewPromptRules.resultScreen,
            streak: streak,
            holdsStreakMilestone: true
        ))
    }

    /// Call when the user returns after being away and wins.
    func returningUserWon(daysSinceLastPlay: Int, streak: Int = 0) {
        guard daysSinceLastPlay >= 3 else { return }
        _ = consider(Trigger(
            reason: "returning_user",
            result: "won",
            afterLoss: false,
            context: ReviewPromptRules.resultScreen,
            streak: streak,
            holdsStreakMilestone: false
        ))
    }

    /// Call after a successful Differential Builder generation. The ask starts
    /// on the 2nd build and uses the same delay, presentation check, and
    /// 5-case minimum as a case result.
    func differentialBuilt(streak: Int = 0) {
        differentialsBuilt += 1
        guard differentialsBuilt >= 2 else { return }
        _ = consider(Trigger(
            reason: "differential_built",
            result: "not_applicable",
            afterLoss: false,
            context: ReviewPromptRules.differentialBuilder,
            streak: streak,
            holdsStreakMilestone: false
        ))
    }

    /// The result screen went away, or the next case loaded. A streak
    /// milestone that was waiting stays pending for the next win.
    func playerLeftResultScreen() {
        cancelScheduled(context: ReviewPromptRules.resultScreen, skip: "left_screen")
    }

    /// The Differential Builder went away before its delayed ask fired.
    func playerLeftDifferentialBuilder() {
        cancelScheduled(context: ReviewPromptRules.differentialBuilder, skip: "left_screen")
    }

    /// Unwired on purpose. A settings row that asks for a rating is out of scope.
    func manualReviewRequest() {
        guard askApple() else { return }
        AnalyticsManager.shared.track("review_prompt_manual")
    }

    /// Rolling 365-day cap and the 5-case minimum. The 60-day cooldown is
    /// applied when an ask is actually considered.
    var canPromptForReview: Bool {
        ReviewPromptRules.promptsInLast365Days(reviewRequestDates, now: clock.now) < ReviewPromptRules.maxPromptsInWindow
            && gamesCompleted >= ReviewPromptRules.minimumCompletedCases
    }

    // MARK: Scheduling

    /// Returns true when the trigger was scheduled. A limit skip returns false
    /// so a lower-priority trigger in the same completion can still be considered.
    @discardableResult
    private func consider(_ trigger: Trigger) -> Bool {
        if let skip = ReviewPromptRules.blockingSkip(
            gamesCompleted: gamesCompleted,
            requestDates: reviewRequestDates,
            now: clock.now
        ) {
            if trigger.holdsStreakMilestone {
                clearPendingMilestone()
            }
            trackSkipped(trigger, skip: skip)
            print("📊 Review: Skipping (\(trigger.reason)) - \(skip)")
            return false
        }
        guard !scheduled.contains(where: {
            $0.trigger.reason == trigger.reason && $0.trigger.context == trigger.context
        }) else {
            return true
        }
        let ask = ScheduledAsk(trigger: trigger, triggeredAt: clock.now)
        scheduled.append(ask)
        arm(ask, after: ReviewPromptRules.initialDelay)
        return true
    }

    private func arm(_ ask: ScheduledAsk, after delay: TimeInterval) {
        let id = ask.id
        ask.timerID = scheduler.schedule(after: delay) { [weak self] in
            self?.evaluate(id)
        }
    }

    private func evaluate(_ id: UUID) {
        guard let ask = scheduled.first(where: { $0.id == id }) else { return }

        if let skip = ReviewPromptRules.blockingSkip(
            gamesCompleted: gamesCompleted,
            requestDates: reviewRequestDates,
            now: clock.now
        ) {
            if ask.trigger.holdsStreakMilestone {
                clearPendingMilestone()
            }
            trackSkipped(ask.trigger, skip: skip)
            print("📊 Review: Skipping (\(ask.trigger.reason)) - \(skip)")
            removeAsk(id)
            return
        }

        if screenIsBlocked() {
            let elapsed = clock.now.timeIntervalSince(ask.triggeredAt)
            let deadline = ReviewPromptRules.initialDelay + ReviewPromptRules.retryWindow
            if elapsed + 0.001 >= deadline {
                trackSkipped(ask.trigger, skip: "sheet_showing")
                print("📊 Review: Skipping (\(ask.trigger.reason)) - sheet_showing")
                removeAsk(id)
                return
            }
            arm(ask, after: ReviewPromptRules.retryInterval)
            return
        }

        performRequest(ask)
    }

    private func performRequest(_ ask: ScheduledAsk) {
        // Drop the timer before the system sheet can make the screen disappear,
        // so that disappearance is not reported as the player leaving.
        removeAsk(ask.id)
        guard performReviewRequest() else { return }

        let now = clock.now
        var dates = reviewRequestDates
        dates.append(now)
        reviewRequestDates = dates.filter { ReviewPromptRules.isInRollingWindow($0, now: now) }
        defaults.set(now, forKey: Key.lastReviewRequestDate)
        defaults.set(true, forKey: Key.hasRequestedReview)
        if ask.trigger.holdsStreakMilestone {
            clearPendingMilestone()
        }

        let rolling = ReviewPromptRules.promptsInLast365Days(reviewRequestDates, now: now)
        let delay = Int(now.timeIntervalSince(ask.triggeredAt).rounded())
        var properties: [String: Any] = [
            "reason": ask.trigger.reason,
            "trigger": ask.trigger.reason,
            "result": ask.trigger.result,
            "trigger_context": ask.trigger.context,
            "streak": ask.trigger.streak,
            "prompts_last_365_days": rolling,
            "prompts_this_year": rolling,
            "delay_seconds": delay,
            "games_completed": gamesCompleted,
            "games_won": gamesWon,
            "perfect_scores": perfectScores,
        ]
        if ask.trigger.afterLoss {
            properties["after_loss"] = true
        }
        track("review_prompt_shown", properties)
        print("📊 Review: Requested (reason: \(ask.trigger.reason), prompts in 365 days: \(rolling))")
    }

    private func screenIsBlocked() -> Bool {
        isScreenBusy() || isSomethingPresented()
    }

    private func cancelScheduled(context: String, skip: String) {
        let matches = scheduled.filter { $0.trigger.context == context }
        guard !matches.isEmpty else { return }
        for ask in matches {
            if let timerID = ask.timerID {
                scheduler.cancel(timerID)
            }
            trackSkipped(ask.trigger, skip: skip)
            print("📊 Review: Skipping (\(ask.trigger.reason)) - \(skip)")
        }
        let ids = Set(matches.map(\.id))
        scheduled.removeAll { ids.contains($0.id) }
    }

    private func removeAsk(_ id: UUID) {
        if let ask = scheduled.first(where: { $0.id == id }), let timerID = ask.timerID {
            scheduler.cancel(timerID)
        }
        scheduled.removeAll { $0.id == id }
    }

    private func trackSkipped(_ trigger: Trigger, skip: String) {
        track("review_prompt_skipped", [
            "reason": trigger.reason,
            "trigger": trigger.reason,
            "skip_reason": skip,
            "result": trigger.result,
            "trigger_context": trigger.context,
            "streak": trigger.streak,
        ])
    }

    /// A newer milestone takes the pending slot. An in-flight ask for a
    /// different milestone is dropped here; leaving the screen is a separate
    /// path and is the one that records `left_screen`.
    private var pendingStreakWasLoss: Bool {
        defaults.bool(forKey: Key.pendingStreakAfterLoss)
    }

    private func replacePendingMilestone(with streak: Int, afterLoss: Bool) {
        let reason = "streak_\(streak)"
        let superseded = scheduled.filter {
            $0.trigger.holdsStreakMilestone && $0.trigger.reason != reason
        }
        for ask in superseded {
            if let timerID = ask.timerID {
                scheduler.cancel(timerID)
            }
        }
        let ids = Set(superseded.map(\.id))
        scheduled.removeAll { ids.contains($0.id) }
        defaults.set(streak, forKey: Key.pendingStreak)
        defaults.set(afterLoss, forKey: Key.pendingStreakAfterLoss)
    }

    private func clearPendingMilestone() {
        defaults.set(0, forKey: Key.pendingStreak)
        defaults.set(false, forKey: Key.pendingStreakAfterLoss)
    }

    // MARK: Stored counts

    private var gamesCompleted: Int {
        get { defaults.integer(forKey: Key.gamesCompleted) }
        set { defaults.set(newValue, forKey: Key.gamesCompleted) }
    }

    private var gamesWon: Int {
        get { defaults.integer(forKey: Key.gamesWon) }
        set { defaults.set(newValue, forKey: Key.gamesWon) }
    }

    private var perfectScores: Int {
        get { defaults.integer(forKey: Key.perfectScores) }
        set { defaults.set(newValue, forKey: Key.perfectScores) }
    }

    private var differentialsBuilt: Int {
        get { defaults.integer(forKey: Key.differentialsBuilt) }
        set { defaults.set(newValue, forKey: Key.differentialsBuilt) }
    }

    private var reviewRequestDates: [Date] {
        get {
            (defaults.array(forKey: Key.reviewRequestDates) ?? []).compactMap { $0 as? Date }
        }
        set {
            defaults.set(newValue, forKey: Key.reviewRequestDates)
        }
    }

    private func migrateRequestDatesIfNeeded() {
        guard !defaults.bool(forKey: Key.reviewRequestDatesMigrated) else { return }
        let seeded = ReviewPromptRules.migratedRequestDates(
            lastReviewRequestDate: defaults.object(forKey: Key.lastReviewRequestDate) as? Date,
            reviewPromptsThisYear: defaults.integer(forKey: Key.reviewPromptsThisYear),
            lastReviewPromptYear: defaults.integer(forKey: Key.lastReviewPromptYear),
            now: clock.now
        )
        reviewRequestDates = seeded
        defaults.set(true, forKey: Key.reviewRequestDatesMigrated)
    }

    // MARK: UIKit

    private static func foregroundScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    /// True when the key window's root controller is presenting anything:
    /// level-up, debrief, paywall, alerts, the notification-permission alert.
    static func foregroundHasPresentedController() -> Bool {
        guard let scene = foregroundScene() else { return false }
        let window = scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
        var controller = window?.rootViewController
        var sawPresented = false
        while let presented = controller?.presentedViewController {
            sawPresented = true
            controller = presented
        }
        return sawPresented
    }

    @discardableResult
    private static func askApple() -> Bool {
        guard let scene = foregroundScene() else { return false }
        AppStore.requestReview(in: scene)
        return true
    }
}

// MARK: - UserDefaults Property Wrapper

@propertyWrapper
struct UserDefaultsWrapper<T> {
    let key: String
    let defaultValue: T
    
    var wrappedValue: T {
        get {
            UserDefaults.standard.object(forKey: key) as? T ?? defaultValue
        }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }
}

// MARK: - Session Tracking

@MainActor
class SessionTracker {
    static let shared = SessionTracker()
    
    private var sessionStart: Date?
    
    @UserDefaultsWrapper(key: "totalSessions", defaultValue: 0)
    private var totalSessions: Int
    
    private init() {}
    
    func startSession() {
        sessionStart = Date()
        totalSessions += 1
        
        // Track analytics synchronously since we're already on MainActor
        AnalyticsManager.shared.track("session_started", properties: [
            "session_number": totalSessions
        ])
    }
    
    func endSession() {
        guard let start = sessionStart else { return }
        let duration = Date().timeIntervalSince(start)
        
        // Track analytics synchronously since we're already on MainActor
        AnalyticsManager.shared.track("session_ended", properties: [
            "duration_seconds": Int(duration),
            "session_number": totalSessions
        ])
        
        sessionStart = nil
    }
}

// MARK: - Usage Instructions

/*
 HOW TO USE:
 
 1. In RoundsApp.swift, add to .onAppear:
    AnalyticsManager.shared.trackAppLaunch()
    SessionTracker.shared.startSession()
 
 2. In GameView, when game starts:
    AnalyticsManager.shared.trackCaseStarted(
        caseID: currentCase.id.uuidString,
        isDaily: isDailyCase
    )
 
 3. In GameView, when game completes:
    AnalyticsManager.shared.trackCaseCompleted(
        caseID: currentCase.id.uuidString,
        won: won,
        guesses: gameSession.guesses.count,
        hints: gameSession.hintsRevealed,
        score: gameSession.score,
        isDaily: isDailyCase
    )
    
    AppStoreReviewManager.shared.gameCompleted(won: won, streak: stats.currentStreak)
 
 4. In ContentView, when streak milestones hit:
    if stats.currentStreak % 7 == 0 && stats.currentStreak > 0 {
        AnalyticsManager.shared.trackStreakMilestone(streak: stats.currentStreak)
        AppStoreReviewManager.shared.streakAchieved(stats.currentStreak, won: won)
    }
 
 5. To integrate with a service like TelemetryDeck:
    - Add package dependency in Xcode
    - Import TelemetryDeck in this file
    - Replace track() implementation with TelemetryDeck.signal()
    - Add configuration in StepordleApp with your App ID
 
 RECOMMENDED SERVICES:
 
 • TelemetryDeck (Privacy-focused, GDPR-compliant)
   https://telemetrydeck.com
   - No personal data collection
   - Anonymous user tracking
   - $10/month for 100K signals
   
 • Firebase Analytics (Free, powerful)
   https://firebase.google.com/products/analytics
   - More features but collects more data
   - Requires privacy policy updates
   
 • Mixpanel (Advanced, paid)
   https://mixpanel.com
   - User analytics and funnels
   - Free tier available
 
 TESTFLIGHT PRO ACCESS TRACKING:
 
 • TestFlight users automatically get Pro access (see SubscriptionManager)
 • Analytics tracks this via user properties:
   - "is_testflight": true/false
   - "subscription_status": free/monthly/yearly/lifetime
 
 • Use PostHog to filter analytics by user type:
   - TestFlight beta testers (exclude from revenue)
   - Production subscribers (actual customers)
   - Free users (conversion funnel)
 
 */
