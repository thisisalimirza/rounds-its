//
//  RapidFireView.swift
//  Rounds
//
//  Rapid Fire's three screens: Ready (pick Daily / Random / Focus), the
//  sixty-second board, and the end screen. All rules and saving live in
//  RapidFireGame.swift; this file only draws them.
//

import SwiftUI
import SwiftData
import UIKit

struct RapidFireView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var game = RapidFireGame()
    @State private var confirmingQuit = false
    @State private var showingNothingToPlay = false
    @State private var showConfetti = false

    var body: some View {
        NavigationStack {
            ZStack {
                GateBackground()

                switch game.phase {
                case .ready:
                    RapidReadyScreen(game: game) { begin() }
                        .transition(.opacity)
                case .playing:
                    RapidBoardScreen(game: game)
                        .transition(.opacity)
                case .done:
                    RapidEndScreen(game: game) { begin() }
                        .transition(.opacity)
                }

                ConfettiView(isActive: $showConfetti)
                    .allowsHitTesting(false)
            }
            .animation(.easeInOut(duration: 0.25), value: game.phase)
            .navigationTitle(game.phase == .playing ? "" : "Rapid Fire")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        if game.phase == .playing { confirmingQuit = true } else { dismiss() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel(game.phase == .playing ? "End run" : "Close")
                }
            }
            .confirmationDialog("End this run?", isPresented: $confirmingQuit, titleVisibility: .visible) {
                Button("End run", role: .destructive) {
                    game.abandon()
                    dismiss()
                }
                Button("Keep playing", role: .cancel) {}
            } message: {
                Text("A run you leave isn't saved.")
            }
            .alert("Nothing to play", isPresented: $showingNothingToPlay) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("No cases came back for this run. Try another mode, or try again in a moment.")
            }
        }
        .task { await game.refreshFromServer() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { game.tick() }
        }
        .onChange(of: game.phase) { _, phase in
            if phase == .done && game.isNewBest {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showConfetti = true
            }
        }
    }

    private func begin() {
        if game.start() {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            showingNothingToPlay = true
        }
    }
}

// MARK: - Shared style

private extension Color {
    static let rapidCoral = Color(red: 1.0, green: 0.42, blue: 0.40)
}

private let rapidGradient = LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)

private struct RapidCard: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
    }
}

private extension View {
    func rapidCard(padding: CGFloat = 16) -> some View { modifier(RapidCard(padding: padding)) }
}

/// A rounded square holding an SF Symbol, like the Game Modes cards.
private struct RapidIconTile: View {
    let symbol: String
    let tint: Color
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(tint.opacity(0.15))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(tint))
            .accessibilityHidden(true)
    }
}

// MARK: - Ready

private struct RapidReadyScreen: View {
    let game: RapidFireGame
    let onStart: () -> Void

    @Query(sort: \MissedItem.timestamp, order: .reverse) private var misses: [MissedItem]
    @Namespace private var modeSelection

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                hero
                modePicker

                switch game.mode {
                case .daily: dailyNote
                case .focus: focusPicker
                case .random: EmptyView()
                }

                rules

                if game.mode == .random { beatYourBest }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .bottom) {
            GatePrimaryButton(title: startTitle, busyTitle: "", isBusy: false,
                              isEnabled: game.canStart, action: onStart)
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
    }

    private var startTitle: String {
        guard game.mode == .focus else { return "Start" }
        return game.focus.map { "Start \($0.label)" } ?? "Pick a focus"
    }

    private var hero: some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 64, height: 64)
                .overlay(Image(systemName: "bolt.fill").font(.system(size: 30, weight: .semibold)).foregroundStyle(.white))
                .shadow(color: .pink.opacity(0.3), radius: 12, y: 6)
                .accessibilityHidden(true)
            Text("Rapid Fire")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
            Text("Sixty seconds. As many diagnoses as you can make.")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 4)
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(RapidFireMode.allCases) { mode in
                let on = game.mode == mode
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(duration: 0.3)) { game.mode = mode }
                } label: {
                    Label(mode.title, systemImage: mode.symbol)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(on ? Color.white : Color.primary.opacity(0.75))
                        .background {
                            if on {
                                Capsule().fill(rapidGradient)
                                    .matchedGeometryEffect(id: "mode", in: modeSelection)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.06), lineWidth: 1))
    }

    private var dailyNote: some View {
        HStack(alignment: .top, spacing: 14) {
            RapidIconTile(symbol: "calendar", tint: .purple)
            VStack(alignment: .leading, spacing: 4) {
                Text("Today’s set, the same for everyone")
                    .font(.system(.headline, design: .rounded))
                if let ranked = game.dailyRanked {
                    Text("Your ranked run today: **\(ranked.score.formatted())** (\(ranked.correct) solved). Play again as practice; it won’t change your rank.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("One ranked attempt per day on the Daily Rapid Fire board. Replays after that are practice.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text("New set at midnight Eastern.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
        .rapidCard()
    }

    // Focus

    /// The player's most-missed topics that are also pickable specialties
    /// (the web's "From your weak spots"), from the local Weak Spots log.
    private var suggestedFocus: [String] {
        let names = Set(game.focusOptions.specialties.map(\.name))
        var counts: [String: Int] = [:]
        for m in misses where (m.sourceKind?.isWrongAnswer ?? true) && !m.reviewed && !m.topic.isEmpty {
            counts[m.topic, default: 0] += 1
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5)
            .map(\.key)
            .filter { names.contains($0) }
            .prefix(3)
            .map { $0 }
    }

    private var focusPicker: some View {
        let options = game.focusOptions
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Focus your run")
                    .font(.system(.headline, design: .rounded))
                Text("Only cases from one area. Saved to your history and weak spots like any run; not ranked.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            let suggested = suggestedFocus
            if !suggested.isEmpty {
                focusSection("From your weak spots", tint: .rapidCoral) {
                    ForEach(suggested, id: \.self) { name in
                        chip(name, count: nil, focus: options.focus(specialty: name))
                    }
                }
            }

            if !options.clerkships.isEmpty {
                focusSection("Clerkship", tint: .secondary) {
                    ForEach(options.clerkships) { c in
                        chip(c.label, count: c.count, focus: options.focus(clerkship: c))
                    }
                }
            }

            if !options.specialties.isEmpty {
                focusSection("Specialty", tint: .secondary) {
                    ForEach(options.specialties) { s in
                        chip(s.name, count: s.count, focus: options.focus(specialty: s.name))
                    }
                }
            }
        }
        .rapidCard()
    }

    private func focusSection<Content: View>(_ title: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(tint)
            FlowLayout(spacing: 8) { content() }
        }
    }

    private func chip(_ title: String, count: Int?, focus: RapidFireFocus) -> some View {
        let on = game.focus?.key == focus.key
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(duration: 0.25)) { game.focus = focus }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                if let count {
                    Text("\(count)").monospacedDigit().opacity(0.6)
                }
            }
            .font(.system(.subheadline, design: .rounded).weight(on ? .semibold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(
                Capsule().fill(on ? AnyShapeStyle(rapidGradient) : AnyShapeStyle(Color(.secondarySystemBackground)))
            )
            .overlay(Capsule().stroke(Color.primary.opacity(on ? 0 : 0.08), lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var rules: some View {
        VStack(alignment: .leading, spacing: 12) {
            ruleRow("lightbulb.fill", .orange, "You start with the first hint. Extra hints cost points.")
            ruleRow("paperplane.fill", .blue, "Two guesses per case. Get it right and the next one appears instantly.")
            ruleRow("flame.fill", .rapidCoral, "Faster answers score more, and a streak of correct answers adds a bonus.")
        }
        .rapidCard()
    }

    private func ruleRow(_ symbol: String, _ tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundStyle(tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var beatYourBest: some View {
        if let target = game.personalBest, target.score > 0 {
            HStack(spacing: 14) {
                RapidIconTile(symbol: "trophy.fill", tint: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("BEAT YOUR BEST")
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Text(target.score.formatted())
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                    Text("Your record: \(target.correct) solved. Aim for \(target.correct + 1).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .rapidCard()
        } else {
            HStack(spacing: 14) {
                RapidIconTile(symbol: "scope", tint: .blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set your first score")
                        .font(.system(.headline, design: .rounded))
                    Text("This run becomes the number to beat next time.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .rapidCard()
        }
    }
}

// MARK: - Board

private struct RapidBoardScreen: View {
    let game: RapidFireGame

    var body: some View {
        VStack(spacing: 14) {
            RapidClockHeader(game: game)
                .padding(.horizontal, 20)

            ScrollView {
                RapidClueCard(game: game)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .animation(.spring(duration: 0.35), value: game.caseToken)

            RapidAnswerBar(game: game)
        }
        .padding(.top, 4)
        .task {
            // The clock. Read from a deadline (Date), not counted in ticks.
            while !Task.isCancelled && game.phase == .playing {
                game.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

/// Isolated so the 10 Hz clock only redraws this header.
private struct RapidClockHeader: View {
    let game: RapidFireGame

    var body: some View {
        let urgent = game.isUrgent
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label {
                    Text("\(game.secondsLeft)s")
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                } icon: {
                    Image(systemName: "timer")
                }
                .font(.system(.title, design: .rounded).weight(.bold))
                .foregroundStyle(urgent ? Color.rapidCoral : Color.primary)
                .animation(.snappy, value: game.secondsLeft)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(game.secondsLeft) seconds left")

                Spacer(minLength: 8)

                HStack(spacing: 14) {
                    if game.streak > 1 {
                        Label("\(game.streak)", systemImage: "flame.fill")
                            .foregroundStyle(.orange)
                            .fontWeight(.semibold)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityLabel("Streak \(game.streak)")
                    }
                    stat(game.summary.correct, "solved")
                    stat(game.summary.score, "pts")
                }
                .font(.system(.subheadline, design: .rounded))
                .animation(.spring(duration: 0.3), value: game.streak)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(urgent ? AnyShapeStyle(Color.rapidCoral) : AnyShapeStyle(rapidGradient))
                        .frame(width: max(0, geo.size.width * game.fractionLeft))
                        .animation(.linear(duration: 0.1), value: game.remainingMs)
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)

            pace
        }
        .onChange(of: urgent) { _, isUrgent in
            if isUrgent { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
        }
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text("\(value)")
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label).foregroundStyle(.secondary)
        }
        .animation(.snappy, value: value)
    }

    @ViewBuilder
    private var pace: some View {
        if let target = game.targetAtStart, target.score > 0, game.runIsRanked {
            HStack {
                if game.summary.score > target.score {
                    Label("New best pace", systemImage: "trophy.fill")
                        .foregroundStyle(.green)
                        .fontWeight(.semibold)
                } else {
                    Label("\(target.score - game.summary.score) to beat", systemImage: "scope")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }
            .font(.system(.caption, design: .rounded))
        }
    }
}

private struct RapidClueCard: View {
    let game: RapidFireGame
    @ScaledMetric(relativeTo: .caption) private var badge: CGFloat = 24

    var body: some View {
        let hints = game.currentHints
        let shown = game.hintsShown
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("CASE \(game.index + 1)")
                    .font(.system(.caption, design: .rounded).weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(category)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(hints.prefix(shown).enumerated()), id: \.offset) { i, hint in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(i + 1)")
                            .font(.system(.caption, design: .rounded).weight(.bold))
                            .foregroundStyle(.blue)
                            .frame(width: badge, height: badge)
                            .background(Circle().fill(Color.blue.opacity(0.12)))
                            .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 5 }
                            .accessibilityHidden(true)
                        Text(hint)
                            .font(.system(.body, design: .rounded))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Clue \(i + 1): \(hint)")
                }
            }

            if let answer = game.reveal {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.rapidCoral)
                    Text("The answer was").foregroundStyle(.secondary)
                    Text(answer).fontWeight(.semibold)
                }
                .font(.subheadline)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
            }
        }
        .rapidCard(padding: 20)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(flashColor, lineWidth: 2)
        )
        .animation(.easeOut(duration: 0.2), value: game.flash)
        .animation(.spring(duration: 0.3), value: shown)
        .animation(.easeInOut(duration: 0.2), value: game.reveal)
        .id(game.caseToken)
        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .opacity))
    }

    private var category: String {
        let c = game.current?.category ?? ""
        return c.isEmpty ? "General" : c
    }

    private var flashColor: Color {
        switch game.flash {
        case .right: return Color.green.opacity(0.55)
        case .wrong: return Color.rapidCoral.opacity(0.55)
        case nil: return .clear
        }
    }
}

private struct RapidAnswerBar: View {
    let game: RapidFireGame

    @State private var entry = ""
    @State private var matches: [String] = []
    @FocusState private var focused: Bool
    @State private var shake = 0

    var body: some View {
        VStack(spacing: 8) {
            if !matches.isEmpty && game.reveal == nil {
                suggestionList
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "stethoscope")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(game.reveal == nil ? "Type a diagnosis" : "Next case…", text: $entry)
                        .font(.system(.body, design: .rounded))
                        .focused($focused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.go)
                        .onSubmit {
                            submitTyped()
                            // Keep the keyboard up between cases.
                            focused = true
                        }
                        .accessibilityLabel("Your diagnosis")
                    if !entry.isEmpty {
                        Button {
                            entry = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Clear")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .modifier(ShakeEffect(animatableData: CGFloat(shake)))

                Button(action: submitTyped) {
                    Image(systemName: "paperplane.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(canSubmit ? AnyShapeStyle(rapidGradient) : AnyShapeStyle(Color.gray.opacity(0.35)))
                        )
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(!canSubmit)
                .accessibilityLabel("Submit guess")
            }
            .padding(.horizontal, 20)

            HStack {
                Text(game.guessesLeft == 1 ? "Last guess on this case" : "\(game.guessesLeft) guesses")
                    .foregroundStyle(game.guessesLeft == 1 ? Color.rapidCoral : .secondary)
                    .contentTransition(.opacity)
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(duration: 0.3)) { game.revealHint() }
                } label: {
                    Label("Another hint", systemImage: "lightbulb.fill")
                        .fontWeight(.semibold)
                }
                .disabled(!game.canRevealHint)
                .tint(.blue)
            }
            .font(.system(.subheadline, design: .rounded))
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
        }
        .padding(.top, 10)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 0, topTrailingRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.08), radius: 8, y: -2)
                .ignoresSafeArea(edges: .bottom)
        )
        .animation(.spring(duration: 0.25), value: matches)
        .onChange(of: entry) { _, text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            matches = trimmed.count >= 2 ? Array(DiagnosisLexicon.suggestions(matching: trimmed).prefix(6)) : []
        }
        .onChange(of: game.caseToken) { _, _ in
            entry = ""
            focused = true
        }
        .onAppear {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                focused = true
            }
        }
    }

    private var canSubmit: Bool {
        game.reveal == nil && !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var suggestionList: some View {
        VStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element) { i, name in
                Button {
                    submit(name)
                } label: {
                    HStack {
                        Text(name)
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        if i == 0 {
                            Image(systemName: "return")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if i < matches.count - 1 { Divider().padding(.leading, 14) }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(.separator), lineWidth: 0.5))
    }

    /// Return submits the top suggestion, as Enter does on the web, unless
    /// what was typed is itself one of the suggestions.
    private func submitTyped() {
        let typed = DiagnosisDefinition.normalize(entry)
        let pick = matches.first { DiagnosisDefinition.normalize($0) == typed } ?? matches.first ?? entry
        submit(pick)
    }

    private func submit(_ text: String) {
        let outcome = game.submit(text)
        switch outcome {
        case .ignored:
            return
        case .correct:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .wrong:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            withAnimation(.default) { shake += 1 }
        case .missed:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            withAnimation(.default) { shake += 1 }
        }
        entry = ""
        matches = []
        focused = true
    }
}

private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(animatableData * .pi * 4), y: 0))
    }
}

// MARK: - End

private struct RapidEndScreen: View {
    let game: RapidFireGame
    let onAgain: () -> Void

    var body: some View {
        let summary = game.summary
        let n = summary.correct
        ScrollView {
            VStack(spacing: 18) {
                if let note = modeNote {
                    Label(note.text, systemImage: note.symbol)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 6) {
                    Text("RAPID FIRE")
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Text("\(n) \(n == 1 ? "case" : "cases") in 60 seconds")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .multilineTextAlignment(.center)
                    if game.isNewBest {
                        Label("New personal best", systemImage: "trophy.fill")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                            .foregroundStyle(.orange)
                    } else {
                        Text("Personal best: \(game.bestToShow.formatted())")
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                HStack(spacing: 10) {
                    statTile("Score", summary.score.formatted())
                    statTile("Solved", "\(summary.correct)/\(summary.attempted)")
                    statTile("Best streak", "\(summary.bestStreak)")
                }

                VStack(spacing: 10) {
                    GatePrimaryButton(title: "Play again", busyTitle: "", isBusy: false, isEnabled: true, action: onAgain)

                    ShareLink(item: game.shareText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.system(.headline, design: .rounded).weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .foregroundStyle(.primary)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .simultaneousGesture(TapGesture().onEnded {
                        AnalyticsManager.shared.track("rapid_fire_shared", properties: [
                            "correct": summary.correct,
                            "score": summary.score,
                        ])
                    })
                }

                saveStatus

                caseList(summary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private var modeNote: (text: String, symbol: String)? {
        switch game.savedMode {
        case "daily": return ("Ranked on today’s Daily Rapid Fire board.", "trophy.fill")
        case "daily_practice": return ("Practice run. Your ranked attempt for today is already in.", "scope")
        case "filtered": return ("Focused practice. Saved to your history; not ranked.", "scope")
        default: return nil
        }
    }

    @ViewBuilder
    private var saveStatus: some View {
        switch game.saveState {
        case .saving:
            HStack(spacing: 8) {
                ProgressView()
                Text("Saving your run…")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        case .queued:
            Text("Couldn’t reach the server. This run is kept on your iPhone and will save automatically.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        case .notSaved:
            Text("Played, but not saved: that run could not be saved.")
                .font(.footnote)
                .foregroundStyle(Color.rapidCoral)
                .multilineTextAlignment(.center)
        case .idle, .saved:
            EmptyView()
        }
    }

    private func statTile(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.06), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func caseList(_ summary: RapidSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Every case")
                .font(.system(.headline, design: .rounded))
                .padding(.bottom, 6)
            if game.results.isEmpty {
                Text("No answers this round.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(game.results.enumerated()), id: \.element.id) { i, r in
                    RapidCaseRow(result: r, medicalCase: game.caseFor(r),
                                 points: i < summary.perCase.count ? summary.perCase[i] : 0)
                    if i < game.results.count - 1 { Divider() }
                }
            }
        }
        .rapidCard()
    }
}

private struct RapidCaseRow: View {
    let result: RapidResult
    let medicalCase: MedicalCase?
    let points: Int
    @State private var open = false
    @ScaledMetric(relativeTo: .caption) private var badge: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if result.correct {
                summaryRow
            } else {
                Button {
                    withAnimation(.spring(duration: 0.3)) { open.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        summaryRow
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Hides your guesses" : "Shows your guesses")

                if open {
                    VStack(alignment: .leading, spacing: 6) {
                        (Text("The answer was ").foregroundStyle(.secondary)
                         + Text(medicalCase?.diagnosis ?? "this case").fontWeight(.semibold))
                        if result.guesses.isEmpty {
                            Text("No guesses on this one.").foregroundStyle(.secondary)
                        } else {
                            (Text("You guessed ").foregroundStyle(.secondary)
                             + Text(result.guesses.joined(separator: ", ")).fontWeight(.medium))
                        }
                    }
                    .font(.subheadline)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var summaryRow: some View {
        HStack(spacing: 12) {
            Image(systemName: icon.symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(icon.tint)
                .frame(width: badge, height: badge)
                .background(Circle().fill(icon.tint.opacity(0.14)))
                .accessibilityLabel(result.correct ? "Solved" : result.timedOut ? "Time ran out" : "Missed")
            VStack(alignment: .leading, spacing: 2) {
                Text(medicalCase?.diagnosis ?? "Case")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(result.timedOut ? "Time ran out" : (medicalCase.map { RapidFireDeck.hints(of: $0).first ?? "" } ?? ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(String(format: "%.1fs", Double(result.ms) / 1000))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("+\(points)")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(result.correct ? Color.primary : Color.secondary.opacity(0.5))
                .monospacedDigit()
                .frame(minWidth: 40, alignment: .trailing)
        }
    }

    private var icon: (symbol: String, tint: Color) {
        if result.correct { return ("checkmark", .green) }
        if result.timedOut { return ("clock", .orange) }
        return ("xmark", .rapidCoral)
    }
}

#Preview {
    RapidFireView()
}
