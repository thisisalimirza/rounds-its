//
//  ConnectionsGameView.swift
//  Rounds
//
//  "Case Connections" — group 16 tiles into 4 clinical concepts.
//  Three screens, like Rapid Fire: Ready (pick a specialty), the 4×4 board,
//  and the result. Rules live in ConnectionsGame.swift; building blocks in
//  ConnectionsComponents.swift.
//

import SwiftUI
import SwiftData
import Supabase
import UIKit

struct ConnectionsGameView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var subscription: SubscriptionManager { SubscriptionManager.shared }

    /// The last specialty played, preselected next time.
    @AppStorage("connectionsLastSpecialty") private var lastSpecialty = ""

    @State private var selectedSpecialty: String?
    @State private var game: ConnectionsGame?
    @State private var showingPaywall = false
    @State private var showConfetti = false
    @State private var showingResult = false
    @State private var confirmingLeave = false
    @State private var isChecking = false
    @State private var hopTrigger = 0
    @State private var shakeTrigger = 0
    @State private var boardAppeared = false
    @State private var toast: ConnectionsToast?
    @State private var toastTask: Task<Void, Never>?
    @State private var finishedAt: Date?
    @State var playID = UUID()
    @State var startedAt = Date()
    /// play_events for the board on screen (rounds-web ConnectionsPlay.tsx).
    @State private var attempt: PlayAttempt?

    // Group colors (yellow / green / blue / purple), revealed when solved.
    static let palette: [Color] = [
        Color(red: 0.97, green: 0.85, blue: 0.42),
        Color(red: 0.63, green: 0.77, blue: 0.35),
        Color(red: 0.42, green: 0.68, blue: 0.90),
        Color(red: 0.73, green: 0.51, blue: 0.77),
    ]

    private enum Phase: Equatable { case ready, playing, done }

    private var phase: Phase {
        guard let game else { return .ready }
        return game.isOver && showingResult ? .done : .playing
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GateBackground()

                switch phase {
                case .ready:
                    ConnectionsReadyScreen(
                        selected: $selectedSpecialty,
                        isPro: subscription.isProUser,
                        playedToday: ConnectionsAccess.playedToday(),
                        canStart: ConnectionsAccess.canStartPuzzle(),
                        onStart: startTapped,
                        onShowPro: { showingPaywall = true }
                    )
                    .transition(.opacity)
                    // Latest groups and today's free-play status, shared
                    // with the web. Cheap; falls back to the bundle.
                    .task { await GameContentStore.shared.refreshConnections() }
                    .onAppear(perform: preselectSpecialty)
                case .playing:
                    if let game {
                        boardScreen(game)
                            .id(playID)
                            .transition(.opacity)
                    }
                case .done:
                    if let game {
                        ConnectionsResultScreen(
                            game: game,
                            duration: (finishedAt ?? Date()).timeIntervalSince(startedAt),
                            canPlayAgain: ConnectionsAccess.canStartPuzzle(),
                            isPro: subscription.isProUser,
                            onPlayAgain: { start(specialty: game.specialty) },
                            onSpecialties: backToPicker,
                            onDone: { dismiss() }
                        )
                        .transition(.opacity)
                    }
                }

                ConfettiView(isActive: $showConfetti)
                    .allowsHitTesting(false)
            }
            .animation(.easeInOut(duration: 0.3), value: phase)
            .navigationTitle("Case Connections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if phase == .playing {
                        Button {
                            if game?.isOver == true { backToPicker() } else { confirmingLeave = true }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel("Back to specialties")
                    } else {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel("Close")
                    }
                }
            }
            .confirmationDialog("Leave this puzzle?", isPresented: $confirmingLeave, titleVisibility: .visible) {
                Button("Back to specialties", role: .destructive) { backToPicker() }
                Button("Close Case Connections", role: .destructive) { dismiss() }
                Button("Keep playing", role: .cancel) {}
            } message: {
                Text(subscription.isProUser
                     ? "A puzzle you leave isn't saved."
                     : "A puzzle you leave isn't saved, and it still uses today's free puzzle.")
            }
            .sheet(isPresented: $showingPaywall) {
                RoundsPaywallView()
            }
        }
    }

    // MARK: - Board

    @ScaledMetric(relativeTo: .footnote) private var tileHeight: CGFloat = 74
    @Environment(\.dynamicTypeSize) private var typeSize

    private func boardScreen(_ game: ConnectionsGame) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                boardHeader(game)

                if game.groups.isEmpty {
                    emptyBoard
                } else {
                    VStack(spacing: 8) {
                        let revealed = game.revealedGroupIndices
                        ForEach(Array(revealed.enumerated()), id: \.element) { position, idx in
                            if let group = game.group(at: idx) {
                                ConnectionsConceptBar(
                                    concept: group.concept,
                                    elements: group.elements,
                                    color: Self.palette[group.colorIndex],
                                    badge: game.isRevealed && !game.solvedGroupIndices.contains(idx) ? .missed : .found
                                )
                                .transition(
                                    .asymmetric(
                                        insertion: .scale(scale: 0.6, anchor: .center).combined(with: .opacity),
                                        removal: .opacity
                                    )
                                    .animation(.spring(response: 0.5, dampingFraction: 0.72)
                                        .delay(game.isRevealed ? Double(position) * 0.12 : 0))
                                )
                            }
                        }
                    }

                    tileGrid(game)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .top) {
            if let toast {
                ConnectionsToastView(toast: toast)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .bottom) {
            controls(game)
        }
        .onAppear {
            guard !boardAppeared else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                boardAppeared = true
            }
        }
    }

    private func boardHeader(_ game: ConnectionsGame) -> some View {
        let style = ConnectionsSpecialtyStyle(game.specialty)
        let found = game.solvedGroupIndices.count
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                ConnectionsIconTile(symbol: style.symbol, tint: style.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.name)
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(found == 0 ? "Find four groups of four" : "\(found) of 4 concepts found")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: found)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    ConnectionsMistakeDots(remaining: game.remainingMistakes, total: game.maxMistakes)
                    Text("Mistakes left")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Four progress segments, coloured as concepts are found.
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { i in
                    let solved = game.solvedGroupIndices
                    Capsule()
                        .fill(i < solved.count
                              ? AnyShapeStyle(Self.palette[game.group(at: solved[i])?.colorIndex ?? 0])
                              : AnyShapeStyle(Color.primary.opacity(0.08)))
                        .frame(height: 6)
                }
            }
            .animation(.spring(duration: 0.4), value: game.solvedGroupIndices)
            .accessibilityHidden(true)
        }
        .connectionsCard(padding: 14)
    }

    private var emptyBoard: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("No puzzle for this specialty right now. Try another one.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .connectionsCard(padding: 24)
    }

    private func tileGrid(_ game: ConnectionsGame) -> some View {
        let tiles = game.boardTiles
        let selectedOrder = tiles.filter { game.isSelected($0.id) }.map(\.id)
        let columns = typeSize.isAccessibilitySize ? 2 : 4
        return ConnectionsGridLayout(columns: columns, spacing: 8, rowHeight: tileHeight) {
            ForEach(Array(tiles.enumerated()), id: \.element.id) { i, tile in
                ConnectionsTile(
                    text: tile.text,
                    isSelected: game.isSelected(tile.id),
                    hopDelay: Double(selectedOrder.firstIndex(of: tile.id) ?? 0) * 0.08,
                    hopTrigger: hopTrigger,
                    shakeTrigger: shakeTrigger
                ) {
                    tap(tile, in: game)
                }
                .opacity(boardAppeared ? 1 : 0)
                .scaleEffect(boardAppeared ? 1 : 0.7)
                .animation(.spring(response: 0.45, dampingFraction: 0.72).delay(Double(i) * 0.02), value: boardAppeared)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .allowsHitTesting(!isChecking && !game.isOver)
    }

    private func controls(_ game: ConnectionsGame) -> some View {
        HStack(spacing: 10) {
            if game.isOver {
                GatePrimaryButton(title: "See results", busyTitle: "", isBusy: false, isEnabled: true) {
                    showingResult = true
                }
            } else {
                sideButton("Shuffle", symbol: "shuffle", enabled: !isChecking) {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { game.shuffleBoard() }
                }
                sideButton("Clear", symbol: "xmark", enabled: !game.selected.isEmpty && !isChecking) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(duration: 0.25)) { game.deselectAll() }
                }
                GatePrimaryButton(
                    title: game.selected.count < 4 ? "Pick \(4 - game.selected.count) more" : "Submit",
                    busyTitle: "Checking…",
                    isBusy: isChecking,
                    isEnabled: game.canSubmit
                ) {
                    submitTapped(game)
                }
                .contentTransition(.numericText())
                .animation(.snappy, value: game.selected.count)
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

    private func sideButton(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                Text(title)
                    .font(.system(.caption2, design: .rounded).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.6))
            .frame(width: 64, height: 56)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(title == "Clear" ? "Deselect all" : title)
    }

    // MARK: - Actions

    private func preselectSpecialty() {
        guard selectedSpecialty == nil, !lastSpecialty.isEmpty,
              ConnectionsData.playableSpecialties.contains(lastSpecialty) else { return }
        selectedSpecialty = lastSpecialty
    }

    private func startTapped() {
        guard let specialty = selectedSpecialty else {
            // No pick yet: the only enabled path is the Pro upsell.
            if !ConnectionsAccess.canStartPuzzle() { showingPaywall = true }
            return
        }
        start(specialty: specialty)
    }

    private func start(specialty: String) {
        guard ConnectionsAccess.canStartPuzzle() else {
            showingPaywall = true
            return
        }
        ConnectionsAccess.recordPlay()
        selectedSpecialty = specialty
        lastSpecialty = specialty
        playID = UUID()
        startedAt = Date()
        finishedAt = nil
        showingResult = false
        isChecking = false
        boardAppeared = false
        clearToast()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation { game = ConnectionsGame(specialty: specialty) }

        let a = PlayAttempt(caseID: nil, mode: "connections", category: specialty)
        attempt = a
        a.emit("connections_started", [
            "play_id": .id(playID), "specialty": .string(specialty), "resumed": .bool(false),
        ])
    }

    /// The web's `trackGuess`: one `connections_guess` per checked group,
    /// then `connections_completed` when the board is over.
    private func trackGuess(_ result: ConnectionsGame.GuessResult, _ game: ConnectionsGame) {
        let kind: String
        switch result {
        case .win: kind = "win"
        case .solved: kind = "solved"
        case .oneAway: kind = "oneAway"
        case .wrong: kind = "wrong"
        case .loss: kind = "loss"
        case .ignored: return
        }
        let found = game.solvedGroupIndices.count
        attempt?.emit("connections_guess", [
            "result": .string(kind), "mistakes": .integer(game.mistakes),
            "found": .integer(found), "play_id": .id(playID),
        ])
        if game.isOver {
            attempt?.end("connections_completed", [
                "won": .bool(game.didWin), "mistakes": .integer(game.mistakes), "found": .integer(found),
                "score": .integer(max(0, found * 25 - game.mistakes * 5)),
                "specialty": .string(game.specialty), "play_id": .id(playID),
            ])
        }
    }

    private func backToPicker() {
        clearToast()
        isChecking = false
        showingResult = false
        withAnimation { game = nil }
    }

    private func tap(_ tile: ConnectionsGame.Tile, in game: ConnectionsGame) {
        let before = game.selected.count
        game.toggle(tile.id)
        if game.selected.count != before {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            // Already four picked.
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.5)
        }
    }

    /// The four picks hop in turn, then the guess is checked.
    private func submitTapped(_ game: ConnectionsGame) {
        guard game.canSubmit, !isChecking else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if reduceMotion {
            submit(game)
            return
        }
        isChecking = true
        hopTrigger += 1
        let token = playID
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(520))
            defer { isChecking = false }
            guard token == playID, self.game === game else { return }
            submit(game)
        }
    }

    private func submit(_ game: ConnectionsGame) {
        let result = withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { game.submit() }
        trackGuess(result, game)
        switch result {
        case .win:
            saveResult(game)
            finishedAt = Date()
            clearToast()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showConfetti = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { showConfetti = false }
            showResultSoon(after: 1.6)
        case .solved:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            clearToast()
        case .oneAway:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            shakeTrigger += 1
            showToast(ConnectionsToast(
                text: game.remainingMistakes == 1 ? "One away… last chance" : "One away…",
                symbol: "sparkle.magnifyingglass", tint: .orange))
        case .wrong:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            shakeTrigger += 1
            showToast(ConnectionsToast(
                text: game.remainingMistakes == 1 ? "Not a group · last chance" : "Not a group",
                symbol: "xmark.circle.fill", tint: Color(red: 1.0, green: 0.42, blue: 0.40)))
        case .loss:
            saveResult(game)
            finishedAt = Date()
            clearToast()
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            // Log the concepts the player failed to group.
            for (idx, group) in game.groups.enumerated() where !game.solvedGroupIndices.contains(idx) {
                MistakeLog.record(modelContext, source: .connections,
                                  topic: game.specialty.capitalized, item: group.concept)
            }
            showResultSoon(after: 2.2)
        case .ignored:
            break
        }
    }

    /// Lets the last bar land (or the answers fan out) before the result.
    private func showResultSoon(after seconds: Double) {
        let token = playID
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard token == playID, game?.isOver == true else { return }
            showingResult = true
        }
    }

    private func showToast(_ new: ConnectionsToast) {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.3)) { toast = new }
        AccessibilityNotification.Announcement(new.text).post()
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { toast = nil }
        }
    }

    private func clearToast() {
        toastTask?.cancel()
        toastTask = nil
        if toast != nil { withAnimation(.easeOut(duration: 0.2)) { toast = nil } }
    }
}

extension ConnectionsGameView {
    /// Same table and shape the web uses (game_plays), so the free-tier rule
    /// and the admin stats see iPhone plays too.
    fileprivate func saveResult(_ game: ConnectionsGame) {
        GameContentStore.shared.recordConnections(
            id: playID,
            specialty: game.specialty,
            won: game.didWin,
            found: game.solvedGroupIndices.count,
            mistakes: game.mistakes,
            durationMs: Int(Date().timeIntervalSince(startedAt) * 1000),
            concepts: game.groups.map(\.concept)
        )
    }
}

// MARK: - Ready

private struct ConnectionsReadyScreen: View {
    @Binding var selected: String?
    let isPro: Bool
    let playedToday: Bool
    let canStart: Bool
    let onStart: () -> Void
    let onShowPro: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                hero
                if !isPro { freeTier }
                specialtyPicker
                howItWorks
                Text("Inspired by Clerkship Connections by Michael Yao · MIT")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            GatePrimaryButton(title: startTitle, busyTitle: "", isBusy: false,
                              isEnabled: !canStart || selected != nil, action: onStart)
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
        if !canStart { return "Unlock unlimited with Pro" }
        guard let selected else { return "Pick a specialty" }
        return "Start \(ConnectionsSpecialtyStyle(selected).name)"
    }

    private var hero: some View {
        VStack(spacing: 10) {
            ConnectionsHeroTile()
            Text("Case Connections")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .multilineTextAlignment(.center)
            Text("Group 16 terms into 4 clinical concepts.")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 4)
    }

    private var freeTier: some View {
        HStack(alignment: .top, spacing: 14) {
            ConnectionsIconTile(symbol: playedToday ? "lock.fill" : "gift.fill",
                                tint: playedToday ? .orange : .purple)
            VStack(alignment: .leading, spacing: 4) {
                Text(playedToday ? "You've used today's free puzzle" : "One free puzzle today")
                    .font(.system(.headline, design: .rounded))
                Text(playedToday
                     ? "Go Pro for unlimited puzzles in every specialty, or come back tomorrow for a new free one."
                     : "Pro unlocks unlimited puzzles in every specialty.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if playedToday {
                    Button(action: onShowPro) {
                        Label("See Rounds Pro", systemImage: "sparkles")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    }
                    .tint(.purple)
                    .padding(.top, 2)
                }
            }
        }
        .connectionsCard()
    }

    private var specialtyPicker: some View {
        let specialties = ConnectionsData.playableSpecialties
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10),
                            count: typeSize.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: 10) {
            ConnectionsEyebrow(text: "Choose a specialty")
                .padding(.leading, 4)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(specialties, id: \.self) { specialty in
                    ConnectionsSpecialtyCard(
                        specialty: specialty,
                        conceptCount: ConnectionsData.groups(for: specialty).count,
                        isSelected: selected == specialty
                    ) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(duration: 0.28)) { selected = specialty }
                    }
                }
            }
        }
    }

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 12) {
            ConnectionsEyebrow(text: "How it works")
            ruleRow("square.grid.2x2.fill", .blue, "Tap four terms that share a clinical concept, then submit.")
            ruleRow("sparkle.magnifyingglass", .orange, "Three out of four right? We'll tell you you're one away.")
            ruleRow("circle.fill", .purple, "Four mistakes and the puzzle ends with every answer revealed.")
        }
        .connectionsCard()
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
}

// MARK: - Result

private struct ConnectionsResultScreen: View {
    let game: ConnectionsGame
    let duration: TimeInterval
    let canPlayAgain: Bool
    let isPro: Bool
    let onPlayAgain: () -> Void
    let onSpecialties: () -> Void
    let onDone: () -> Void

    @State private var appeared = false

    var body: some View {
        let style = ConnectionsSpecialtyStyle(game.specialty)
        let found = game.solvedGroupIndices.count
        let missed = (0..<game.groups.count).filter { !game.solvedGroupIndices.contains($0) }

        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    ConnectionsHeroTile(symbol: game.didWin ? "trophy.fill" : "lightbulb.fill",
                                        colors: game.didWin ? [.blue, .purple] : [.indigo, .purple],
                                        size: 72)
                        .scaleEffect(appeared ? 1 : 0.6)
                        .rotationEffect(.degrees(appeared ? 0 : -12))
                    ConnectionsEyebrow(text: "Case Connections · \(style.name)")
                    Text(title)
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .multilineTextAlignment(.center)
                    Text(subtitle(found: found))
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 4)

                HStack(spacing: 10) {
                    ConnectionsStatTile(label: "Found", value: "\(found)/\(game.groups.count)")
                    ConnectionsStatTile(label: "Mistakes", value: "\(game.mistakes)/\(game.maxMistakes)")
                    ConnectionsStatTile(label: "Time", value: timeText)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ConnectionsEyebrow(text: "The four concepts")
                        .padding(.leading, 4)
                    ForEach(Array((game.solvedGroupIndices + missed).enumerated()), id: \.element) { position, idx in
                        if let group = game.group(at: idx) {
                            ConnectionsConceptBar(
                                concept: group.concept,
                                elements: group.elements,
                                color: ConnectionsGameView.palette[group.colorIndex],
                                badge: game.solvedGroupIndices.contains(idx) ? .found : .missed
                            )
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 16)
                            .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.1 + Double(position) * 0.08),
                                       value: appeared)
                        }
                    }
                }

                if !missed.isEmpty {
                    Label("Missed concepts were added to your Weak Spots.", systemImage: "bookmark.fill")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 10) {
                    GatePrimaryButton(title: canPlayAgain ? "Play again" : "Unlock unlimited with Pro",
                                      busyTitle: "", isBusy: false, isEnabled: true, action: onPlayAgain)
                    HStack(spacing: 10) {
                        ConnectionsSecondaryButton(title: "Specialties", symbol: "square.grid.2x2", action: onSpecialties)
                        ConnectionsSecondaryButton(title: "Done", action: onDone)
                    }
                    if !isPro && !canPlayAgain {
                        Text("That was today's free puzzle. A new one unlocks tomorrow.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.65)) { appeared = true }
        }
    }

    private var title: String {
        guard game.didWin else { return "Out of guesses" }
        return game.mistakes == 0 ? "Perfect board!" : "Solved it!"
    }

    private func subtitle(found: Int) -> String {
        if game.didWin {
            switch game.mistakes {
            case 0: return "All four concepts, not a single mistake."
            case 1: return "All four concepts with just one mistake."
            default: return "All four concepts with \(game.mistakes) mistakes."
            }
        }
        return found == 0
            ? "These were the four groups. You'll get the next one."
            : "You found \(found) of 4. Here's the whole board."
    }

    private var timeText: String {
        let total = max(0, Int(duration.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

#Preview {
    ConnectionsGameView()
        .modelContainer(for: MissedItem.self, inMemory: true)
}
