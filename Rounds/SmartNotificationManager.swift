//
//  SmartNotificationManager.swift
//  Rounds
//
//  Every local notification Rounds sends, and the one rule behind them.
//
//  THE RULE (also how Settings describes it)
//  1. Daily reminder at the player's chosen time (default 7 pm), on each of
//     the next 7 days the player hasn't played yet. "Played" means finished
//     any case, on this phone or on the web (lastPlayedDate is merged from
//     the server), the same thing the streak counts.
//  2. Streak saver at 9:30 pm, only on a day a streak of 2+ really ends at
//     midnight and only if the daily reminder is earlier than 9 pm. Not in
//     Chill.
//  3. After 3 days away the reminder eases off: day 5, day 7, then once a
//     week. A player who never finished a case gets three days, then nothing.
//  At most two a day. Nothing else.
//
//  The schedule is rebuilt from scratch on every call: every pending request
//  is removed first, including ones left by older versions (a repeating
//  "rounds.daily.reminder" from Dec 2025 – Feb 2026, rank alerts, the weekly
//  recap), so nothing stale ever survives.
//
//  Copy is honest and kind: it never invents rankings or percentages, never
//  mentions a streak that has already ended, and never shames.
//

import Foundation
import UserNotifications
import SwiftData

// MARK: - Style

enum NotificationIntensity: String, CaseIterable, Codable {
    case chill = "chill"
    case normal = "normal"
    case intense = "intense"

    var displayName: String {
        switch self {
        case .chill: return "Chill"
        case .normal: return "Normal"
        case .intense: return "Intense"
        }
    }

    var description: String {
        switch self {
        case .chill: return "One gentle reminder a day, no streak alerts"
        case .normal: return "A daily reminder, plus a 9:30 pm heads-up if your streak is about to end"
        case .intense: return "Same schedule as Normal, with high-energy wording"
        }
    }

    var icon: String {
        switch self {
        case .chill: return "leaf.fill"
        case .normal: return "bell.fill"
        case .intense: return "flame.fill"
        }
    }
}

// MARK: - Player state the rule needs

struct NotificationContext {
    /// Streak as stored. Only trusted while `streakAlive`.
    let currentStreak: Int
    /// Calendar days since the last finished case (0 = today). 999 if never.
    let daysSinceLastPlay: Int
    let gamesPlayed: Int

    var hasPlayedToday: Bool { daysSinceLastPlay == 0 }
    /// The streak still counts today: played today or yesterday.
    var streakAlive: Bool { currentStreak > 0 && daysSinceLastPlay <= 1 }
}

/// One planned notification. Pure data, so the rule can be checked without
/// touching the notification center.
struct PlannedNotification: Equatable {
    let id: String
    let fireDate: Date
    let title: String
    let body: String
}

// MARK: - Manager

final class SmartNotificationManager {
    static let shared = SmartNotificationManager()

    private let center = UNUserNotificationCenter.current()

    private let intensityKey = "notification_intensity"
    /// The player's own on/off choice in Settings. Separate from the system
    /// permission, so "off" stays off.
    private let enabledKey = "notifications.enabledByPlayer"
    private let askedKey = "notifications.permissionAsked"
    // Same keys as AboutView's @AppStorage.
    private let reminderHourKey = "dailyReminderHour"
    private let reminderMinuteKey = "dailyReminderMinute"

    static let saverHour = 21
    static let saverMinute = 30
    private static let windowDays = 7

    private init() {}

    // MARK: Settings

    var reminderHour: Int { (UserDefaults.standard.object(forKey: reminderHourKey) as? Int) ?? 19 }
    var reminderMinute: Int { UserDefaults.standard.integer(forKey: reminderMinuteKey) }

    var currentIntensity: NotificationIntensity {
        get { NotificationIntensity(rawValue: UserDefaults.standard.string(forKey: intensityKey) ?? "") ?? .normal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: intensityKey) }
    }

    var isEnabledByPlayer: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    // MARK: Permission

    func requestAuthorization(completion: @escaping (Bool) -> Void = { _ in }) {
        UserDefaults.standard.set(true, forKey: askedKey)
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                AnalyticsManager.shared.track("notification_permission_result", properties: ["granted": granted])
                completion(granted)
            }
        }
    }

    /// After a player's first finished case, ask once for permission (the
    /// app never asked new players before, so most never got reminders).
    func askAfterFirstCaseIfNeeded(stats: PlayerStats) {
        guard stats.gamesPlayed >= 1, isEnabledByPlayer,
              !UserDefaults.standard.bool(forKey: askedKey) else { return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self.requestAuthorization { granted in
                    if granted { self.refreshReminders(stats: stats) }
                }
            }
        }
    }

    // MARK: The one entry point

    /// Rebuilds the whole schedule from the player's current state. Safe to
    /// call as often as you like: launch, foreground, after a case, after a
    /// sync, after a settings change.
    func refreshReminders(stats: PlayerStats, achievements: AchievementProgress? = nil) {
        let context = Self.buildContext(from: stats, achievements: achievements)
        let plan = isEnabledByPlayer
            ? Self.plan(context: context, now: Date(), hour: reminderHour, minute: reminderMinute,
                        intensity: currentIntensity)
            : []

        center.removeAllPendingNotificationRequests()
        let calendar = Calendar.current
        for item in plan {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default
            content.threadIdentifier = "rounds.reminders"
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: item.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger))
        }
        #if DEBUG
        let f = DateFormatter(); f.dateFormat = "EEE d MMM HH:mm"
        print("🔔 Reminders rebuilt (\(plan.count)): " + plan.map { "\(f.string(from: $0.fireDate)) \($0.title)" }.joined(separator: " | "))
        #endif
    }

    /// The player turned reminders off (or back on) in Settings.
    func setEnabledByPlayer(_ enabled: Bool, stats: PlayerStats?) {
        isEnabledByPlayer = enabled
        if let stats { refreshReminders(stats: stats) } else if !enabled { center.removeAllPendingNotificationRequests() }
    }

    func clearBadge() {
        center.setBadgeCount(0)
    }

    // MARK: The rule

    static func plan(context: NotificationContext, now: Date, hour: Int, minute: Int,
                     intensity: NotificationIntensity, calendar: Calendar = .current) -> [PlannedNotification] {
        var out: [PlannedNotification] = []
        let today = calendar.startOfDay(for: now)
        let neverPlayed = context.daysSinceLastPlay >= 999

        for d in 0..<windowDays {
            guard let day = calendar.date(byAdding: .day, value: d, to: today) else { continue }
            // Today is known; a future day is planned as "not played yet" (if
            // the player does play, the next refresh removes it).
            if d == 0 && context.hasPlayedToday { continue }

            let daysAway = neverPlayed ? 999 : (context.hasPlayedToday ? d : context.daysSinceLastPlay + d)
            // A streak is still alive on day d only if the last play was the day before.
            let streakAtStake = (daysAway == 1 && context.currentStreak > 0) ? context.currentStreak : 0

            // Ease off after 3 days away: day 5 and 7, then once a week.
            let remind = neverPlayed
                ? d <= 2
                : (daysAway <= 3 || daysAway == 5 || daysAway == 7 || (daysAway > 7 && daysAway % 7 == 0))
            if remind, let fire = at(hour, minute, on: day, calendar), fire > now {
                let msg = dailyMessage(streak: streakAtStake, daysAway: daysAway, neverPlayed: neverPlayed,
                                       intensity: intensity, seed: d)
                out.append(.init(id: "rounds.daily.\(d)", fireDate: fire, title: msg.title, body: msg.body))
            }

            // Streak saver: a real streak ends at midnight tonight.
            let reminderIsEarly = hour * 60 + minute <= saverHour * 60 + saverMinute - 30
            if intensity != .chill, streakAtStake >= 2, reminderIsEarly,
               let fire = at(saverHour, saverMinute, on: day, calendar), fire > now {
                let msg = saverMessage(streak: streakAtStake, intensity: intensity)
                out.append(.init(id: "rounds.saver.\(d)", fireDate: fire, title: msg.title, body: msg.body))
            }
        }
        return out
    }

    private static func at(_ hour: Int, _ minute: Int, on day: Date, _ calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    // MARK: Copy

    typealias Message = (title: String, body: String)

    /// Sample for the Settings preview: what the next daily reminder would say.
    func generateSampleMessage(context: NotificationContext?, intensity: NotificationIntensity) -> Message {
        guard let c = context else { return Self.dailyMessage(streak: 0, daysAway: 1, neverPlayed: false, intensity: intensity, seed: 0) }
        let tomorrowAway = c.hasPlayedToday ? 1 : c.daysSinceLastPlay
        let streak = (c.streakAlive && tomorrowAway == 1) ? c.currentStreak : 0
        return Self.dailyMessage(streak: streak, daysAway: tomorrowAway, neverPlayed: c.daysSinceLastPlay >= 999,
                                 intensity: intensity, seed: Int.random(in: 0..<3))
    }

    private static func pick(_ options: [Message], _ seed: Int) -> Message {
        options[abs(seed) % options.count]
    }

    static func dailyMessage(streak: Int, daysAway: Int, neverPlayed: Bool,
                             intensity: NotificationIntensity, seed: Int) -> Message {
        if neverPlayed {
            return pick([
                ("🩺 Today's case is ready", "A patient, five clues, one diagnosis. Takes about two minutes."),
                ("Can you crack today's case?", "Start with the first clue and see how fast you get there."),
                ("🧠 Your first case is waiting", "Quick, free, and good practice for Step 1."),
            ], seed)
        }
        if streak > 0 {
            switch intensity {
            case .chill:
                return pick([
                    ("Day \(streak + 1) is ready 🌱", "Today's case keeps your \(streak)-day streak going, whenever suits you."),
                    ("🩺 A quick case?", "Your \(streak)-day streak is one case away from \(streak + 1)."),
                    ("Today's case is up", "A couple of minutes keeps your \(streak)-day streak alive."),
                ], seed)
            case .normal:
                return pick([
                    ("🔥 \(streak)-day streak", "Today's case makes it \(streak + 1). Ready?"),
                    ("Keep it going: day \(streak + 1)", "Your streak is waiting on today's case."),
                    ("🩺 Today's case is live", "One case keeps your \(streak)-day streak alive."),
                ], seed)
            case .intense:
                return pick([
                    ("🔥 DAY \(streak + 1). LET'S GO.", "\(streak) days down. Lock in today's case."),
                    ("⚡️ \(streak)-DAY STREAK", "Don't stop now. Today's case is ready."),
                    ("💪 Make it \(streak + 1)", "Your streak is on the line today. You've got this."),
                ], seed)
            }
        }
        if daysAway >= 3 {
            return pick([
                ("We saved you a case 🩺", "No pressure. Today's case is ready whenever you are."),
                ("New cases since you left", "Pick up where you left off, one case at a time."),
                ("👋 Fancy a quick case?", "A fresh diagnosis is waiting. Start a new streak today."),
            ], seed)
        }
        switch intensity {
        case .chill:
            return pick([
                ("Today's case is ready 🌱", "Play whenever you have a couple of minutes."),
                ("🩺 A quick case?", "A little practice goes a long way."),
                ("New case available", "Start a streak today, at your own pace."),
            ], seed)
        case .normal:
            return pick([
                ("🩺 Today's case is live", "Can you name it in two clues or fewer?"),
                ("Start a streak today 🔥", "Day 1 is one case away."),
                ("🧠 New case ready", "Five clues, one diagnosis. Give it a go."),
            ], seed)
        case .intense:
            return pick([
                ("⚡️ CASE TIME", "Today's diagnosis is waiting. Go get it."),
                ("🔥 DAY 1 STARTS NOW", "Every streak starts with one case."),
                ("💪 Ready for today's case?", "Sharpen up. It takes two minutes."),
            ], seed)
        }
    }

    static func saverMessage(streak: Int, intensity: NotificationIntensity) -> Message {
        switch intensity {
        case .intense:
            return ("⏰ \(streak)-DAY STREAK ENDS AT MIDNIGHT", "One case saves it. Go!")
        default:
            return ("⏰ Your \(streak)-day streak ends at midnight", "One quick case keeps it going.")
        }
    }
}

// MARK: - Context from PlayerStats

extension SmartNotificationManager {
    static func buildContext(from stats: PlayerStats, achievements: AchievementProgress? = nil) -> NotificationContext {
        let days: Int
        if let last = stats.lastPlayedDate {
            let cal = Calendar.current
            days = max(0, cal.dateComponents([.day], from: cal.startOfDay(for: last), to: cal.startOfDay(for: Date())).day ?? 0)
        } else {
            days = 999
        }
        return NotificationContext(currentStreak: stats.currentStreak, daysSinceLastPlay: days,
                                   gamesPlayed: stats.gamesPlayed)
    }
}
