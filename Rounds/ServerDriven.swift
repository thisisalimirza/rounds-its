//
//  ServerDriven.swift
//  Rounds
//
//  Everything the web's admin can change without an App Store update:
//  feature switches and settings (`public.app_config`) and player
//  announcements (`get_ios_announcement`). The web reads the same rows; the
//  contract is rounds-web/docs/server-driven.md.
//
//  Rule for new features: give them an `enable_*` key in app_config and read
//  it through `ServerConfig.shared`, never a hard-coded flag. Then a feature
//  can ship dark, be switched on for both apps at once, and be switched off
//  again if something goes wrong.
//

import Foundation
import Observation
import SwiftUI
import Supabase

// MARK: - Settings (app_config)

@Observable
@MainActor
final class ServerConfig {
    static let shared = ServerConfig()

    private(set) var values: [String: AnyJSON] = [:]
    private static let cacheKey = "serverConfig.values.v1"

    private init() {
        // Last values seen, so a launch with no network still honours the
        // switches instead of snapping back to compiled defaults.
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode([String: AnyJSON].self, from: data) {
            values = cached
        }
    }

    private struct Row: Decodable {
        let key: String
        let value: AnyJSON
    }

    /// Reads every row. One small request; safe at launch and on foreground.
    /// `app_config.ios_icloud_sync` (default on). iCloud is a backup of this
    /// phone's copy only; every number comes from Supabase. It stays on while
    /// players without an email account rely on it to move to a new phone.
    /// Turning it off stops syncing at the next launch; data on the phone stays.
    nonisolated static let iCloudSyncKey = "serverConfig.icloudSync"
    nonisolated static var iCloudSyncEnabled: Bool {
        UserDefaults.standard.object(forKey: iCloudSyncKey) as? Bool ?? true
    }

    func refresh() async {
        do {
            let rows: [Row] = try await AccountManager.shared.supabase
                .from("app_config")
                .select("key,value")
                .execute()
                .value
            var fresh: [String: AnyJSON] = [:]
            for row in rows { fresh[row.key] = row.value }
            values = fresh
            if let data = try? JSONEncoder().encode(fresh) {
                UserDefaults.standard.set(data, forKey: Self.cacheKey)
            }
            // Read before SwiftData starts, so it lives in its own key and
            // takes effect at the next launch.
            UserDefaults.standard.set(bool("ios_icloud_sync", default: true), forKey: Self.iCloudSyncKey)
        } catch {
            print("⚠️ app_config refresh failed: \(error.localizedDescription)")
        }
    }

    // MARK: Typed reads

    func bool(_ key: String, default fallback: Bool) -> Bool {
        if case let .bool(v)? = values[key] { return v }
        return fallback
    }

    func string(_ key: String) -> String? {
        if case let .string(v)? = values[key], !v.isEmpty { return v }
        return nil
    }

    /// `{"ios": "1.6", "android": null}`-shaped keys.
    func iosString(_ key: String) -> String? {
        if case let .object(obj)? = values[key], case let .string(v)? = obj["ios"], !v.isEmpty { return v }
        return nil
    }

    // MARK: Named switches (names are the shared contract; see the doc)

    var maintenanceMode: Bool { bool("maintenance_mode", default: false) }
    var maintenanceMessage: String {
        string("maintenance_message") ?? "Rounds is down for a short update. Your cases are safe on this phone."
    }
    /// App Store purchases. Default on: a missing row must never hide Pro.
    var purchasesEnabled: Bool { bool("ios_purchases_enabled", default: true) }
    /// The admin "paywall" switch, the same row the web's `shouldGateFeature`
    /// reads (`lib/pro/gate.ts`). Off: every Pro gate opens for everyone, on
    /// both apps at once. A missing or non-boolean row keeps the gates as they
    /// are (the web falls back to its env flag there, which is on in
    /// production), so a bad config read never takes Pro away from anyone and
    /// never changes what free players see.
    var paywallEnabled: Bool { bool("paywall_enabled", default: true) }
    var minimumVersion: String? { iosString("min_supported_version") }
    /// The admin "pause sign-ups" switch, shared with the web's sign-in route
    /// (`app/api/auth/otp/request`). While on, email codes go only to existing
    /// accounts. Default off: a missing row must never lock new players out.
    var signupsPaused: Bool { bool("signups_paused", default: false) }
    var recommendedVersion: String? { iosString("recommended_version") }

    /// Rapid Fire. Default off until the server switch is on, which keeps the
    /// web and iPhone launch in step. DEBUG builds always show it.
    var rapidFireEnabled: Bool {
        #if DEBUG
        return true
        #else
        return bool("enable_rapid_fire", default: false)
        #endif
    }

    /// What's New from the web admin (`changelog_entries`) instead of the
    /// notes compiled into the app. Default off. DEBUG builds can force it
    /// with the `-remoteWhatsNewOn` launch argument.
    var remoteWhatsNewEnabled: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-remoteWhatsNewOn") { return true }
        #endif
        return bool("enable_ios_remote_whats_new", default: false)
    }

    // MARK: Versions

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Numeric dotted compare: "1.10" > "1.9".
    static func isVersion(_ a: String, olderThan b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    var updateRequired: Bool {
        guard let min = minimumVersion else { return false }
        return Self.isVersion(Self.appVersion, olderThan: min)
    }

    var updateRecommended: Bool {
        guard let rec = recommendedVersion else { return false }
        return Self.isVersion(Self.appVersion, olderThan: rec)
    }
}

// MARK: - Announcements

@Observable
@MainActor
final class AnnouncementCenter {
    static let shared = AnnouncementCenter()

    struct Announcement: Decodable, Identifiable, Equatable {
        let id: UUID
        let message: String
        let button_label: String?
        let button_url: String?
        let ends_at: Date?
        let ios_form: String

        var isPopup: Bool { ios_form == "popup" }
        var title: String { message.components(separatedBy: "\n").first ?? message }
        var body: String? {
            let parts = message.components(separatedBy: "\n")
            guard parts.count > 1 else { return nil }
            let rest = parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? nil : rest
        }
    }

    private(set) var bar: Announcement?
    private(set) var popup: Announcement?

    /// Dismissals remembered on the device too, so a dismissed message stays
    /// gone even before the server has the event.
    private static let dismissedKey = "announcements.dismissed.v1"
    private var dismissed: Set<String> = Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? [])
    private var viewed: Set<UUID> = []

    func refresh() async {
        do {
            // The version lets the admin aim a message at some app versions
            // (an "update the app" note for old ones, say). 1.6 sent none;
            // the server reads a missing version as 1.6.
            let rows: [Announcement] = try await AccountManager.shared.supabase
                .rpc("get_ios_announcement", params: ["p_app_version": ServerConfig.appVersion])
                .execute()
                .value
            let live = rows.filter { !dismissed.contains($0.id.uuidString) && ($0.ends_at ?? .distantFuture) > Date() }
            bar = live.first { !$0.isPopup }
            popup = live.first { $0.isPopup }
        } catch {
            print("⚠️ announcements refresh failed: \(error.localizedDescription)")
        }
    }

    func markViewed(_ a: Announcement) {
        guard !viewed.contains(a.id) else { return }
        viewed.insert(a.id)
        record(a, event: "view")
        // The server hides a pop-up once it's been seen; mirror that locally.
        if a.isPopup { remember(a) }
    }

    func tap(_ a: Announcement) {
        record(a, event: "click")
        if let raw = a.button_url, let url = URL(string: raw) {
            UIApplication.shared.open(url)
        }
        dismiss(a, sendEvent: false)
    }

    func dismiss(_ a: Announcement, sendEvent: Bool = true) {
        if sendEvent { record(a, event: "dismiss") }
        remember(a)
        if bar?.id == a.id { bar = nil }
        if popup?.id == a.id { popup = nil }
    }

    private func remember(_ a: Announcement) {
        dismissed.insert(a.id.uuidString)
        UserDefaults.standard.set(Array(dismissed), forKey: Self.dismissedKey)
    }

    private struct EventRow: Encodable, Sendable {
        let announcement_id: String
        let event: String
        let platform: String
    }

    /// `player_announcement_events`: the server fills in user_id itself.
    private func record(_ a: Announcement, event: String) {
        guard AccountManager.shared.isReady else { return }
        let row = EventRow(announcement_id: a.id.uuidString, event: event, platform: "ios")
        Task {
            do {
                try await AccountManager.shared.supabase
                    .from("player_announcement_events")
                    .insert(row, returning: .minimal)
                    .execute()
            } catch {
                print("⚠️ announcement event failed: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Views

/// Top-of-home bar for an `ios_bar` announcement.
struct AnnouncementBar: View {
    let announcement: AnnouncementCenter.Announcement

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "megaphone.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(announcement.title)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(.white)
                if let body = announcement.body {
                    Text(body).font(.caption).foregroundStyle(.white.opacity(0.85))
                }
                if let label = announcement.button_label, announcement.button_url != nil {
                    Button(label) { AnnouncementCenter.shared.tap(announcement) }
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(.white.opacity(0.22)))
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(.snappy) { AnnouncementCenter.shared.dismiss(announcement) }
            } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.8))
                    .padding(6)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
        )
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .onAppear { AnnouncementCenter.shared.markViewed(announcement) }
    }
}

/// Card for an `ios_popup` announcement, shown once.
struct AnnouncementPopup: View {
    let announcement: AnnouncementCenter.Announcement

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 64, height: 64)
                Image(systemName: "sparkles").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white)
            }
            VStack(spacing: 8) {
                Text(announcement.title)
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .multilineTextAlignment(.center)
                if let body = announcement.body {
                    Text(body).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            if let label = announcement.button_label, announcement.button_url != nil {
                GatePrimaryButton(title: label, busyTitle: label, isBusy: false, isEnabled: true) {
                    AnnouncementCenter.shared.tap(announcement)
                }
            }
            Button(announcement.button_url == nil ? "Got it" : "Not now") {
                AnnouncementCenter.shared.dismiss(announcement)
            }
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .foregroundStyle(.secondary)
        }
        .padding(24)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .onAppear { AnnouncementCenter.shared.markViewed(announcement) }
    }
}

/// Full-screen hold for maintenance mode or an app version below the floor.
/// Both are set by Rounds staff on the server; both are off by default.
struct ServerHoldView: View {
    let config = ServerConfig.shared

    var body: some View {
        if config.maintenanceMode {
            hold(icon: "wrench.and.screwdriver.fill",
                 title: "Back in a moment",
                 message: config.maintenanceMessage,
                 button: nil)
        } else if config.updateRequired {
            hold(icon: "arrow.down.app.fill",
                 title: "Time to update",
                 message: "This version of Rounds is out of date. Update to keep playing; your progress is saved.",
                 button: ("Update Rounds", AppLinks.appStoreURL))
        }
    }

    private func hold(icon: String, title: String, message: String, button: (String, String)?) -> some View {
        ZStack {
            GateBackground()
            VStack(spacing: 20) {
                Image(systemName: icon)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(title).font(.system(.title, design: .rounded).weight(.bold))
                Text(message).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let (label, link) = button, let url = URL(string: link) {
                    GatePrimaryButton(title: label, busyTitle: label, isBusy: false, isEnabled: true) {
                        UIApplication.shared.open(url)
                    }
                    .padding(.top, 8)
                }
            }
            .padding(32)
        }
        .transition(.opacity)
    }
}

/// Soft prompt for `recommended_version`. Closable; returns for the next one.
struct UpdateAvailableBar: View {
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
            Text("A new version of Rounds is ready")
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Button("Update") {
                if let url = URL(string: AppLinks.appStoreURL) { UIApplication.shared.open(url) }
            }
            .font(.system(size: 13, weight: .bold))
            Button(action: onClose) {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.blue.opacity(0.1)))
        .padding(.horizontal, 20)
    }
}
