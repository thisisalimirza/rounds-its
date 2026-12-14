//
//  DDxChallengeView.swift
//  Rounds
//
//  "Differential Challenge": read the case, pick your differential, get
//  scored. Three screens, in Rapid Fire's style: Ready, the case (picking,
//  then that round's results), and a session summary. All rules live in
//  DDxChallengeGame.swift; this file only draws them and saves each round.
//

import SwiftUI
import SwiftData
import Supabase
import UIKit

fileprivate enum DDxChallengePhase: Equatable {
    case ready, playing, done
}

/// One scored round in this sitting, for the header dots and the summary.
fileprivate struct DDxChallengeRoundRecord: Identifiable {
    let id: UUID
    let complaint: String
    let points: Int
    let tier: DDxChallengeTier
}

struct DDxChallengeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var game = DDxChallengeGame()
    @State private var phase: DDxChallengePhase
    @State private var records: [DDxChallengeRoundRecord] = []
    @State private var showConfetti = false
    @State private var confirmingLeave = false
    /// play_events for the round on screen (rounds-web DifferentialPlay.tsx).
    @State private var attempt: PlayAttempt?

    init() {
        _phase = State(initialValue: .ready)
    }

    /// Previews only: open straight onto a screen.
    fileprivate init(previewPhase: DDxChallengePhase) {
        _phase = State(initialValue: previewPhase)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GateBackground()

                switch phase {
                case .ready:
                    DDxReadyScreen(isScheduledPuzzle: game.round.puzzleID != nil, onStart: start)
                        .transition(.opacity)
                case .playing:
                    DDxPlayScreen(game: game, records: records,
                                  onToggle: toggle, onSubmit: submit, onNext: next,
                                  onDone: { phase = .done })
                        .transition(.opacity)
                case .done:
                    DDxSummaryScreen(records: records, total: game.totalScore,
                                     onKeepGoing: keepGoing, onClose: { dismiss() })
                        .transition(.opacity)
                }

                ConfettiView(isActive: $showConfetti)
                    .allowsHitTesting(false)
            }
            .animation(.easeInOut(duration: 0.25), value: phase)
            .navigationTitle(phase == .playing ? "" : "Differential Challenge")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        if hasUnsubmittedPicks { confirmingLeave = true } else { dismiss() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Close")
                }
            }
            .confirmationDialog("Leave this case?", isPresented: $confirmingLeave, titleVisibility: .visible) {
                Button("Leave", role: .destructive) { dismiss() }
                Button("Keep playing", role: .cancel) {}
            } message: {
                Text("This case hasn’t been submitted, so it won’t be scored. Cases you’ve already submitted are saved.")
            }
        }
    }

    private var hasUnsubmittedPicks: Bool {
        phase == .playing && !game.submitted && !game.picks.isEmpty
    }

    // MARK: Actions

    private func start() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        phase = .playing
        openAttempt()
    }

    /// `ddx_challenge_started` for the round now on screen.
    private func openAttempt() {
        let round = game.round
        let a = PlayAttempt(caseID: nil, mode: "ddx", category: round.presentation.complaint)
        attempt = a
        a.emit("ddx_challenge_started", [
            "play_id": .id(round.playID),
            "complaint": .string(round.presentation.complaint),
            "case_number": .integer(game.roundNumber),
        ])
    }

    /// The scored round. On the web the server writes these two rows, with
    /// ids derived from the play id and this payload; the phone writes the
    /// same rows itself (players may insert their own play_events).
    private func trackScored(_ r: DDxChallengeGame.Result) {
        guard let a = attempt else { return }
        let round = game.round
        let playID = round.playID.uuidString.lowercased()
        let payload: [String: AnyJSON] = [
            "play_id": .string(playID),
            "complaint": .string(round.presentation.complaint),
            "round_score": .integer(r.roundScore),
            "score": .integer(r.roundScore),
            "safe": .bool(r.safe),
            "won": .bool(r.safe),
            "correct": .integer(r.correct.count),
            "missed": .integer(r.missed.count),
            "over": .integer(r.over.count),
            "missed_cant_miss": .integer(r.missedCantMiss.count),
        ]
        a.emit("ddx_challenge_submitted", payload, eventID: StableID.uuid("\(playID):ddx_challenge_submitted"))
        a.end("ddx_challenge_completed", payload, eventID: StableID.uuid("\(playID):ddx_challenge_completed"))
    }

    private func toggle(_ id: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(duration: 0.25)) { game.toggle(id) }
    }

    private func submit() {
        // canSubmit is false once a round is in, so this runs once per round.
        guard game.canSubmit else { return }
        let r = withAnimation(.spring(duration: 0.45)) { game.submit() }
        guard let r else { return }

        GameContentStore.shared.recordDDx(game.round, result: r, playID: game.round.playID)
        trackScored(r)
        // Log the diagnoses the player left off the differential.
        let complaint = game.round.presentation.complaint
        for dx in game.round.options where r.missed.contains(dx.id) {
            MistakeLog.record(modelContext, source: .ddxChallenge, topic: complaint,
                              item: dx.name, detail: r.missedCantMiss.contains(dx.id) ? "missed can't-miss" : "")
        }

        let tier = DDxChallengeTier(r)
        records.append(DDxChallengeRoundRecord(id: game.round.playID, complaint: complaint,
                                               points: r.roundScore, tier: tier))
        switch tier {
        case .perfect:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showConfetti = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                showConfetti = false
            }
        case .safe:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .unsafe:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func next() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showConfetti = false
        withAnimation(.spring(duration: 0.4)) { game.nextRound() }
        openAttempt()
    }

    private func keepGoing() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showConfetti = false
        if game.submitted {
            game.nextRound()
            openAttempt()
        }
        phase = .playing
    }
}

// MARK: - Ready

private struct DDxReadyScreen: View {
    let isScheduledPuzzle: Bool
    let onStart: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                hero
                howItWorks
                scoring
                if isScheduledPuzzle { puzzleNote }
                Text(DifferentialLibrary.disclaimer)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            GatePrimaryButton(title: "Start", busyTitle: "", isBusy: false, isEnabled: true, action: onStart)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        }
    }

    private var hero: some View {
        VStack(spacing: 10) {
            DDxChallengeGradientTile(symbol: DDxChallengeStyle.symbol)
            Text("Differential Challenge")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .multilineTextAlignment(.center)
            Text("Read the case, build the differential, and don’t miss the dangerous causes.")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 4)
    }

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 16) {
            DDxChallengeSectionLabel("How it works")
            step(symbol: "doc.text.magnifyingglass", tint: .teal,
                 title: "Read the findings",
                 text: "Each case gives you a complaint and the patient’s findings.")
            step(symbol: "checklist", tint: .green,
                 title: "Pick everything that belongs",
                 text: "Choose every diagnosis these findings support, not just the likeliest one.")
            step(symbol: "exclamationmark.triangle.fill", tint: DDxChallengeStyle.coral,
                 title: "Don’t miss the can’t-miss",
                 text: "Some diagnoses are dangerous. Leave one off and the case scores zero.")
        }
        .ddxChallengeCard()
    }

    private func step(symbol: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            DDxChallengeIconTile(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(.headline, design: .rounded))
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var scoring: some View {
        VStack(alignment: .leading, spacing: 12) {
            DDxChallengeSectionLabel("Scoring")
            scoreRow("+10", .green, "for each correct pick")
            scoreRow("−3", .indigo, "for each extra pick that doesn’t belong")
            scoreRow("0", DDxChallengeStyle.coral, "for the case if you miss a can’t-miss diagnosis")
        }
        .ddxChallengeCard()
    }

    private func scoreRow(_ value: String, _ tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .frame(minWidth: 44)
                .padding(.vertical, 4)
                .background(Capsule().fill(tint.opacity(0.14)))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var puzzleNote: some View {
        HStack(alignment: .top, spacing: 14) {
            DDxChallengeIconTile(symbol: "calendar", tint: .purple)
            VStack(alignment: .leading, spacing: 3) {
                Text("Today’s puzzle first")
                    .font(.system(.headline, design: .rounded))
                Text("Your first case is today’s scheduled puzzle. After that, cases are random.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .ddxChallengeCard()
    }
}

// MARK: - Playing (picking, then the round's results)

private struct DDxPlayScreen: View {
    let game: DDxChallengeGame
    let records: [DDxChallengeRoundRecord]
    let onToggle: (String) -> Void
    let onSubmit: () -> Void
    let onNext: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            DDxSessionHeader(roundNumber: game.roundNumber, total: game.totalScore,
                             records: records, submitted: game.submitted)
                .padding(.horizontal, 20)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        Color.clear.frame(height: 0).id("top")

                        if let r = game.result {
                            DDxChallengeVerdictCard(result: r, expectedCount: game.round.expected.count,
                                                    total: game.totalScore)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        caseCard

                        if let r = game.result {
                            results(r)
                                .transition(.opacity)
                        } else {
                            options
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: game.submitted) { _, submitted in
                    if submitted {
                        withAnimation(.spring(duration: 0.45)) { proxy.scrollTo("top", anchor: .top) }
                    }
                }
            }
            .id(game.round.playID)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .opacity))
        }
        .padding(.top, 4)
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    // Case

    private var caseCard: some View {
        let p = game.round.presentation
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                DDxChallengeIconTile(symbol: p.icon.isEmpty ? "stethoscope" : p.icon, tint: DDxChallengeStyle.tint)
                VStack(alignment: .leading, spacing: 2) {
                    if !p.system.isEmpty {
                        DDxChallengeSectionLabel(p.system)
                    }
                    Text(p.complaint)
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            if game.round.puzzleID != nil {
                Label("Today’s puzzle", systemImage: "calendar")
                    .font(.system(.caption, design: .rounded).weight(.semibold))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.purple.opacity(0.12)))
            }

            VStack(alignment: .leading, spacing: 8) {
                DDxChallengeSectionLabel("Findings")
                ForEach(game.round.findingIDs, id: \.self) { id in
                    DDxChallengeFindingRow(text: game.label(forFinding: id))
                }
            }
        }
        .ddxChallengeCard(padding: 20)
    }

    // Picking

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Build your differential")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                Text("Pick every diagnosis that belongs.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)

            ForEach(game.round.options) { dx in
                DDxChallengeOptionRow(name: dx.name, picked: game.isPicked(dx.id)) {
                    onToggle(dx.id)
                }
            }
        }
    }

    // Results

    private func results(_ r: DDxChallengeGame.Result) -> some View {
        let grouped = Dictionary(grouping: game.round.options) { DDxChallengeOutcome($0.id, result: r) }
        return VStack(spacing: 14) {
            ForEach(DDxChallengeOutcome.allCases, id: \.self) { outcome in
                if let items = grouped[outcome], !items.isEmpty {
                    DDxChallengeResultGroup(outcome: outcome, items: items, showPoints: r.safe,
                                            collapsible: outcome == .leftOff)
                }
            }
        }
    }

    // Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if game.submitted {
                HStack(spacing: 10) {
                    Button(action: onDone) {
                        Text("Done")
                            .font(.system(.headline, design: .rounded).weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity)
                            .frame(height: 56)
                            .foregroundStyle(.primary)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .frame(maxWidth: 120)
                    .accessibilityHint("Ends the session and shows your summary")

                    GatePrimaryButton(title: "Next case", busyTitle: "", isBusy: false, isEnabled: true, action: onNext)
                }
            } else {
                Text(pickSummary)
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: game.picks.count)
                GatePrimaryButton(title: game.canSubmit ? "Submit differential" : "Pick at least one",
                                  busyTitle: "", isBusy: false, isEnabled: game.canSubmit, action: onSubmit)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 0, topTrailingRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.08), radius: 8, y: -2)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private var pickSummary: String {
        let n = game.picks.count
        if n == 0 { return "Tap every diagnosis that belongs" }
        return "\(n) on your differential"
    }
}

/// Case number, running total and a dot per finished case.
private struct DDxSessionHeader: View {
    let roundNumber: Int
    let total: Int
    let records: [DDxChallengeRoundRecord]
    let submitted: Bool
    @ScaledMetric(relativeTo: .caption) private var dot: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label {
                    Text("Case \(roundNumber)")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                } icon: {
                    Image(systemName: "stethoscope")
                        .foregroundStyle(DDxChallengeStyle.gradient)
                }
                .font(.system(.title, design: .rounded).weight(.bold))
                .animation(.snappy, value: roundNumber)

                Spacer(minLength: 8)

                HStack(spacing: 14) {
                    if perfectStreak > 1 {
                        Label("\(perfectStreak)", systemImage: "flame.fill")
                            .foregroundStyle(.orange)
                            .fontWeight(.semibold)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityLabel("\(perfectStreak) perfect in a row")
                    }
                    HStack(spacing: 3) {
                        Text(total.formatted())
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(total)))
                        Text("pts").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                .font(.system(.subheadline, design: .rounded))
                .animation(.snappy, value: total)
                .animation(.spring(duration: 0.3), value: perfectStreak)
            }

            if !records.isEmpty {
                HStack(spacing: 6) {
                    ForEach(records.suffix(14)) { rec in
                        Circle()
                            .fill(color(rec.tier))
                            .frame(width: dot, height: dot)
                            .transition(.scale.combined(with: .opacity))
                    }
                    if !submitted {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.3), lineWidth: 1.5)
                            .frame(width: dot, height: dot)
                    }
                    Spacer(minLength: 0)
                }
                .animation(.spring(duration: 0.3), value: records.count)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(dotsLabel)
            }
        }
    }

    private var perfectStreak: Int {
        var n = 0
        for rec in records.reversed() {
            guard rec.tier == .perfect else { break }
            n += 1
        }
        return n
    }

    private func color(_ tier: DDxChallengeTier) -> Color {
        switch tier {
        case .perfect: return .teal
        case .safe: return .green
        case .unsafe: return DDxChallengeStyle.coral
        }
    }

    private var dotsLabel: String {
        let perfect = records.filter { $0.tier == .perfect }.count
        let unsafe = records.filter { $0.tier == .unsafe }.count
        return "\(records.count) cases finished: \(perfect) perfect, \(unsafe) missed a can't-miss"
    }
}

// MARK: - Summary

private struct DDxSummaryScreen: View {
    let records: [DDxChallengeRoundRecord]
    let total: Int
    let onKeepGoing: () -> Void
    let onClose: () -> Void

    var body: some View {
        let n = records.count
        let perfect = records.filter { $0.tier == .perfect }.count
        let safe = records.filter { $0.tier != .unsafe }.count
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    DDxChallengeGradientTile(symbol: perfect == n && n > 0 ? "trophy.fill" : DDxChallengeStyle.symbol)
                    DDxChallengeSectionLabel("Differential Challenge")
                    Text("\(total.formatted()) \(total == 1 ? "point" : "points")")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                    Text(headline(n: n, perfect: perfect, safe: safe))
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 4)

                HStack(spacing: 10) {
                    DDxChallengeStatTile(value: "\(n)", label: n == 1 ? "Case" : "Cases")
                    DDxChallengeStatTile(value: "\(perfect)", label: "Perfect", tint: perfect > 0 ? .teal : .primary)
                    DDxChallengeStatTile(value: "\(safe)/\(n)", label: "Safe", tint: safe == n && n > 0 ? .green : .primary)
                }

                caseList
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                GatePrimaryButton(title: "Keep going", busyTitle: "", isBusy: false, isEnabled: true, action: onKeepGoing)
                Button(action: onClose) {
                    Text("Close")
                        .font(.system(.headline, design: .rounded).weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .foregroundStyle(.primary)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1))
                }
                .buttonStyle(PressableButtonStyle())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
    }

    private func headline(n: Int, perfect: Int, safe: Int) -> String {
        guard n > 0 else { return "No cases scored yet." }
        if perfect == n { return n == 1 ? "A perfect differential." : "Every differential perfect. Outstanding." }
        if safe == n { return "You never missed a can’t-miss diagnosis." }
        let missed = n - safe
        return "\(missed) \(missed == 1 ? "case" : "cases") missed a can’t-miss. Those are in your Weak Spots."
    }

    private var caseList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Every case")
                .font(.system(.headline, design: .rounded))
                .padding(.bottom, 6)
            if records.isEmpty {
                Text("No cases this session.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(records.enumerated()), id: \.element.id) { i, rec in
                    DDxSummaryRow(number: i + 1, record: rec)
                    if i < records.count - 1 { Divider() }
                }
            }
        }
        .ddxChallengeCard()
    }
}

private struct DDxSummaryRow: View {
    let number: Int
    let record: DDxChallengeRoundRecord
    @ScaledMetric(relativeTo: .caption) private var badge: CGFloat = 28

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.tier.symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(record.tier.tint)
                .frame(width: badge, height: badge)
                .background(Circle().fill(record.tier.tint.opacity(0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.complaint)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .lineLimit(2)
                Text("Case \(number) · \(record.tier.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text("+\(record.points)")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(record.points > 0 ? Color.primary : Color.secondary.opacity(0.5))
                .monospacedDigit()
                .frame(minWidth: 40, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Previews

#Preview("Ready") {
    DDxChallengeView()
        .modelContainer(for: MissedItem.self, inMemory: true)
}

#Preview("Playing") {
    DDxChallengeView(previewPhase: .playing)
        .modelContainer(for: MissedItem.self, inMemory: true)
}
