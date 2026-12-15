//
//  CaseDebrief.swift
//  Rounds
//
//  "Why did I miss that?" / "Why did I get it?": the teaching card under a
//  finished case. Same server function as the web (`case-debrief`), same
//  content: the key clue, a note on each wrong guess (why it was reasonable,
//  what rules it out), high-yield takeaways and a link to the illness script.
//
//  The function explains the player's own saved play, so the card first makes
//  sure that play has reached the server (CasePlayRecorder.flushNow), then asks.
//  Free for everyone, as on the web. The server caps it at 30 a day per player.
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
        case unavailable   // not signed in, save didn't land, or the function failed
    }

    private(set) var state: State = .idle
    private var task: Task<Void, Never>?

    func load(caseID: UUID, entryID: UUID?, won: Bool) {
        guard state == .idle else { return }
        state = .loading
        task = Task { [weak self] in
            await self?.run(caseID: caseID, entryID: entryID, won: won)
        }
    }

    func cancel() { task?.cancel() }

    #if DEBUG
    func showPreview(_ data: CaseDebriefData) { state = .loaded(data) }
    #endif

    private func run(caseID: UUID, entryID: UUID?, won: Bool) async {
        guard AccountManager.shared.isReady else { state = .unavailable; return }

        // The function reads the play from the server; make sure it's there.
        if let entryID, !(await CasePlayRecorder.shared.flushNow(entryID: entryID)) {
            state = .unavailable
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
                state = code == 429 ? .dailyLimit : .unavailable
                AnalyticsManager.shared.track("debrief_failed", properties: [
                    "case_id": caseID.uuidString, "won": won, "status_code": code, "platform": "ios",
                ])
                return
            } catch {
                state = .unavailable
                return
            }
        }
        state = .unavailable
    }
}

// MARK: - Card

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
                container { content(data) }
                    .transition(.opacity)
            case .dailyLimit:
                notice("You've reached today's limit for case debriefs. Come back tomorrow for more.")
            case .unavailable:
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

    private var title: String { won ? "Why did I get it?" : "Why did I miss that?" }

    private func container<Content: View>(@ViewBuilder _ inner: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 28, height: 28)
                        Image(systemName: "stethoscope")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    Text(title)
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

    // MARK: Content

    @ViewBuilder
    private func content(_ data: CaseDebriefData) -> some View {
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
                Button {
                    showingScript = true
                } label: {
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

/// `-debriefPreview` launch argument: shows the card with sample content, so
/// its design can be checked without finishing (and saving) a real case.
struct CaseDebriefPreviewScreen: View {
    var body: some View {
        ScrollView {
            CaseDebriefCard(caseID: UUID(), entryID: nil, won: false,
                            diagnosis: "Pancreatic Cancer", previewData: .sample)
                .padding()
        }
        .background(Color(.systemGray6))
    }
}

#Preview { CaseDebriefPreviewScreen() }
#endif
