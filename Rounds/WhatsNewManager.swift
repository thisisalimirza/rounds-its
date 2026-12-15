//
//  WhatsNewManager.swift
//  Rounds
//
//  Drives the "What's New" splash. Version-keyed: it auto-shows once, the
//  next time the user opens the app after an update, and never nags again.
//
//  With `app_config.enable_ios_remote_whats_new` on, the notes come from the
//  web admin (Admin → What's New, `changelog_entries`; see
//  RemoteChangelog.swift), then the last server copy on disk. The compiled
//  `AppChangelog` below is the fallback for the switch being off, for no
//  network and no copy yet, and for a server that has no notes yet for a
//  version as new as this app's.
//

import Foundation
import Combine

// MARK: - What's New Data Models

nonisolated struct WhatsNewData: Codable, Sendable {
    let version: String
    let lastUpdated: String
    let showToVersionsBelow: String
    let title: String
    let features: [WhatsNewFeature]
    let footer: String?
    let dismissButtonText: String?
}

nonisolated struct WhatsNewFeature: Codable, Identifiable, Sendable {
    var id: String { title }
    let icon: String
    let title: String
    let description: String
}

// MARK: - App Changelog (the single source of truth)
//
// ▶︎ TO ADD A "WHAT'S NEW" FOR A RELEASE (once the server switch is on, write
//   it in the web admin instead; these compiled notes are only the fallback):
//   1. Bump the app version in Xcode (nice to keep in sync, but not required).
//   2. Add ONE `AppRelease` to the top of `releases` with a version string
//      higher than the previous entry.
// That's it — it shows automatically on next launch for existing users, and is
// skipped for brand-new installs (they get onboarding instead).

struct AppRelease {
    let version: String
    let title: String
    let features: [WhatsNewFeature]
    var footer: String? = "Thanks for using Rounds!"

    func asWhatsNewData() -> WhatsNewData {
        WhatsNewData(
            version: version,
            lastUpdated: "",
            showToVersionsBelow: version,
            title: title,
            features: features,
            footer: footer,
            dismissButtonText: "Let's Go!"
        )
    }
}

enum AppChangelog {
    /// Newest release first.
    static let releases: [AppRelease] = [
        // Same list as the 1.6 entry in Content/roadmap.json (What's Coming).
        AppRelease(
            version: "1.6",
            title: "What's New in Rounds",
            features: [
                WhatsNewFeature(
                    icon: "dumbbell.fill",
                    title: "Training Ground",
                    description: "Spaced review of the cases you missed, scheduled for you, with your patterns and a library of past cases in one place."
                ),
                WhatsNewFeature(
                    icon: "list.clipboard.fill",
                    title: "Question Banks",
                    description: "Shelf Prep for six clerkships, plus Step 1 Prep. Tutor or timed blocks, with an explanation for every choice."
                ),
                WhatsNewFeature(
                    icon: "waveform.path.ecg",
                    title: "Rounds Rx",
                    description: "Your reasoning profile: the habits behind your misses, and the one to train next."
                ),
                WhatsNewFeature(
                    icon: "bolt.fill",
                    title: "Rapid Fire on iPhone",
                    description: "As many diagnoses as you can in 60 seconds, ranked against every player."
                ),
                WhatsNewFeature(
                    icon: "chart.line.uptrend.xyaxis",
                    title: "Exam tracking",
                    description: "Set your exam date and a daily goal, log practice scores, and see how close you are."
                ),
                WhatsNewFeature(
                    icon: "checklist",
                    title: "Your class, on your phone",
                    description: "Cases your school assigns show up on the Play tab, and leaderboards for today and this week by school and year."
                ),
                WhatsNewFeature(
                    icon: "megaphone.fill",
                    title: "News from the team",
                    description: "Announcements and fixes can now reach you without waiting for an App Store update."
                ),
                WhatsNewFeature(
                    icon: "arrow.clockwise.circle.fill",
                    title: "Restore Purchases",
                    description: "New phone? Restore Pro from Account in one tap."
                )
            ]
        ),
        AppRelease(
            version: "1.4.0",
            title: "What's New in Rounds",
            features: [
                WhatsNewFeature(
                    icon: "books.vertical.fill",
                    title: "Illness Scripts Library",
                    description: "A growing reference of high-yield illness scripts — who gets it, the workup, the pathophys, treatment, and the pivot points that tell lookalikes apart. Free for conditions you've missed."
                ),
                WhatsNewFeature(
                    icon: "stethoscope",
                    title: "Differential Builder",
                    description: "Type what you found on a patient and get a structured differential — the findings that support each diagnosis and the next steps to confirm it. Five free builds, then Pro."
                ),
                WhatsNewFeature(
                    icon: "brain.head.profile",
                    title: "Weak Spots & Study Plan",
                    description: "Everything you miss across cases and challenges is tracked into your Weak Spots — and Pro turns it into a personalized study plan for exactly what to review."
                ),
                WhatsNewFeature(
                    icon: "icloud.and.arrow.up.fill",
                    title: "Cross-Device Sync",
                    description: "Sign in with Apple or email so your Pro access and progress follow you to a new phone, iPad, or the web."
                ),
                WhatsNewFeature(
                    icon: "bubble.left.and.bubble.right.fill",
                    title: "Feedback & Ideas Board",
                    description: "Share feedback in-app and vote on what we build next — our roadmap is driven by what you want."
                )
            ]
        )
    ]

    static var latest: AppRelease? {
        releases.max(by: { WhatsNewManager.compareVersions($0.version, isLessThan: $1.version) })
    }
}

// MARK: - What's New Manager

@MainActor
final class WhatsNewManager: ObservableObject {
    static let shared = WhatsNewManager()

    private let lastSeenVersionKey = "whatsNew_lastSeenVersion"

    @Published var whatsNewData: WhatsNewData?
    @Published var shouldShowWhatsNew = false

    private init() {}

    // MARK: - Public API

    /// Call on app launch. Decides whether the newest release should be shown.
    ///
    /// Switch on: the web admin's notes (server, then disk copy), unless the
    /// notes compiled into this app are for a newer version (the server has
    /// not caught up with this release yet). Switch off: compiled only, no
    /// network.
    func checkForWhatsNew() async {
        let lastSeen = UserDefaults.standard.string(forKey: lastSeenVersionKey)
        let compiled = AppChangelog.latest?.asWhatsNewData()
        var remote: WhatsNewData?
        if ServerConfig.shared.remoteWhatsNewEnabled {
            remote = await RemoteChangelog.shared.latest(appVersion: ServerConfig.appVersion, since: lastSeen)
        }
        whatsNewData = Self.pick(remote: remote, compiled: compiled)
        guard let version = whatsNewData?.version else { return }

        // Brand-new install: don't interrupt onboarding — silently record the
        // newest version so What's New only appears after a real update.
        guard let lastSeen else {
            UserDefaults.standard.set(version, forKey: lastSeenVersionKey)
            return
        }

        if Self.compareVersions(lastSeen, isLessThan: version) {
            shouldShowWhatsNew = true
        }
    }

    /// Mark the current release as seen (call when the sheet is dismissed).
    func markAsSeen() {
        let version = whatsNewData?.version ?? AppChangelog.latest?.version
        if let version {
            UserDefaults.standard.set(version, forKey: lastSeenVersionKey)
        }
        shouldShowWhatsNew = false
    }

    /// Force show (Settings → "What's New").
    func forceShow() {
        if whatsNewData == nil {
            whatsNewData = AppChangelog.latest?.asWhatsNewData()
        }
        if whatsNewData != nil {
            shouldShowWhatsNew = true
        }
    }

    /// Reset seen status (debug).
    func resetSeenStatus() {
        UserDefaults.standard.removeObject(forKey: lastSeenVersionKey)
    }

    /// The server's notes unless the compiled ones are for a newer version.
    nonisolated static func pick(remote: WhatsNewData?, compiled: WhatsNewData?) -> WhatsNewData? {
        guard let remote else { return compiled }
        guard let compiled else { return remote }
        return compareVersions(remote.version, isLessThan: compiled.version) ? compiled : remote
    }

    // MARK: - Version compare

    /// True when `v1` is strictly older than `v2` (dot-separated numeric).
    /// This is a pure function with no actor-isolated state, so it can be
    /// called from any context (e.g. AppChangelog.latest).
    nonisolated static func compareVersions(_ v1: String, isLessThan v2: String) -> Bool {
        let a = v1.split(separator: ".").compactMap { Int($0) }
        let b = v2.split(separator: ".").compactMap { Int($0) }
        let n = max(a.count, b.count)
        for i in 0..<n {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x < y { return true }
            if x > y { return false }
        }
        return false
    }
}
