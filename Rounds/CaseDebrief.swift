//
//  CaseDebrief.swift
//  Rounds
//
//  "Why did I miss that?" / "Why did I get it?": the teaching card under a
//  finished case. Same server function as the web (`case-debrief`), same
//  content: the key clue, a note on each wrong guess (why it was reasonable,
//  what rules it out), high-yield takeaways and a link to the illness script.
//
//  The function explains the player's own saved play, so the loader first makes
//  sure that play has reached the server (CasePlayRecorder.flushNow), then asks.
//  Free for everyone, as on the web. The server caps it at 30 a day per player.
//
//  Two ways to show it:
//  - CaseDebriefButton, at the end of a game: a one-line row that opens the
//    debrief in a sheet. The game screen swipes up to the next case, so a long
//    card there can't be read without fighting that swipe; the sheet scrolls on
//    its own and closing it puts the player back on the case, swipe intact.
//  - CaseDebriefCard, in Case History: the debrief inline, on a page that
//    scrolls normally.
//  Both start the (slow, AI-written) request as soon as they appear, so it is
//  often ready by the time the player taps. One request per play: the loader
//  keeps its result, so opening the sheet again never asks again.
//

import SwiftUI
import Supabase

// MARK: - Model (the function's JSON, as the web reads it)

struct CaseDebriefData: Decodable, Equatable {
    struct KeyClue: Decodable, Equatable {
        let hintNumber: Int
        let explanation: String
    }
    struct WrongGuess: Decodable, Equatable, Identifiable {
        let guess: String
        let whyReasonable: String
        let whatRulesItOut: String
        let sameAsDiagnosis: Bool?
        var id: String { guess }
    }
    struct FirstTryNote: Decodable, Equatable {
        let whatClinchedIt: String
        let topDifferential: String?
    }

    let keyClue: KeyClue
    let takeaways: [String]
    let librarySlug: String?
    let wrongGuessExplanations: [WrongGuess]?
    let firstTryNote: FirstTryNote?
}

// MARK: - Loader

@MainActor
@Observable
final class CaseDebriefLoader {
    enum State: Equatable {
        case idle
        case loading
        case loaded(CaseDebriefData)
        case dailyLimit
        /// The save didn't land or the function failed: worth another try.
        case failed
        /// Not signed in: there's no debrief to offer, so nothing is shown.
        case unavailable
    }

    private(set) var state: State = .idle
    private var task: Task<Void, Never>?
    private var request: (caseID: UUID, entryID: UUID?, won: Bool)?

    func load(caseID: UUID, entryID: UUID?, won: Bool) {
        request = (caseID, entryID, won)
        guard state == .idle else { return }
        start()
    }

    /// Only after a failure, and only when the player asks.
    func retry() {
        guard state == .failed, request != nil else { return }
        start()
    }

    func cancel() {
        task?.cancel()
        task = nil
        // A cancelled request never finishes; let the next appearance start over.
        if state == .loading { state = .idle }
    }

    #if DEBUG
    func showPreview(_ data: CaseDebriefData) { state = .loaded(data) }
    #endif

    private func start() {
        guard let request else { return }
        state = .loading
        task = Task { [weak self] in
            await self?.run(caseID: request.caseID, entryID: request.entryID, won: request.won)
        }
    }

    private func run(caseID: UUID, entryID: UUID?, won: Bool) async {
        #if DEBUG
        // `-debriefSample`: a canned debrief after a pause (`-debriefFail`: a
        // failure), so the button and sheet can be checked with `-demoPlayer`
        // without signing in or spending an AI call.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-debriefSample") || args.contains("-debriefFail") {
            try? await Task.sleep(for: .seconds(12))
            if Task.isCancelled { return }
            state = args.contains("-debriefFail") ? .failed : .loaded(.sample)
            return
        }
        #endif

        guard AccountManager.shared.isReady else { state = .unavailable; return }

        // The function reads the play from the server; make sure it's there.
        if let entryID, !(await CasePlayRecorder.shared.flushNow(entryID: entryID)) {
            if Task.isCancelled { return }
            state = .failed
            return
        }

        // One retry on 403 ("you have not completed this case"), as the web
        // does, in case the save is still settling.
        for attempt in 0..<2 {
            if Task.isCancelled { return }
            do {
                let data: CaseDebriefData = try await AccountManager.shared.supabase.functions.invoke(
                    "case-debrief",
                    options: .init(body: ["caseId": caseID.uuidString.lowercased()])
                )
                if Task.isCancelled { return }
                state = .loaded(data)
                AnalyticsManager.shared.track("debrief_viewed", properties: [
                    "case_id": caseID.uuidString,
                    "won": won,
                    "has_wrong_guesses": !(data.wrongGuessExplanations ?? []).isEmpty,
                    "has_library_link": data.librarySlug != nil,
                    "platform": "ios",
                ])
                return
            } catch FunctionsError.httpError(let code, _) {
                if code == 403, attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(1500))
                    continue
                }
                if Task.isCancelled { return }
                state = code == 429 ? .dailyLimit : .failed
                AnalyticsManager.shared.track("debrief_failed", properties: [
                    "case_id": caseID.uuidString, "won": won, "status_code": code, "platform": "ios",
                ])
                return
            } catch {
                if Task.isCancelled { return }
                state = .failed
                return
            }
        }
        state = .failed
    }
}

// MARK: - Shared look

private func debriefTitle(won: Bool) -> String { won ? "Why did I get it?" : "Why did I miss that?" }

private struct DebriefIcon: View {
    var size: CGFloat = 28
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: size, height: size)
            Image(systemName: "stethoscope")
                .font(.system(size: size * 0.46, weight: .bold))
                .foregroundStyle(.white)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Button (end of a game)

/// The debrief as a single row under a finished case. It fetches as soon as
/// the case ends, says "Preparing…" until the debrief is in, and opens it in
/// a sheet that scrolls on its own, so the case screen stays short enough for
/// the swipe up to the next case.
struct CaseDebriefButton: View {
    let caseID: UUID
    let entryID: UUID?
    let won: Bool
    let diagnosis: String
    #if DEBUG
    var previewData: CaseDebriefData? = nil
    #endif

    @State private var loader = CaseDebriefLoader()
    @State private var showingSheet = false

    var body: some View {
        Group {
            if loader.state != .unavailable {
                Button(action: open) { row }
                    .buttonStyle(.plain)
                    .accessibilityHint(accessibilityHint)
            }
        }
        .onAppear {
            #if DEBUG
            if let previewData { loader.showPreview(previewData); return }
            #endif
            loader.load(caseID: caseID, entryID: entryID, won: won)
        }
        .onDisappear { loader.cancel() }
        .sheet(isPresented: $showingSheet) {
            CaseDebriefSheet(loader: loader, won: won, diagnosis: diagnosis)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func open() {
        // Tapping a failed row is the retry.
        if loader.state == .failed { loader.retry() }
        AnalyticsManager.shared.track("debrief_opened", properties: [
            "case_id": caseID.uuidString,
            "won": won,
            "ready": isReady,
            "platform": "ios",
        ])
        showingSheet = true
    }

    private var isReady: Bool {
        if case .loaded = loader.state { return true }
        return false
    }

    private var row: some View {
        HStack(spacing: 12) {
            DebriefIcon(size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(debriefTitle(won: won))
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.systemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.easeOut(duration: 0.25), value: loader.state)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        switch loader.state {
        case .idle, .loading: return "Preparing your explanation…"
        case .loaded: return "Tap to see why"
        case .dailyLimit: return "Daily limit reached. Back tomorrow"
        case .failed: return "Couldn't load. Tap to try again"
        case .unavailable: return ""
        }
    }

    @ViewBuilder
    private var accessory: some View {
        switch loader.state {
        case .idle, .loading:
            ProgressView().controlSize(.small)
        case .failed:
            Image(systemName: "arrow.clockwise")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.blue)
        default:
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
    }

    private var accessibilityHint: String {
        loader.state == .failed ? "Tries loading the explanation again" : "Opens the explanation"
    }
}

// MARK: - Sheet

/// The debrief in a sheet: its own scroll, a proper waiting state, and a
/// retry. It shares the button's loader, so it never starts a request of its
/// own, and a debrief that is still being written keeps going if it's closed.
struct CaseDebriefSheet: View {
    let loader: CaseDebriefLoader
    let won: Bool
    let diagnosis: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingScript = false

    var body: some View {
        NavigationStack {
            Group {
                switch loader.state {
                case .loaded(let data):
                    ScrollView {
                        CaseDebriefContent(data: data, diagnosis: diagnosis) { showingScript = true }
                            .padding(.horizontal, 20)
                            .padding(.top, 4)
                            .padding(.bottom, 32)
                    }
                    .transition(.opacity)
                case .idle, .loading:
                    waiting
                case .dailyLimit:
                    message(icon: "clock.badge.exclamationmark",
                            title: "That's today's debriefs",
                            text: "You've reached today's limit for case debriefs. Come back tomorrow for more.")
                case .failed, .unavailable:
                    failed
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: loader.state)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        DebriefIcon(size: 24)
                        Text(debriefTitle(won: won))
                            .font(.system(.headline, design: .rounded).weight(.bold))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showingScript) {
                IllnessScriptDetailView(condition: diagnosis, reason: "debrief")
            }
        }
    }

    private var waiting: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Writing your debrief…")
                .font(.system(.headline, design: .rounded))
            Text("It's looking at the hints and your guesses, which takes a little while. You can close this; it keeps going.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 24)
        .accessibilityElement(children: .combine)
    }

    private var failed: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.bubble")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Couldn't write your debrief")
                .font(.system(.headline, design: .rounded))
            Text("Check your connection and try again.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if loader.state == .failed {
                Button {
                    loader.retry()
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 24)
    }

    private func message(icon: String, title: String, text: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(.headline, design: .rounded))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 24)
    }
}

// MARK: - Card (Case History)

struct CaseDebriefCard: View {
    let caseID: UUID
    let entryID: UUID?
    let won: Bool
    let diagnosis: String
    #if DEBUG
    var previewData: CaseDebriefData? = nil
    #endif

    @State private var loader = CaseDebriefLoader()
    @State private var expanded = true
    @State private var showingScript = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch loader.state {
            case .idle, .loading:
                container { skeleton }
            case .loaded(let data):
                container {
                    CaseDebriefContent(data: data, diagnosis: diagnosis) { showingScript = true }
                }
                .transition(.opacity)
            case .dailyLimit:
                notice("You've reached today's limit for case debriefs. Come back tomorrow for more.")
            case .failed, .unavailable:
                EmptyView()
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: loader.state)
        .onAppear {
            #if DEBUG
            if let previewData { loader.showPreview(previewData); return }
            #endif
            loader.load(caseID: caseID, entryID: entryID, won: won)
        }
        .onDisappear { loader.cancel() }
        .sheet(isPresented: $showingScript) {
            IllnessScriptSheet(condition: diagnosis, reason: "debrief")
        }
    }

    // MARK: Shell

    private func container<Content: View>(@ViewBuilder _ inner: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    DebriefIcon()
                    Text(debriefTitle(won: won))
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Collapses the debrief" : "Expands the debrief")

            if expanded {
                Divider().padding(.horizontal, 14)
                inner()
                    .padding(14)
                    .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06))
        )
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.systemBackground)))
    }

    // MARK: Skeleton

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Writing your debrief…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach([1.0, 0.85, 0.6], id: \.self) { w in
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scaleEffect(x: w, anchor: .leading)
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading debrief")
    }
}

// MARK: - Content (shared by the card and the sheet)

struct CaseDebriefContent: View {
    let data: CaseDebriefData
    let diagnosis: String
    let openScript: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Key clue
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("Key clue · Hint \(data.keyClue.hintNumber)", icon: "lightbulb.fill", tint: .orange)
                Text(data.keyClue.explanation)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // First-try win
            if let note = data.firstTryNote {
                VStack(alignment: .leading, spacing: 4) {
                    (Text("First try! ").bold().foregroundColor(.green) + Text(note.whatClinchedIt))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    if let top = note.topDifferential, !top.isEmpty {
                        Text("Top differential to remember: \(top)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.green.opacity(0.08)))
            }

            // Each wrong guess
            let wrong = data.wrongGuessExplanations ?? []
            if !wrong.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Your guesses", icon: "text.bubble.fill", tint: .indigo)
                    ForEach(wrong) { item in
                        guessRow(item)
                    }
                }
            }

            // Takeaways
            if !data.takeaways.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("High-yield takeaways", icon: "star.fill", tint: .blue)
                    ForEach(Array(data.takeaways.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(Color.blue).frame(width: 5, height: 5)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                            Text(line)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            // Illness script
            if data.librarySlug != nil {
                Button(action: openScript) {
                    HStack(spacing: 8) {
                        Image(systemName: "book.fill")
                        Text("Read the illness script for \(diagnosis)")
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.blue.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func guessRow(_ item: CaseDebriefData.WrongGuess) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.guess)
                .font(.subheadline.weight(.semibold))
            if item.sameAsDiagnosis == true {
                Text("This is essentially the same diagnosis. You were on the right track!")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            } else {
                Text(item.whyReasonable)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                (Text("But: ").bold().foregroundColor(.red) + Text(item.whatRulesItOut).foregroundColor(.secondary))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemBackground)))
    }

    private func sectionLabel(_ text: String, icon: String, tint: Color) -> some View {
        Label(text.uppercased(), systemImage: icon)
            .font(.caption2.weight(.bold))
            .tracking(0.6)
            .foregroundStyle(tint)
    }
}

#if DEBUG
extension CaseDebriefData {
    static let sample = CaseDebriefData(
        keyClue: .init(hintNumber: 3, explanation: "Painless jaundice with a palpable, non-tender gallbladder (Courvoisier sign) points to a malignant obstruction distal to the cystic duct, not stones."),
        takeaways: [
            "Courvoisier sign: painless jaundice + palpable gallbladder suggests pancreatic head cancer.",
            "Trousseau syndrome (migratory thrombophlebitis) is a classic paraneoplastic clue.",
            "CA 19-9 supports the diagnosis and tracks treatment, but is not a screening test.",
        ],
        librarySlug: "pancreatic-cancer",
        wrongGuessExplanations: [
            .init(guess: "Choledocholithiasis", whyReasonable: "Jaundice with a dilated bile duct fits a stone in the common bile duct.", whatRulesItOut: "Stones cause painful, fluctuating jaundice, and the gallbladder is usually scarred and shrunken, not palpable.", sameAsDiagnosis: nil),
            .init(guess: "Cholangiocarcinoma", whyReasonable: "Also a malignant cause of painless obstructive jaundice.", whatRulesItOut: "The weight loss, new-onset diabetes and migratory thrombophlebitis fit a pancreatic primary better.", sameAsDiagnosis: nil),
        ],
        firstTryNote: nil
    )
}

/// `-debriefPreview` launch argument: shows the end-of-game button and the
/// Case History card with sample content, so their design can be checked
/// without finishing (and saving) a real case.
struct CaseDebriefPreviewScreen: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                CaseDebriefButton(caseID: UUID(), entryID: nil, won: false,
                                  diagnosis: "Pancreatic Cancer", previewData: .sample)
                CaseDebriefCard(caseID: UUID(), entryID: nil, won: false,
                                diagnosis: "Pancreatic Cancer", previewData: .sample)
            }
            .padding()
        }
        .background(Color(.systemGray6))
    }
}

#Preview { CaseDebriefPreviewScreen() }
#endif
