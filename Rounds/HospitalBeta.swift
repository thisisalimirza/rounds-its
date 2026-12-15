//
//  HospitalBeta.swift
//  Rounds
//
//  Rounds Hospital on the iPhone, in beta: the web game (getrounds.app/hospital)
//  inside native chrome, with the player's Rounds account handed over.
//
//  Why a web view and not a native port: the hospital's rules run only on the
//  web server (rounds-web `app/hospital/actions.ts`, `lib/hospital/*`), because
//  the full state holds every patient's hidden diagnosis and the browser only
//  ever gets a redacted `ClientHospital`. The game and its 3D clinic change
//  every few days. Showing the same page keeps one copy of the rules and one
//  hospital per player, played on either app. The plan and its later phases
//  are in docs/HOSPITAL_IOS_PLAN.md.
//
//  | What                 | Where                                                     |
//  |----------------------|-----------------------------------------------------------|
//  | On/off               | `app_config.enable_ios_hospital` (off; DEBUG always on)   |
//  | Who can play         | Signed-in players with an email (the web's `canPlayHospital`: anonymous accounts are refused there) |
//  | Sign-in handover     | `GET /api/hospital/app-session` with `Authorization: Bearer <access token>`: the server checks it, gives this web view its own web session and redirects to `/hospital`. rounds-web `app/api/hospital/app-session/route.ts` (roundsapp-landing PR #374). Call it on www: see `origin` |
//  | Cookies              | Their own website data store, so they never mix with anything else and can be wiped |
//  | Entry point          | Game Modes (`GameModesView`), card shown only while the switch is on |
//

import SwiftUI
import WebKit
import Supabase

// MARK: - Switch and addresses

enum HospitalBeta {
    /// `app_config.enable_ios_hospital`, off by default (PLATFORM_CONTRACT rule 4).
    /// DEBUG builds always show it.
    static var isEnabled: Bool {
        #if DEBUG
        return true
        #else
        return ServerConfig.shared.bool("enable_ios_hospital", default: false)
        #endif
    }

    /// The www host, not the bare domain: getrounds.app answers with a 307 to
    /// www, and WebKit does not carry the hand-over's `Authorization` header
    /// across that redirect, so the server saw no token and refused every
    /// player (401 → "isn't open to your account"). Calling www directly means
    /// there is no redirect for the token to fall off.
    static let origin = URL(string: "https://www.getrounds.app")!
    static let gamePath = "/hospital"
    static let handoffPath = "/api/hospital/app-session"

    /// The hospital's own cookie jar (WKWebsiteDataStore, iOS 17+). A fixed id
    /// keeps the web session between visits; `forget()` wipes it.
    static let dataStoreID = UUID(uuidString: "6F1C2B7E-3A55-4C8E-9E0A-5B1D2C3E4F70")!

    /// Wipes the hospital's web session and cache. Call after the player signs
    /// out, while no hospital web view is open.
    static func forget() async {
        try? await WKWebsiteDataStore.remove(forIdentifier: dataStoreID)
    }

    /// Where the web view starts. DEBUG builds can show the web repo's local
    /// preview harness (`npm run dev`, then `/e2e/hospital?screen=…`): a canned
    /// hospital with no account and no writes, for working on the shell.
    enum Source: String, CaseIterable, Identifiable {
        case live
        case localPreview

        var id: String { rawValue }
        var label: String {
            switch self {
            case .live: return "Live (getrounds.app)"
            case .localPreview: return "Local preview harness"
            }
        }
    }

    #if DEBUG
    static let localOrigin = URL(string: "http://localhost:3000")!
    static let sourceKey = "hospitalBeta.debugSource"
    static let previewScreenKey = "hospitalBeta.debugPreviewScreen"
    /// Screens the harness knows (rounds-web `app/e2e/hospital/page.tsx`).
    static let previewScreens = ["clinic", "chart", "mm", "peer", "payment", "paper", "city", "onboarding", "first"]
    #endif

    static var source: Source {
        #if DEBUG
        return Source(rawValue: UserDefaults.standard.string(forKey: sourceKey) ?? "") ?? .live
        #else
        return .live
        #endif
    }
}

// MARK: - Where a navigation may go

/// One rule for every page the web view tries to open. The game stays inside
/// `/hospital`; "Exit to Rounds" (`/app`) closes the screen; a bounce to the
/// sign-in page means the handover failed; anything else opens in Safari.
enum HospitalRoute: Equatable {
    case allow
    case exit
    case signedOut
    case external(URL)

    static func decide(_ url: URL, isMainFrame: Bool, ownHosts: Set<String>) -> HospitalRoute {
        guard isMainFrame else { return .allow }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            // about:blank, blob: and data: are the page's own.
            return ["about", "blob", "data"].contains(url.scheme?.lowercased() ?? "") ? .allow : .external(url)
        }
        guard let host = url.host?.lowercased(), ownHosts.contains(host) else { return .external(url) }
        return decidePath(url.path, url: url)
    }

    private static func decidePath(_ path: String, url: URL) -> HospitalRoute {
        if path == HospitalBeta.gamePath || path.hasPrefix(HospitalBeta.gamePath + "/") { return .allow }
        if path == HospitalBeta.handoffPath { return .allow }
        if path.hasPrefix("/e2e/hospital") { return .allow }
        if path == "/" || path == "/app" || path.hasPrefix("/app/") { return .exit }
        if path.hasPrefix("/signin") { return .signedOut }
        return .external(url)
    }
}

// MARK: - The web view and its state

@Observable
final class HospitalWebModel: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Phase: Equatable {
        /// Waiting for the player to read the beta note.
        case intro
        /// Anonymous account: the web game needs an email account.
        case needsAccount
        case loading
        case playing
        /// The server does not have the iPhone handover yet (404).
        case notReady
        case failed(String)
    }

    var phase: Phase
    let webView: WKWebView
    /// Set by the view: closes the full-screen cover.
    var onExit: () -> Void = {}

    private let ownHosts: Set<String>

    init(introSeen: Bool) {
        var hosts: Set<String> = ["getrounds.app", "www.getrounds.app"]
        #if DEBUG
        hosts.formUnion(["localhost", "127.0.0.1"])
        #endif
        self.ownHosts = hosts
        self.phase = introSeen ? .loading : .intro
        self.webView = WKWebView(frame: .zero, configuration: Self.configuration())
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        #if DEBUG
        webView.isInspectable = true
        #endif
    }

    private static func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: HospitalBeta.dataStoreID)
        // Keeps Safari's "Mobile/…" token and adds ours, so the web can tell it is
        // inside the app (PostHog segments, a later embedded mode).
        config.applicationNameForUserAgent = "Mobile/15E148 RoundsiOS/\(ServerConfig.appVersion)"
        config.allowsInlineMediaPlayback = true
        // The game's music starts on a tap, never by itself.
        config.mediaTypesRequiringUserActionForPlayback = .all
        return config
    }

    // MARK: Starting

    func start() async {
        // Read each time, so the DEBUG source picker applies on Reload.
        switch HospitalBeta.source {
        case .live:
            await startLive()
        case .localPreview:
            startLocalPreview()
        }
    }

    private func startLive() async {
        // The web refuses anonymous sessions (`canPlayHospital`), so ask first.
        guard !AccountManager.shared.isAnonymousAccount else {
            phase = .needsAccount
            return
        }
        phase = .loading
        do {
            // A freshly issued token: the server refuses ones older than five
            // minutes, so an old leaked token can't become a web session.
            let token = try await AccountManager.shared.supabase.auth.refreshSession().accessToken
            webView.load(Self.handoffRequest(accessToken: token))
        } catch {
            phase = .failed("Couldn't reach your Rounds account. Check your connection and try again.")
        }
    }

    /// The access token goes in a header, never the address, so it stays out of
    /// history, logs and referrers. The server answers with a redirect to the game.
    static func handoffRequest(accessToken: String) -> URLRequest {
        var components = URLComponents(url: HospitalBeta.origin.appendingPathComponent(HospitalBeta.handoffPath), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "next", value: HospitalBeta.gamePath)]
        var request = URLRequest(url: components?.url ?? HospitalBeta.origin)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    private func startLocalPreview() {
        #if DEBUG
        let screen = UserDefaults.standard.string(forKey: HospitalBeta.previewScreenKey) ?? "clinic"
        var components = URLComponents(url: HospitalBeta.localOrigin.appendingPathComponent("/e2e/hospital"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "screen", value: screen)]
        if let url = components?.url {
            phase = .loading
            webView.load(URLRequest(url: url))
        }
        #endif
    }

    func reload() async {
        if webView.url == nil || phase != .playing {
            await start()
        } else {
            phase = .loading
            webView.reload()
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        switch HospitalRoute.decide(url, isMainFrame: isMainFrame, ownHosts: ownHosts) {
        case .allow:
            decisionHandler(.allow)
        case .exit:
            decisionHandler(.cancel)
            onExit()
        case .signedOut:
            decisionHandler(.cancel)
            phase = .failed("Your hospital couldn't sign you in. Try again, or sign in on getrounds.app.")
        case .external(let external):
            decisionHandler(.cancel)
            UIApplication.shared.open(external)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        guard navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse else {
            return decisionHandler(.allow)
        }
        if http.statusCode == 404, http.url?.path == HospitalBeta.handoffPath {
            decisionHandler(.cancel)
            phase = .notReady
            return
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            decisionHandler(.cancel)
            phase = .failed("Rounds Hospital isn't open to your account right now.")
            return
        }
        if http.statusCode >= 500 {
            decisionHandler(.cancel)
            phase = .failed("Rounds Hospital is having trouble. Try again in a moment.")
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if phase == .loading { phase = .playing }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    private func fail(_ error: Error) {
        // A cancelled load (ours, from the policy above) is not a failure.
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return } // frame load interrupted by our policy
        guard phase == .loading || phase == .playing else { return }
        phase = .failed("Couldn't open Rounds Hospital. Check your connection and try again.")
    }

    /// The web content process died (memory pressure from the 3D scene): reload
    /// rather than leave a blank screen.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { await reload() }
    }

    // MARK: WKUIDelegate

    /// `target="_blank"` links: same rule, never a second web view.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { UIApplication.shared.open(url) }
        return nil
    }
}

private struct HospitalWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - The screen

struct HospitalBetaView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("hospitalBeta.introSeen") private var introSeen = false
    @State private var model: HospitalWebModel
    @State private var showingSignIn = false

    init() {
        let seen = UserDefaults.standard.bool(forKey: "hospitalBeta.introSeen")
        _model = State(initialValue: HospitalWebModel(introSeen: seen))
    }

    var body: some View {
        VStack(spacing: 0) {
            HospitalTopBar(onClose: { dismiss() }, onReload: { Task { await model.reload() } })
            ZStack {
                Color(red: 0.95, green: 0.95, blue: 0.99).ignoresSafeArea(edges: .bottom)
                HospitalWebView(webView: model.webView)
                    .ignoresSafeArea(edges: .bottom)
                    .opacity(model.phase == .playing || model.phase == .loading ? 1 : 0)
                overlay
            }
        }
        .background(Color(.systemBackground))
        .task {
            model.onExit = { dismiss() }
            if model.phase != .intro { await model.start() }
        }
        .sheet(isPresented: $showingSignIn, onDismiss: {
            Task { await model.start() }
        }) {
            SecureAccountPromptView(reason: .generic)
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .intro:
            HospitalIntroCard {
                introSeen = true
                Task { await model.start() }
            }
        case .needsAccount:
            HospitalMessage(
                icon: "person.crop.circle.badge.checkmark",
                title: "Rounds Hospital needs an account",
                message: "Your hospital lives on your Rounds account, so you can run it from this phone or from getrounds.app. Sign in or make a free account with your email to open your clinic.",
                button: "Sign in or create account"
            ) { showingSignIn = true }
        case .loading:
            HospitalLoading()
        case .playing:
            EmptyView()
        case .notReady:
            HospitalMessage(
                icon: "wrench.and.screwdriver",
                title: "Almost ready",
                message: "Rounds Hospital on iPhone is still being set up. For now you can play it at getrounds.app/hospital.",
                button: "Try again"
            ) { Task { await model.start() } }
        case .failed(let message):
            HospitalMessage(icon: "wifi.exclamationmark", title: "Couldn't open your hospital", message: message, button: "Try again") {
                Task { await model.start() }
            }
        }
    }
}

// MARK: - Pieces

private struct HospitalTopBar: View {
    let onClose: () -> Void
    let onReload: () -> Void
    #if DEBUG
    @AppStorage(HospitalBeta.sourceKey) private var debugSource = HospitalBeta.Source.live.rawValue
    @AppStorage(HospitalBeta.previewScreenKey) private var debugScreen = "clinic"
    #endif

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color(.secondarySystemFill)))
            }
            .accessibilityLabel("Close Rounds Hospital")

            HStack(spacing: 8) {
                Text("Rounds Hospital")
                    .font(.system(.headline, design: .rounded).weight(.bold))
                BetaPill()
            }
            .accessibilityElement(children: .combine)

            Spacer()

            Menu {
                Button("Reload", systemImage: "arrow.clockwise", action: onReload)
                Link(destination: HospitalBeta.origin.appendingPathComponent(HospitalBeta.gamePath)) {
                    Label("Open on the web", systemImage: "safari")
                }
                #if DEBUG
                Section("Debug") {
                    Picker("Source", selection: $debugSource) {
                        ForEach(HospitalBeta.Source.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Preview screen", selection: $debugScreen) {
                        ForEach(HospitalBeta.previewScreens, id: \.self) { Text($0).tag($0) }
                    }
                }
                #endif
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color(.secondarySystemFill)))
            }
            .accessibilityLabel("More")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct BetaPill: View {
    var body: some View {
        Text("BETA")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .kerning(0.6)
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(LinearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing)))
            .accessibilityLabel("Beta")
    }
}

private struct HospitalIntroCard: View {
    let onStart: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 88, height: 88)
                    Image(systemName: "cross.case.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.top, 28)

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Rounds Hospital").font(.system(.title, design: .rounded).weight(.bold))
                        BetaPill()
                    }
                    Text("Run your own hospital. Work patients up, treat them, code the diagnosis and send them home well. Every decision plays out overnight.")
                        .font(.system(.body, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 14) {
                    IntroLine(icon: "flask", text: "It's a beta. Things will change, and some may break.")
                    IntroLine(icon: "arrow.triangle.2.circlepath", text: "One hospital per account: the same clinic you run on getrounds.app.")
                    IntroLine(icon: "ladybug", text: "Spot something wrong? The game's menu has Report a problem.")
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemBackground)))

                GatePrimaryButton(title: "Open my hospital", busyTitle: "Opening…", isBusy: false, isEnabled: true, action: onStart)
            }
            .padding(24)
        }
        .background(Color(.systemBackground))
    }
}

private struct IntroLine: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.purple)
                .frame(width: 22)
            Text(text).font(.system(.subheadline, design: .rounded))
        }
    }
}

private struct HospitalMessage: View {
    let icon: String
    let title: String
    let message: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(title)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            GatePrimaryButton(title: button, busyTitle: button, isBusy: false, isEnabled: true, action: action)
                .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

private struct HospitalLoading: View {
    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Opening your hospital…")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }
}

#Preview {
    HospitalBetaView()
}
