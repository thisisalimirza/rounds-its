//
//  AccountGate.swift
//  Rounds
//
//  Decides when a player must save their progress to an account.
//
//  93% of accounts were anonymous: progress that dies with the phone, players
//  the leaderboard and the web app never hear about. The soft prompt was
//  dismissed far more often than it was used. So from this release an
//  anonymous player who has played at least `minCases` cases is asked, full
//  screen, to connect an email before carrying on, and a signed-in player
//  missing a name or school is asked for those.
//
//  One rule covers both groups:
//    * existing players with 3+ cases see it on first launch of the update;
//    * everyone else plays freely until their third finished case.
//
//  Why 3: in PostHog (iOS, Jun–Dec 2026), players who finished 1 case in
//  their first 3 days were still playing in days 7–21 15% of the time, 2
//  cases 29%, 3 or more about 56%. Three cases is where Rounds sticks, so it
//  is the moment to ask; asking earlier taxes people who haven't decided yet.
//
//  Remote control lives in `public.app_config`, key `ios_account_gate`:
//      {"mode": "required" | "skippable" | "off", "min_cases": 3}
//  No row means the defaults below. The last value read is cached, so an
//  offline launch behaves like the last online one. Flip it to "skippable" or
//  "off" in Supabase to relax the gate without shipping a build, e.g. if
//  email delivery is having a bad day.
//

import Foundation
import Network
import Supabase
import SwiftData
import SwiftUI

@MainActor
@Observable
final class AccountGate {

    static let shared = AccountGate()

    enum Mode: String {
        case required    // no way past except offline
        case skippable   // shows "Not now"
        case off         // never shown
    }

    enum Step: Int, Comparable {
        case email, code, aboutYou, done
        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    // MARK: Config

    private static let modeKey = "accountGate.mode"
    private static let minCasesKey = "accountGate.minCases"
    /// The activation point; see the header comment.
    static let defaultMinCases = 3

    private(set) var mode: Mode
    private(set) var minCases: Int

    // MARK: Presentation state

    /// Where the open gate started, or nil when it is not showing. Latched:
    /// once open it stays open until `finish`, even though signing in flips
    /// the conditions that opened it halfway through.
    private(set) var activeStart: Step?

    /// Set by "Not now" or the offline escape. Per launch, not stored, so the
    /// ask comes back next time.
    private var dismissedThisLaunch = false

    // MARK: Connectivity

    private(set) var isOnline = true
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        let defaults = UserDefaults.standard
        mode = Mode(rawValue: defaults.string(forKey: Self.modeKey) ?? "") ?? .required
        let cached = defaults.integer(forKey: Self.minCasesKey)
        minCases = cached > 0 ? cached : Self.defaultMinCases

        // Goes through `shared` rather than capturing self: the handler runs
        // on the monitor's queue, and this object is a main-actor singleton.
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in AccountGate.shared.isOnline = online }
        }
        monitor.start(queue: DispatchQueue(label: "AccountGate.network"))
    }

    // MARK: Remote config

    private struct ConfigRow: Decodable {
        struct Value: Decodable {
            let mode: String?
            let min_cases: Int?
        }
        let value: Value
    }

    func refreshConfig() async {
        do {
            let rows: [ConfigRow] = try await AccountManager.shared.supabase
                .from("app_config")
                .select("value")
                .eq("key", value: "ios_account_gate")
                .limit(1)
                .execute()
                .value

            let value = rows.first?.value
            let newMode = value?.mode.flatMap(Mode.init(rawValue:)) ?? .required
            let newMin = max(0, value?.min_cases ?? Self.defaultMinCases)

            mode = newMode
            minCases = newMin
            UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeKey)
            UserDefaults.standard.set(max(newMin, 1), forKey: Self.minCasesKey)
        } catch {
            // Keep the cached values.
            print("⚠️ AccountGate config error: \(error.localizedDescription)")
        }
    }

    // MARK: Decision

    /// Which step the gate should open at right now, or nil to stay closed.
    func stepToOpen(casesPlayed: Int, onboardingDone: Bool) -> Step? {
        let account = AccountManager.shared
        guard mode != .off, onboardingDone, !dismissedThisLaunch else { return nil }

        // Before bootstrap finishes, trust the session stored on the device,
        // so an anonymous player meets the gate on the first frame instead of
        // getting a second or two of a live home screen.
        let anonymous = account.isReady ? account.isAnonymousAccount
                                        : account.storedSessionIsAnonymous
        if anonymous {
            return casesPlayed >= minCases ? .email : nil
        }

        // Missing details can only be known after the profile is fetched.
        guard account.isReady else { return nil }
        return account.needsProfileDetails ? .aboutYou : nil
    }

    func open(at step: Step, casesPlayed: Int) {
        guard activeStart == nil else { return }
        activeStart = step
        AnalyticsManager.shared.track("account_gate_shown", properties: [
            "mode": mode.rawValue,
            "start_step": step == .email ? "email" : "about_you",
            "cases_played": casesPlayed,
        ])
    }

    /// The player escaped without finishing ("Not now", or offline).
    func dismissForNow(reason: String, step: Step) {
        dismissedThisLaunch = true
        withAnimation(.easeInOut(duration: 0.3)) { activeStart = nil }
        AnalyticsManager.shared.track("account_gate_skipped", properties: [
            "reason": reason,
            "step": String(describing: step),
            "mode": mode.rawValue,
        ])
    }

    /// Everything saved.
    func finish() {
        withAnimation(.easeInOut(duration: 0.35)) { activeStart = nil }
    }

    var allowsSkipping: Bool { mode == .skippable }

    // MARK: Email helpers

    /// School and university addresses: .edu, .edu.xx, .ac.xx.
    static func isSchoolEmail(_ email: String) -> Bool {
        guard let at = email.lastIndex(of: "@") else { return false }
        let domain = email[email.index(after: at)...].lowercased()
        let labels = domain.split(separator: ".")
        guard labels.count >= 2 else { return false }
        if labels.last == "edu" { return true }
        return labels.dropLast().contains("edu") || labels.dropLast().contains("ac")
    }
}

/// Watches the player's stats and opens the gate when its rule says so.
/// Laid over ContentView rather than presented as a sheet: ContentView owns a
/// stack of sheet modifiers and only one presentation can be up at a time, so a
/// second presenter would fight them. An overlay can't collide; if a case is
/// open in a cover, the gate is simply waiting underneath when it closes.
struct AccountGateHost: View {
    @Query private var playerStats: [PlayerStats]
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false

    private var gate: AccountGate { AccountGate.shared }
    private var account: AccountManager { AccountManager.shared }

    private var casesPlayed: Int { playerStats.first?.gamesPlayed ?? 0 }

    /// Everything the decision depends on, so any change re-evaluates it.
    private var decisionKey: String {
        [
            "\(casesPlayed)", "\(hasCompletedOnboarding)", "\(account.isReady)",
            "\(account.isAnonymousAccount)", "\(account.needsProfileDetails)",
            gate.mode.rawValue, "\(gate.minCases)",
        ].joined(separator: "|")
    }

    var body: some View {
        ZStack {
            if let start = gate.activeStart {
                SaveProgressGateView(
                    startStep: start,
                    casesPlayed: casesPlayed,
                    currentStreak: playerStats.first?.currentStreak ?? 0,
                    hasPro: SubscriptionManager.shared.hasProAccess()
                )
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .onAppear(perform: evaluate)
        .onChange(of: decisionKey) { _, _ in evaluate() }
        .task { await gate.refreshConfig() }
    }

    private func evaluate() {
        #if DEBUG
        if DemoPlayer.requested { return }   // screenshots: no sign-in gate
        #endif
        guard gate.activeStart == nil,
              let step = gate.stepToOpen(casesPlayed: casesPlayed,
                                         onboardingDone: hasCompletedOnboarding)
        else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            gate.open(at: step, casesPlayed: casesPlayed)
        }
    }
}
