//
//  AppStoreReviewManagerTests.swift
//  RoundsTests
//
//  The review prompt's rules: when it may be asked, when it waits, and what
//  gets stored. A manual clock stands in for the 2-second delay. A private
//  UserDefaults suite stands in for the device.
//

import Foundation
import Testing
@testable import Rounds

@MainActor
struct AppStoreReviewManagerTests {

    @Test func streakMilestoneOnAWinSchedulesAndALossStaysPending() {
        let win = make(gamesCompleted: 5, gamesWon: 2)
        defer { win.cleanup() }
        win.manager.streakAchieved(7, won: true)
        win.manager.gameCompleted(won: true, streak: 7)
        win.advance(1)
        #expect(win.requests.value == 0)
        #expect(win.events(named: "review_prompt_shown").isEmpty)

        win.advance(1)
        let shown = win.only("review_prompt_shown")
        #expect(text(shown, "reason") == "streak_7")
        #expect(text(shown, "result") == "won")
        #expect(shown["after_loss"] == nil)
        #expect(win.manager.pendingStreakReviewMilestone == 0)

        let loss = make(gamesCompleted: 5)
        defer { loss.cleanup() }
        loss.manager.streakAchieved(7, won: false)
        loss.manager.gameCompleted(won: false, streak: 7)
        loss.advance(8)
        #expect(loss.requests.value == 0)
        #expect(loss.events(named: "review_prompt_shown").isEmpty)
        #expect(loss.manager.pendingStreakReviewMilestone == 7)
        let skipped = loss.only("review_prompt_skipped")
        #expect(text(skipped, "skip_reason") == "loss")
        #expect(text(skipped, "reason") == "streak_7")
        #expect(text(skipped, "result") == "lost")
    }

    @Test func pendingMilestoneIsAskedOnTheNextWinWithTheOriginalReason() {
        let harness = make(gamesCompleted: 5, gamesWon: 2)
        defer { harness.cleanup() }

        harness.manager.streakAchieved(7, won: false)
        #expect(harness.manager.pendingStreakReviewMilestone == 7)
        harness.manager.streakAchieved(14, won: false)
        #expect(harness.manager.pendingStreakReviewMilestone == 14)

        harness.manager.gameCompleted(won: true, streak: 15)
        harness.advance(2)

        let shown = harness.only("review_prompt_shown")
        #expect(text(shown, "reason") == "streak_14")
        #expect(text(shown, "trigger") == "streak_14")
        #expect(text(shown, "result") == "won")
        #expect(shown["after_loss"] as? Bool == true)
        #expect(number(shown, "streak") == 15)
        #expect(harness.manager.pendingStreakReviewMilestone == 0)
        #expect(harness.requests.value == 1)
    }

    @Test func pendingMilestoneSurvivesASheetAndClearsOnHardLimits() {
        let sheet = make(gamesCompleted: 5, gamesWon: 2)
        defer { sheet.cleanup() }
        sheet.presented.value = true
        sheet.manager.streakAchieved(7, won: false)
        sheet.manager.gameCompleted(won: true, streak: 8)
        sheet.advance(2)
        #expect(sheet.requests.value == 0)
        #expect(sheet.events(named: "review_prompt_skipped").filter { text($0, "skip_reason") == "sheet_showing" }.isEmpty)
        #expect(sheet.manager.pendingStreakReviewMilestone == 7)

        sheet.advance(6)
        #expect(sheet.requests.value == 0)
        #expect(sheet.skippedReasons() == ["loss", "sheet_showing"])
        #expect(sheet.manager.pendingStreakReviewMilestone == 7)

        sheet.presented.value = false
        sheet.manager.gameCompleted(won: true, streak: 9)
        sheet.advance(2)
        let shown = sheet.only("review_prompt_shown")
        #expect(text(shown, "reason") == "streak_7")
        #expect(shown["after_loss"] as? Bool == true)
        #expect(sheet.manager.pendingStreakReviewMilestone == 0)

        let cooldown = make(gamesCompleted: 5, gamesWon: 2, dates: [daysAgo(10)])
        defer { cooldown.cleanup() }
        cooldown.manager.streakAchieved(7, won: false)
        cooldown.manager.gameCompleted(won: true, streak: 8)
        #expect(cooldown.manager.pendingStreakReviewMilestone == 0)
        #expect(cooldown.skippedReasons().contains("cooldown"))
        cooldown.advance(8)
        #expect(cooldown.requests.value == 0)

        let capped = make(gamesCompleted: 5, gamesWon: 2, dates: [daysAgo(100), daysAgo(200), daysAgo(300)])
        defer { capped.cleanup() }
        capped.manager.streakAchieved(14, won: false)
        capped.manager.gameCompleted(won: true, streak: 15)
        #expect(capped.manager.pendingStreakReviewMilestone == 0)
        #expect(capped.skippedReasons().contains("limit_365_days"))
        capped.advance(8)
        #expect(capped.requests.value == 0)

        let tooFew = make(gamesCompleted: 3, gamesWon: 1)
        defer { tooFew.cleanup() }
        tooFew.manager.streakAchieved(7, won: false)
        #expect(tooFew.manager.pendingStreakReviewMilestone == 7)
        tooFew.manager.gameCompleted(won: true, streak: 8)
        #expect(tooFew.manager.pendingStreakReviewMilestone == 0)
        #expect(tooFew.skippedReasons().contains("too_few_cases"))
    }

    @Test func nothingIsRequestedBeforeTheTwoSecondDelay() {
        let harness = make(gamesCompleted: 5, gamesWon: 2)
        defer { harness.cleanup() }
        harness.manager.streakAchieved(7, won: true)
        harness.advance(1)
        #expect(harness.requests.value == 0)
        #expect(harness.events(named: "review_prompt_shown").isEmpty)
        harness.advance(1)
        #expect(harness.requests.value == 1)
        #expect(number(harness.only("review_prompt_shown"), "delay_seconds") == 2)
    }

    @Test func aSheetBlocksUntilItClosesOrTheRetryWindowEnds() {
        let closes = make(gamesCompleted: 5, gamesWon: 2)
        defer { closes.cleanup() }
        closes.presented.value = true
        closes.manager.streakAchieved(7, won: true)
        closes.advance(2)
        #expect(closes.requests.value == 0)

        closes.presented.value = false
        closes.advance(1)
        #expect(closes.requests.value == 1)
        #expect(number(closes.only("review_prompt_shown"), "delay_seconds") == 3)
        #expect(closes.events(named: "review_prompt_skipped").isEmpty)

        let stuck = make(gamesCompleted: 5, gamesWon: 2)
        defer { stuck.cleanup() }
        stuck.manager.isScreenBusy = { true }
        stuck.manager.streakAchieved(7, won: true)
        stuck.advance(2)
        #expect(stuck.requests.value == 0)
        #expect(stuck.events(named: "review_prompt_skipped").isEmpty)
        stuck.advance(6)
        #expect(stuck.requests.value == 0)
        #expect(stuck.skippedReasons() == ["sheet_showing"])
        stuck.advance(5)
        #expect(stuck.requests.value == 0)
    }

    @Test func leavingTheResultScreenCancelsTheAsk() {
        let harness = make(gamesCompleted: 5, gamesWon: 2)
        defer { harness.cleanup() }
        harness.manager.streakAchieved(7, won: true)
        harness.advance(1)
        harness.manager.playerLeftResultScreen()
        harness.manager.playerLeftResultScreen()
        harness.advance(10)

        #expect(harness.requests.value == 0)
        #expect(harness.events(named: "review_prompt_shown").isEmpty)
        #expect(harness.skippedReasons() == ["left_screen"])
        #expect(harness.manager.pendingStreakReviewMilestone == 7)

        harness.manager.gameCompleted(won: true, streak: 8)
        harness.advance(2)
        let shown = harness.only("review_prompt_shown")
        #expect(text(shown, "reason") == "streak_7")
        #expect(text(shown, "result") == "won")
        #expect(shown["after_loss"] == nil)
        #expect(harness.manager.pendingStreakReviewMilestone == 0)

        let builder = make(gamesCompleted: 5)
        defer { builder.cleanup() }
        builder.manager.differentialBuilt(streak: 4)
        builder.manager.differentialBuilt(streak: 4)
        builder.advance(1)
        builder.manager.playerLeftDifferentialBuilder()
        builder.advance(10)
        #expect(builder.requests.value == 0)
        let skipped = builder.only("review_prompt_skipped")
        #expect(text(skipped, "skip_reason") == "left_screen")
        #expect(text(skipped, "trigger_context") == "differential_builder")
    }

    @Test func rollingWindowAndCooldown() {
        let now = Date()
        #expect(ReviewPromptRules.promptsInLast365Days(
            [daysAgo(100, from: now), daysAgo(200, from: now), daysAgo(300, from: now)], now: now) == 3)
        #expect(ReviewPromptRules.promptsInLast365Days(
            [daysAgo(100, from: now), daysAgo(200, from: now), daysAgo(366, from: now)], now: now) == 2)
        #expect(ReviewPromptRules.blockingSkip(
            gamesCompleted: 5,
            requestDates: [daysAgo(100, from: now), daysAgo(200, from: now), daysAgo(300, from: now)],
            now: now) == "limit_365_days")
        #expect(ReviewPromptRules.blockingSkip(
            gamesCompleted: 5,
            requestDates: [daysAgo(100, from: now), daysAgo(200, from: now), daysAgo(366, from: now)],
            now: now) == nil)
        #expect(ReviewPromptRules.blockingSkip(
            gamesCompleted: 5, requestDates: [daysAgo(59, from: now)], now: now) == "cooldown")
        #expect(ReviewPromptRules.blockingSkip(
            gamesCompleted: 5, requestDates: [daysAgo(60, from: now)], now: now) == nil)

        let blocked = make(now: now, gamesCompleted: 5, dates: [daysAgo(100, from: now), daysAgo(200, from: now), daysAgo(300, from: now)])
        defer { blocked.cleanup() }
        #expect(blocked.manager.storedReviewRequestDates.count == 3)
        #expect(blocked.manager.canPromptForReview == false)
        blocked.manager.streakAchieved(7, won: true)
        blocked.advance(8)
        #expect(blocked.requests.value == 0)
        #expect(blocked.skippedReasons() == ["limit_365_days"])

        let allowed = make(now: now, gamesCompleted: 5, dates: [daysAgo(100, from: now), daysAgo(200, from: now), daysAgo(366, from: now)])
        defer { allowed.cleanup() }
        #expect(allowed.manager.canPromptForReview == true)
        allowed.manager.streakAchieved(7, won: true)
        allowed.advance(2)
        #expect(allowed.requests.value == 1)
        let shown = allowed.only("review_prompt_shown")
        #expect(number(shown, "prompts_last_365_days") == 3)
        #expect(number(shown, "prompts_this_year") == 3)

        let recent = make(now: now, gamesCompleted: 5, dates: [daysAgo(30, from: now)])
        defer { recent.cleanup() }
        recent.manager.streakAchieved(7, won: true)
        recent.advance(8)
        #expect(recent.requests.value == 0)
        #expect(recent.skippedReasons() == ["cooldown"])
    }

    @Test func migrationSeedsTheRollingListOnce() {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 12))!
        let lastDecember = calendar.date(from: DateComponents(year: 2025, month: 12, day: 20, hour: 12))!
        let requestYear = calendar.component(.year, from: lastDecember)

        let kept = make(now: now, migrated: false) { defaults in
            defaults.set(lastDecember, forKey: "lastReviewRequestDate")
            defaults.set(2, forKey: "reviewPromptsThisYear")
            defaults.set(requestYear, forKey: "lastReviewPromptYear")
        }
        defer { kept.cleanup() }
        #expect(kept.manager.storedReviewRequestDates.count == 2)
        #expect(ReviewPromptRules.migratedRequestDates(
            lastReviewRequestDate: lastDecember,
            reviewPromptsThisYear: 2,
            lastReviewPromptYear: requestYear,
            now: now,
            calendar: calendar
        ).count == 2)

        kept.defaults.set(0, forKey: "reviewPromptsThisYear")
        let again = AppStoreReviewManager(
            defaults: kept.defaults,
            clock: kept.clock,
            scheduler: ManualScheduler(clock: kept.clock),
            isSomethingPresented: { false },
            performReviewRequest: { false },
            track: { _, _ in }
        )
        #expect(again.storedReviewRequestDates.count == 2)

        let january = make(now: now, migrated: false) { defaults in
            defaults.set(daysAgo(20, from: now), forKey: "lastReviewRequestDate")
            defaults.set(0, forKey: "reviewPromptsThisYear")
            defaults.set(calendar.component(.year, from: now), forKey: "lastReviewPromptYear")
        }
        defer { january.cleanup() }
        #expect(january.manager.storedReviewRequestDates.count == 1)

        let mismatch = make(now: now, migrated: false) { defaults in
            defaults.set(daysAgo(20, from: now), forKey: "lastReviewRequestDate")
            defaults.set(2, forKey: "reviewPromptsThisYear")
            defaults.set(requestYear - 5, forKey: "lastReviewPromptYear")
        }
        defer { mismatch.cleanup() }
        #expect(mismatch.manager.storedReviewRequestDates.count == 1)

        let old = make(now: now, migrated: false) { defaults in
            defaults.set(daysAgo(400, from: now), forKey: "lastReviewRequestDate")
            defaults.set(3, forKey: "reviewPromptsThisYear")
            defaults.set(calendar.component(.year, from: daysAgo(400, from: now)), forKey: "lastReviewPromptYear")
        }
        defer { old.cleanup() }
        #expect(old.manager.storedReviewRequestDates.isEmpty)
    }

    @Test func shownAndSkippedEventsCarryTheTriggerProperties() {
        let harness = make(gamesCompleted: 5, gamesWon: 2)
        defer { harness.cleanup() }
        harness.manager.streakAchieved(7, won: true)
        harness.advance(2)
        let shown = harness.only("review_prompt_shown")
        #expect(text(shown, "reason") == "streak_7")
        #expect(text(shown, "trigger") == "streak_7")
        #expect(text(shown, "result") == "won")
        #expect(text(shown, "trigger_context") == "result_screen")
        #expect(number(shown, "streak") == 7)
        #expect(number(shown, "delay_seconds") == 2)
        #expect(number(shown, "prompts_last_365_days") == 1)
        #expect(number(shown, "prompts_this_year") == 1)

        let loss = make(gamesCompleted: 5)
        defer { loss.cleanup() }
        loss.manager.streakAchieved(21, won: false)
        let skipped = loss.only("review_prompt_skipped")
        #expect(text(skipped, "reason") == "streak_21")
        #expect(text(skipped, "trigger") == "streak_21")
        #expect(text(skipped, "skip_reason") == "loss")
        #expect(text(skipped, "result") == "lost")
        #expect(text(skipped, "trigger_context") == "result_screen")
        #expect(number(skipped, "streak") == 21)

        let quiet = make(gamesCompleted: 5, gamesWon: 2)
        defer { quiet.cleanup() }
        quiet.manager.gameCompleted(won: true, streak: 3)
        quiet.manager.streakAchieved(8, won: true)
        quiet.advance(8)
        #expect(quiet.log.events.isEmpty)
        #expect(quiet.requests.value == 0)
    }

    @Test func limitsAreCheckedAgainWhenTheAskFires() {
        let harness = make(gamesCompleted: 5, gamesWon: 4)
        defer { harness.cleanup() }
        harness.manager.streakAchieved(7, won: true)
        harness.manager.gameCompleted(won: true, streak: 7)
        harness.advance(2)

        let shown = harness.events(named: "review_prompt_shown")
        #expect(shown.count == 1)
        #expect(text(shown[0], "reason") == "streak_7")
        #expect(harness.skippedReasons() == ["cooldown"])
        let cooldown = harness.events(named: "review_prompt_skipped")[0]
        #expect(text(cooldown, "reason") == "five_wins")
        #expect(harness.requests.value == 1)
    }

    @Test func firstWinIsGoneAndFiveCasesAreRequired() {
        let first = make(gamesCompleted: 5, gamesWon: 0)
        defer { first.cleanup() }
        first.manager.gameCompleted(won: true, isFirstWin: true, streak: 1)
        first.advance(8)
        #expect(first.requests.value == 0)
        #expect(first.log.events.isEmpty)
        #expect(first.events(named: "review_prompt_shown").allSatisfy { text($0, "reason") != "first_win" })

        let four = make(gamesCompleted: 4, gamesWon: 2)
        defer { four.cleanup() }
        four.manager.streakAchieved(7, won: true)
        four.advance(8)
        #expect(four.requests.value == 0)
        #expect(four.skippedReasons() == ["too_few_cases"])
        #expect(four.manager.pendingStreakReviewMilestone == 0)

        let five = make(gamesCompleted: 5, gamesWon: 2)
        defer { five.cleanup() }
        five.manager.streakAchieved(7, won: true)
        five.advance(2)
        #expect(five.requests.value == 1)
        #expect(text(five.only("review_prompt_shown"), "reason") == "streak_7")

        let lowBuilder = make(gamesCompleted: 4)
        defer { lowBuilder.cleanup() }
        lowBuilder.manager.differentialBuilt(streak: 2)
        #expect(lowBuilder.log.events.isEmpty)
        lowBuilder.manager.differentialBuilt(streak: 2)
        #expect(lowBuilder.skippedReasons() == ["too_few_cases"])
        let lowSkip = lowBuilder.only("review_prompt_skipped")
        #expect(text(lowSkip, "reason") == "differential_built")
        #expect(text(lowSkip, "result") == "not_applicable")
        #expect(text(lowSkip, "trigger_context") == "differential_builder")
        lowBuilder.advance(8)
        #expect(lowBuilder.requests.value == 0)

        let readyBuilder = make(gamesCompleted: 5)
        defer { readyBuilder.cleanup() }
        readyBuilder.manager.differentialBuilt(streak: 3)
        readyBuilder.manager.differentialBuilt(streak: 3)
        readyBuilder.advance(1)
        #expect(readyBuilder.requests.value == 0)
        readyBuilder.advance(1)
        let built = readyBuilder.only("review_prompt_shown")
        #expect(text(built, "reason") == "differential_built")
        #expect(text(built, "trigger") == "differential_built")
        #expect(text(built, "result") == "not_applicable")
        #expect(text(built, "trigger_context") == "differential_builder")
        #expect(number(built, "streak") == 3)
        #expect(built["after_loss"] == nil)
    }

    @Test func perfectScoreStillRequiresOneHint() {
        let missed = make(gamesCompleted: 5, gamesWon: 2)
        defer { missed.cleanup() }
        missed.manager.gameCompleted(won: true, streak: 2)
        missed.advance(8)
        #expect(missed.requests.value == 0)
        #expect(missed.log.events.isEmpty)

        let perfect = make(gamesCompleted: 5, gamesWon: 2)
        defer { perfect.cleanup() }
        perfect.manager.gameCompleted(won: true, hintsUsed: 1, streak: 2)
        perfect.advance(2)
        let shown = perfect.only("review_prompt_shown")
        #expect(text(shown, "reason") == "perfect_score")
        #expect(text(shown, "result") == "won")
        #expect(number(shown, "perfect_scores") == 1)
    }

    // MARK: - Harness

    @MainActor
    private final class EventLog {
        var events: [(name: String, properties: [String: Any])] = []
    }

    private final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    @MainActor
    private final class ManualClock: ReviewClock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    @MainActor
    private final class ManualScheduler: ReviewPromptScheduling {
        let clock: ManualClock
        private struct Item {
            let id: UUID
            let fireAt: Date
            let work: () -> Void
        }
        private var items: [Item] = []

        init(clock: ManualClock) {
            self.clock = clock
        }

        func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> UUID {
            let id = UUID()
            items.append(Item(id: id, fireAt: clock.now.addingTimeInterval(delay), work: work))
            return id
        }

        func cancel(_ id: UUID) {
            items.removeAll { $0.id == id }
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(seconds)
            while true {
                guard let index = items.indices.min(by: { items[$0].fireAt < items[$1].fireAt }) else { break }
                let item = items[index]
                guard item.fireAt <= target else { break }
                items.remove(at: index)
                clock.now = item.fireAt
                item.work()
            }
            clock.now = target
        }
    }

    @MainActor
    private struct Harness {
        let manager: AppStoreReviewManager
        let clock: ManualClock
        let scheduler: ManualScheduler
        let defaults: UserDefaults
        let suite: String
        let log: EventLog
        let presented: Box<Bool>
        let requests: Box<Int>

        func advance(_ seconds: TimeInterval) {
            scheduler.advance(by: seconds)
        }

        func events(named name: String) -> [[String: Any]] {
            log.events.filter { $0.name == name }.map(\.properties)
        }

        func only(_ name: String) -> [String: Any] {
            let matched = events(named: name)
            #expect(matched.count == 1)
            return matched.first ?? [:]
        }

        func skippedReasons() -> [String] {
            events(named: "review_prompt_skipped").compactMap { $0["skip_reason"] as? String }
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private func make(
        now: Date = Date(),
        gamesCompleted: Int = 0,
        gamesWon: Int = 0,
        dates: [Date] = [],
        migrated: Bool = true,
        prepare: ((UserDefaults) -> Void)? = nil
    ) -> Harness {
        let suite = "AppStoreReviewTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(gamesCompleted, forKey: "gamesCompletedCount")
        defaults.set(gamesWon, forKey: "gamesWonCount")
        if !dates.isEmpty {
            defaults.set(dates, forKey: "reviewRequestDates")
        }
        if migrated {
            defaults.set(true, forKey: "reviewRequestDatesMigrated")
        }
        prepare?(defaults)

        let clock = ManualClock(now)
        let scheduler = ManualScheduler(clock: clock)
        let log = EventLog()
        let presented = Box(false)
        let requests = Box(0)
        let manager = AppStoreReviewManager(
            defaults: defaults,
            clock: clock,
            scheduler: scheduler,
            isSomethingPresented: { presented.value },
            performReviewRequest: {
                requests.value += 1
                return true
            },
            track: { name, properties in
                log.events.append((name, properties))
            }
        )
        return Harness(
            manager: manager,
            clock: clock,
            scheduler: scheduler,
            defaults: defaults,
            suite: suite,
            log: log,
            presented: presented,
            requests: requests
        )
    }

    private func daysAgo(_ days: Int, from now: Date = Date()) -> Date {
        Calendar.current.date(byAdding: .day, value: -days, to: now)!
    }

    private func text(_ properties: [String: Any], _ key: String) -> String? {
        properties[key] as? String
    }

    private func number(_ properties: [String: Any], _ key: String) -> Int? {
        properties[key] as? Int
    }
}
