//
//  GameView.swift
//  Rounds
//
//  Created by Ali Mirza on 12/9/25.
//

import SwiftUI
import SwiftData
import Supabase

// MARK: - iPad Layout Support
extension View {
    /// Adds appropriate horizontal padding for iPad to create a centered layout with white space
    func adaptiveContentWidth() -> some View {
        self.modifier(AdaptiveContentWidthModifier())
    }
}

struct AdaptiveContentWidthModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if horizontalSizeClass == .regular {
            // iPad: Center content with max width and white space on sides
            HStack {
                Spacer()
                content
                    .frame(maxWidth: 600) // Comfortable reading width
                Spacer()
            }
        } else {
            // iPhone: Full width
            content
        }
    }
}

// MARK: - Case Context for Next Case Selection

enum CaseContext: Equatable {
    case daily
    case random
    case category(String)
}

struct GameView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var leaderboardProfiles: [LeaderboardProfile]
    @State private var currentCase: MedicalCase
    @State private var gameSession: GameSession
    @State private var currentGuess = ""
    @State private var showingResult = false
    @State private var resultMessage = ""
    @State private var showingStats = false
    @State private var suggestions: [String] = []
    @State private var showingSuggestions = false
    @State private var suppressNextSuggestionUpdate = false
    @State private var showingReport = false
    @State private var isEnteringDiagnosis = false
    @State private var showingLevelUp = false
    @State private var newLevel: MedicalTrainingLevel?
    @State private var showConfetti = false
    @State private var showingAchievementUnlock = false
    @State private var unlockedAchievement: Achievement?
    @State private var showingLeaderboardSetup = false
    @FocusState private var isTextFieldFocused: Bool
    @AppStorage("hideCategoryLabel") private var hideCategoryLabel = false
    @AppStorage("hasSeenLeaderboardPrompt") private var hasSeenLeaderboardPrompt = false
    /// True only for the case the player opened as today's daily. A case
    /// reached by swiping up afterwards is a regular case: it used to keep
    /// this flag, so it was saved as "daily", marked the daily done again and
    /// filed its Weak Spot under Daily Case.
    @State private var isDailyCase: Bool

    // MARK: - Swipe-to-Next-Case State
    @State private var swipeOffset: CGFloat = 0
    @State private var isTransitioning: Bool = false
    @State private var hasTriggeredThresholdHaptic = false
    @State private var showNoMoreCasesAlert = false
    @State private var showingPaywall = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set when opened from Past Dailies (Case History → Daily).
    @Environment(\.archiveDay) private var archiveDay

    // Swipe configuration
    private let swipeThreshold: CGFloat = 150
    private let velocityThreshold: CGFloat = 500
    private let maxDragDistance: CGFloat = 300

    // Context and next case provider
    @State private var caseContext: CaseContext
    /// The saved play this screen just finished, for the debrief to wait on.
    @State private var finishedEntryID: UUID?
    /// A replay from Case History: practice only, nothing is recorded (the
    /// replay screen promises "Your score won't be recorded", and the web
    /// treats replays the same way). It used to count in full.
    let isPractice: Bool
    /// A Training Ground review: practice (nothing above is recorded) whose
    /// grade goes to the review log, and whose swipe-up plays the next due
    /// case for free (reviews never count against FreeRandomPlays).
    let isReview: Bool
    /// "Back in N days" after a review.
    @State private var reviewBackInDays: Int?
    let onRequestNextCase: ((CaseContext, UUID) -> MedicalCase?)?
    /// Set when this case is one of today's Rounds Rx set (web `?rx=`).
    let rxTrait: TraitKey?
    /// play_events for the play on screen (PlayEventRecorder). Its id is also
    /// the saved play's id, so case_history joins play_events as on the web.
    @State private var attempt: PlayAttempt?
    /// The play on screen was picked up from a saved, unfinished one
    /// (CaseProgress): the player left this case mid-play earlier.
    @State private var resumedFromSave = false
    @Environment(\.dismiss) private var dismiss

    /// `p_play_mode` for record_case_play, matching the web's names.
    private var playMode: String {
        if isDailyCase { return "daily" }
        if archiveDay != nil { return "archive" }
        switch caseContext {
        case .daily: return "daily"
        case .random: return "random"
        case .category: return "browse"
        }
    }

    private var leaderboardProfile: LeaderboardProfile? {
        leaderboardProfiles.first
    }

    init(
        medicalCase: MedicalCase,
        isDailyCase: Bool = false,
        caseContext: CaseContext = .random,
        onRequestNextCase: ((CaseContext, UUID) -> MedicalCase?)? = nil,
        isPractice: Bool = false,
        isReview: Bool = false,
        rxTrait: TraitKey? = nil
    ) {
        self.isPractice = isPractice || isReview
        self.isReview = isReview
        self.rxTrait = rxTrait
        _currentCase = State(initialValue: medicalCase)
        _gameSession = State(initialValue: GameSession(caseID: medicalCase.id))
        _isDailyCase = State(initialValue: isDailyCase)
        _caseContext = State(initialValue: caseContext)
        self.onRequestNextCase = onRequestNextCase
        // case_started is sent from onAppear (startAttempt), once per case:
        // an init can run many times for one screen.
        // The saved play, if any, is also picked up in onAppear
        // (loadSavedProgress): the model context isn't available here.
    }

    private var rxPlan: RxPlan? { rxTrait.map(RoundsRx.plan) }

    // MARK: - Telemetry (same events and keys as rounds-web PlayCase.tsx)

    /// Opens the attempt for the case on screen and sends `case_started`.
    private func startAttempt() {
        guard attempt == nil else { return }
        let a = PlayAttempt(caseID: currentCase.id, mode: playMode,
                            difficulty: currentCase.difficulty, category: currentCase.category)
        attempt = a
        a.emit("case_started", [
            "hints_visible": .integer(gameSession.hintsRevealed),
            "second_look": .bool(false),
            "rx": rxTrait.map { .string($0.rawValue) } ?? .null,
            // A case left mid-play and opened again: the earlier attempt
            // ended as case_abandoned, and this one starts where it stopped.
            "resumed": .bool(resumedFromSave),
        ])
    }

    // MARK: - Saved progress (CaseProgress)

    /// Puts the saved, unfinished play of this case on screen, if the player
    /// left it mid-play before. Scored plays only: practice and reviews
    /// record nothing, so they keep their own throwaway play.
    private func loadSavedProgress() {
        guard !isPractice,
              gameSession.modelContext == nil,
              !CaseProgress.hasProgress(gameSession),
              let saved = CaseProgress.unfinished(caseID: currentCase.id, in: modelContext)
        else { return }
        gameSession = saved
        resumedFromSave = true
    }

    /// The play for a case swiped in: its saved one, else a fresh one.
    private func sessionForNextCase(_ nextCase: MedicalCase) -> GameSession {
        guard !isPractice else { return GameSession(caseID: nextCase.id) }
        return CaseProgress.session(for: nextCase.id, in: modelContext)
    }

    /// Saves the play after a clue or a guess, so leaving (or the app being
    /// killed) can never hand the player a fresh start on a scored case.
    private func saveProgress() {
        guard !isPractice else { return }
        CaseProgress.save(gameSession, in: modelContext)
    }

    /// Leaving mid-case is an abandon, as closing the page is on the web.
    private func abandonAttemptIfPlaying() {
        guard let a = attempt, !a.isEnded, gameSession.gameState == .playing else { return }
        a.end("case_abandoned", [
            "guesses_made": .integer(gameSession.guesses.count),
            "hints_visible": .integer(gameSession.hintsRevealed),
        ])
    }

    private func rxMet(won: Bool) -> Bool {
        guard let plan = rxPlan else { return false }
        let hints = won ? gameSession.hintsRevealedAtWin : gameSession.hintsRevealed
        return plan.met(RxPlay(wasCorrect: won, hintsUsed: hints, guessCount: gameSession.guesses.count))
    }
    
    var body: some View {
        ZStack(alignment: .bottom) {
            // Main content - full screen scrollable.
            // .ignoresSafeArea(.keyboard) keeps hints fully visible when the keyboard
            // is up; the inline input panel at the bottom handles its own positioning.
            ScrollView {
                VStack(spacing: 16) {
                    // Header
                    headerView
                        .padding(.horizontal)
                        .padding(.top, 12)

                    if isReview, gameSession.gameState == .playing {
                        ReviewBanner(caseID: currentCase.id)
                            .padding(.horizontal)
                    }
                    if let plan = rxPlan, gameSession.gameState == .playing {
                        RxBanner(plan: plan)
                            .padding(.horizontal)
                    }
                    if resumedFromSave, gameSession.gameState == .playing {
                        ResumedCaseNote(hints: gameSession.hintsRevealed,
                                        guesses: gameSession.guesses.count)
                            .padding(.horizontal)
                    }

                    // Hints Section
                    hintsSection
                        .padding(.horizontal)

                    // Previous Guesses
                    if !gameSession.guesses.isEmpty && gameSession.gameState == .playing {
                        previousGuessesSection
                            .padding(.horizontal)
                    }

                    // Result section if game is over
                    if gameSession.gameState != .playing {
                        resultSection
                            .padding(.horizontal)

                        // Swipe indicator at the very bottom
                        if onRequestNextCase != nil {
                            SwipeUpIndicator(progress: swipeProgress)
                                .padding(.top, 8)
                        }
                    }

                    // Add bottom padding to ensure content doesn't hide behind button
                    Spacer()
                        .frame(height: gameSession.gameState == .playing ? 100 : 40)
                }
                .adaptiveContentWidth() // Apply iPad-friendly centering
                .offset(y: swipeOffset)
            }
            // Apply swipe gesture to entire scroll view when game is complete
            .simultaneousGesture(
                gameSession.gameState != .playing && onRequestNextCase != nil
                    ? swipeUpGesture
                    : nil
            )
            .ignoresSafeArea(.keyboard, edges: .bottom)

            // Bottom action area — shows either the inline diagnosis input (when
            // the user is actively typing) or the regular floating action buttons.
            if gameSession.gameState == .playing {
                if isEnteringDiagnosis {
                    inlineDiagnosisInput
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    HStack(spacing: 12) {
                        // Primary Enter Diagnosis button (2/3 width, on left)
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                isEnteringDiagnosis = true
                            }
                            isTextFieldFocused = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "stethoscope")
                                    .font(.body)
                                Text(gameSession.hintsRevealed >= gameSession.maxHints ? "Make Final Guess" : "Enter Diagnosis")
                                    .fontWeight(.semibold)
                            }
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(gameSession.hintsRevealed >= gameSession.maxHints ? Color.orange : Color.blue)
                            .foregroundStyle(.white)
                            .cornerRadius(16)
                            .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)
                        }

                        // Reveal Hint button (1/3 width, on right, similar style)
                        if gameSession.canRevealHint() {
                            Button {
                                let before = gameSession.hintsRevealed
                                let guessesSoFar = gameSession.guesses.count
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                    gameSession.revealNextHint()
                                }
                                saveProgress()
                                HapticManager.shared.hintRevealed()

                                // Same event as the web (also sent to PostHog).
                                if gameSession.hintsRevealed > before {
                                    attempt?.emit("hint_revealed", [
                                        "hint_index": .integer(gameSession.hintsRevealed),
                                        "guesses_so_far": .integer(guessesSoFar),
                                    ])
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "lightbulb.fill")
                                        .font(.body)
                                    Text("Hint")
                                        .fontWeight(.semibold)
                                }
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .background(Color.orange)
                                .foregroundStyle(.white)
                                .cornerRadius(16)
                                .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)
                            }
                            .frame(width: 90)
                        }
                    }
                    .adaptiveContentWidth()
                    .padding(.horizontal)
                    .padding(.bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isEnteringDiagnosis)
        .navigationTitle(isReview ? "Training Ground" : "Rounds")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(
            ConfettiView(isActive: $showConfetti)
        )
        .overlay(alignment: .top) {
            if showingAchievementUnlock, let achievement = unlockedAchievement {
                AchievementUnlockToast(achievement: achievement)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 60)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: showingAchievementUnlock)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingStats = true
                } label: {
                    Image(systemName: "chart.bar.fill")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingReport = true
                } label: {
                    Image(systemName: "flag")
                }
            }
        }
        .onAppear {
            // Order matters: case_started reports the resumed clue count.
            loadSavedProgress()
            startAttempt()
        }
        .onChange(of: showingAchievementUnlock) { _, visible in
            AppStoreReviewManager.shared.isScreenBusy = { visible }
        }
        .onDisappear {
            AppStoreReviewManager.shared.isScreenBusy = { false }
            AppStoreReviewManager.shared.playerLeftResultScreen()
            abandonAttemptIfPlaying()
        }
        .sheet(isPresented: $showingStats) {
            StatsView()
        }
        .sheet(isPresented: $showingReport) {
            ReportCaseSheet(caseID: currentCase.id, caseTitle: currentCase.diagnosis)
        }
        .alert("Result", isPresented: $showingResult) {
            Button("OK") { }
        } message: {
            Text(resultMessage)
        }
        .sheet(isPresented: $showingPaywall) {
            RoundsPaywallView()
        }
        .alert(isReview ? "All caught up" : "Great job!", isPresented: $showNoMoreCasesAlert) {
            Button("OK") { }
        } message: {
            Text(isReview
                 ? "That's every case due today. They'll come back just before you'd forget them."
                 : "You've completed all available cases. Try a random case to keep practicing!")
        }
        .sheet(isPresented: $showingLevelUp) {
            if let level = newLevel {
                LevelUpView(level: level)
            }
        }
        .sheet(isPresented: $showingLeaderboardSetup) {
            // No score sync needed after joining: totals reach the board from
            // player_progress, which the post-game push already updated.
            LeaderboardProfileSetupView()
                .onAppear { hasSeenLeaderboardPrompt = true }
        }
    }
    
    // MARK: - Header View
    private var headerView: some View {
        HStack {
            Label("\(gameSession.guesses.count)/\(gameSession.maxGuesses)", systemImage: "brain.head.profile")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer()

            HStack(spacing: 6) {
                // Category label - can be hidden via Settings for harder gameplay
                if !hideCategoryLabel {
                    Text(currentCase.category)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.blue.opacity(0.15))
                        .foregroundStyle(.blue)
                        .cornerRadius(8)
                }

                // Difficulty badge — always visible
                DifficultyBadge(difficulty: currentCase.difficulty)
            }

            Spacer()

            Label("\(gameSession.hintsRevealed)/\(gameSession.maxHints)", systemImage: "lightbulb.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
    
    // MARK: - Hints Section
    private var hintsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Clinical Clues")
                .font(.headline)
            
            // Show revealed hints with bounds checking
            ForEach(0..<min(gameSession.hintsRevealed, currentCase.hints.count), id: \.self) { index in
                if index < currentCase.hints.count {
                    HintCard(
                        number: index + 1,
                        hint: currentCase.hints[index],
                        isRevealed: true
                    )
                }
            }
            
            // Show locked hints with bounds checking
            ForEach(gameSession.hintsRevealed..<currentCase.hints.count, id: \.self) { index in
                if index < currentCase.hints.count {
                    HintCard(
                        number: index + 1,
                        hint: "",
                        isRevealed: false
                    )
                }
            }
            
            // Final hint warning
            if gameSession.hintsRevealed >= gameSession.maxHints && gameSession.gameState == .playing {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("All hints revealed — next guess is your last!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            }
        }
    }
    
    // MARK: - Previous Guesses Section
    private var previousGuessesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Previous Guesses")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            
            ForEach(Array(gameSession.guesses.enumerated()), id: \.offset) { index, guess in
                HStack(spacing: 8) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                    Text(guess)
                        .font(.subheadline)
                    Spacer()
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(Color.red.opacity(0.08))
                .cornerRadius(8)
            }
        }
    }
    
    // MARK: - Result Section
    private var resultSection: some View {
        VStack(spacing: 12) {
            if gameSession.gameState == .won {
                VStack(spacing: 8) {
                    // Compact header with icon and text inline
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.green)
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Correct!")
                                .font(.title3)
                                .bold()
                            
                            // Tappable diagnosis - opens AMBOSS
                            DiagnosisLinkButton(diagnosis: currentCase.diagnosis, color: .green)
                        }
                    }
                    
                    // Compact stats row with hint visualization
                    HStack(spacing: 16) {
                        // Hint performance dots - show actual hints used, not display count
                        HintPerformanceView(hintsUsed: gameSession.hintsRevealedAtWin)
                        
                        Divider()
                            .frame(height: 24)
                        
                        // Stats
                        HStack(spacing: 16) {
                            VStack(spacing: 2) {
                                Text("\(gameSession.score)")
                                    .font(.subheadline)
                                    .bold()
                                Text("Score")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            
                            VStack(spacing: 2) {
                                Text("\(gameSession.guesses.count)")
                                    .font(.subheadline)
                                    .bold()
                                Text("Guesses")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            } else {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.red)
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Out of Guesses")
                                .font(.title3)
                                .bold()
                            
                            // Tappable diagnosis - opens AMBOSS
                            DiagnosisLinkButton(diagnosis: currentCase.diagnosis, color: .blue)
                        }
                    }
                    
                    if !currentCase.alternativeNames.isEmpty {
                        Text("Also: \(currentCase.alternativeNames.joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            
            if isReview, let days = reviewBackInDays {
                Label(days == 1 ? "Back tomorrow" : "Back in \(days) days", systemImage: "calendar.badge.clock")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.purple.opacity(0.12), in: Capsule())
                    .foregroundStyle(.purple)
                    .accessibilityLabel(days == 1 ? "This case comes back tomorrow" : "This case comes back in \(days) days")
            }

            if let plan = rxPlan {
                RxResultCard(plan: plan, met: rxMet(won: gameSession.gameState == .won)) { dismiss() }
            }

            // "Why did I miss that?" / "Why did I get it?", as on the web. A
            // one-line button that opens the debrief in its own scrolling
            // sheet: inline, a long debrief made the case too tall to read
            // without fighting the swipe up to the next case.
            if !isPractice {
                CaseDebriefButton(caseID: currentCase.id, entryID: finishedEntryID,
                                  won: gameSession.gameState == .won, diagnosis: currentCase.diagnosis)
                    .id(finishedEntryID ?? currentCase.id)
            }

            // Study nudge: for losses, surface the case history + quick resource links
            // immediately while the learning moment is hot. (Practice plays
            // aren't added to Case History, so they don't say so.)
            if gameSession.gameState != .won && !isPractice {
                studyNudgeCard
            }

            // Share buttons
            ShareResultButton(
                won: gameSession.gameState == .won,
                diagnosis: currentCase.diagnosis,
                guessCount: gameSession.guesses.count,
                hintsUsed: gameSession.gameState == .won ? gameSession.hintsRevealedAtWin : gameSession.hintsRevealed,
                score: gameSession.score,
                isDailyCase: isDailyCase,
                caseID: isDailyCase ? nil : currentCase.id.uuidString
            )

            // Story card — teases 1-2 hints and challenges friends to guess
            SocialShareButton(
                firstHint: currentCase.hints.first ?? "",
                secondHint: currentCase.hints.count > 1 ? currentCase.hints[1] : nil,
                category: currentCase.category,
                score: gameSession.score,
                won: gameSession.gameState == .won,
                isDailyCase: isDailyCase,
                caseID: isDailyCase ? nil : currentCase.id.uuidString
            )

            // Hint about AMBOSS link
            Text("Tap diagnosis to learn more on AMBOSS")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color(.systemGray6))
        .cornerRadius(14)
    }

    // MARK: - Study Nudge (post-loss)

    /// Compact nudge shown after a loss. Stays small so the swipe-up CTA stays visible.
    private var studyNudgeCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "books.vertical.fill")
                .font(.subheadline)
                .foregroundStyle(.blue)
            Text("Added to your **Case History** study list")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.blue.opacity(0.15), lineWidth: 1)
        )
        .cornerRadius(10)
    }

    // MARK: - Inline Diagnosis Input
    private var inlineDiagnosisInput: some View {
        VStack(spacing: 0) {
            // Suggestions panel — floats above the input bar
            if showingSuggestions && !suggestions.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(suggestions.prefix(6), id: \.self) { suggestion in
                            Button {
                                suppressNextSuggestionUpdate = true
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                    currentGuess = suggestion
                                    showingSuggestions = false
                                    suggestions = []
                                }
                            } label: {
                                HStack {
                                    Text(suggestion)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "arrow.up.left")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 16)
                        }
                    }
                }
                .frame(maxHeight: 220)
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(.separator), lineWidth: 0.5)
                )
                .padding(.horizontal)
                .padding(.bottom, 6)
            }

            // Input bar
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "stethoscope")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField(
                        gameSession.hintsRevealed >= gameSession.maxHints ? "Final answer..." : "Type diagnosis...",
                        text: $currentGuess
                    )
                    .focused($isTextFieldFocused)
                    .autocapitalization(.words)
                    .disableAutocorrection(true)
                    .onChange(of: currentGuess) { _, newValue in
                        if suppressNextSuggestionUpdate {
                            suppressNextSuggestionUpdate = false
                            return
                        }
                        updateSuggestions(for: newValue)
                    }
                    .onSubmit {
                        guard !currentGuess.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        submitGuess()
                        isEnteringDiagnosis = false
                        isTextFieldFocused = false
                    }
                    if !currentGuess.isEmpty {
                        Button {
                            currentGuess = ""
                            suggestions = []
                            showingSuggestions = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(10)

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        isEnteringDiagnosis = false
                    }
                    isTextFieldFocused = false
                    currentGuess = ""
                    suggestions = []
                    showingSuggestions = false
                } label: {
                    Text("Cancel")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button {
                    submitGuess()
                    isEnteringDiagnosis = false
                    isTextFieldFocused = false
                } label: {
                    Text(gameSession.hintsRevealed >= gameSession.maxHints ? "Final!" : "Submit")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            currentGuess.trimmingCharacters(in: .whitespaces).isEmpty
                                ? Color.gray
                                : (gameSession.hintsRevealed >= gameSession.maxHints ? Color.orange : Color.blue)
                        )
                        .foregroundStyle(.white)
                        .cornerRadius(10)
                }
                .disabled(currentGuess.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.regularMaterial)
            .clipShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: 16,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 16,
                    style: .continuous
                )
            )
            .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: -2)
        }
    }

    // MARK: - Swipe Progress
    private var swipeProgress: CGFloat {
        min(1, abs(swipeOffset) / swipeThreshold)
    }

    // MARK: - Swipe Gesture
    private var swipeUpGesture: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .local)
            .onChanged { value in
                // Only allow upward swipes (negative translation) when game is complete
                guard gameSession.gameState != .playing else { return }
                guard onRequestNextCase != nil else { return }
                guard !isTransitioning else { return }
                guard value.translation.height < 0 else { return }

                let translation = min(0, max(-maxDragDistance, value.translation.height * 0.8))
                swipeOffset = translation

                // Haptic feedback at threshold crossing
                if abs(translation) > swipeThreshold && !hasTriggeredThresholdHaptic {
                    HapticManager.shared.swipeThresholdCrossed()
                    hasTriggeredThresholdHaptic = true
                } else if abs(translation) < swipeThreshold && hasTriggeredThresholdHaptic {
                    hasTriggeredThresholdHaptic = false
                }
            }
            .onEnded { value in
                guard gameSession.gameState != .playing else { return }
                guard onRequestNextCase != nil else { return }
                guard !isTransitioning else { return }

                hasTriggeredThresholdHaptic = false
                let translation = value.translation.height
                let velocity = value.predictedEndTranslation.height - translation

                // Determine if should complete transition
                let shouldComplete = abs(translation) > swipeThreshold ||
                                     abs(velocity) > velocityThreshold

                if shouldComplete && translation < 0 {
                    completeSwipeTransition()
                } else {
                    snapBack()
                }
            }
    }

    // MARK: - Swipe Transition
    private func completeSwipeTransition() {
        // The next case is a random or library case: Pro, or one of a free
        // player's daily random plays (FreeRandomPlays). Swiping up used to
        // hand free players unlimited cases.
        // Training Ground reviews are free for everyone and skip that gate.
        let isPro = SubscriptionManager.shared.isProUser
        guard isReview || FreeRandomPlays.canPlay(isPro: isPro) else {
            snapBack()
            showingPaywall = true
            return
        }
        guard let nextCaseProvider = onRequestNextCase,
              let nextCase = nextCaseProvider(caseContext, currentCase.id) else {
            snapBack()
            showNoMoreCasesAlert = true
            return
        }
        if !isReview { FreeRandomPlays.recordPlay(isPro: isPro) }

        // The result screen is going away. A scheduled review ask stops here
        // so it cannot appear on the next case.
        AppStoreReviewManager.shared.playerLeftResultScreen()

        isTransitioning = true
        HapticManager.shared.swipeTransitionStart()

        // The next case is a new attempt (opened once it's on screen).
        abandonAttemptIfPlaying()
        attempt = nil

        // Track swipe to next case
        AnalyticsManager.shared.track("swipe_to_next_case", properties: [
            "from_case_id": currentCase.id.uuidString,
            "to_case_id": nextCase.id.uuidString,
            "context": String(describing: caseContext)
        ])

        if reduceMotion {
            // Accessibility: Use crossfade instead of slide
            withAnimation(.easeInOut(duration: 0.3)) {
                currentCase = nextCase
                gameSession = sessionForNextCase(nextCase)
                markAsRegularCase()
                swipeOffset = 0
                isTransitioning = false
            }
            HapticManager.shared.newCaseArrived()
        } else {
            // Step 1: Slide current view up and out
            withAnimation(.easeIn(duration: 0.2)) {
                swipeOffset = -UIScreen.main.bounds.height
            }

            // Step 2: Reset state and prepare new case
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                currentCase = nextCase
                gameSession = sessionForNextCase(nextCase)
                markAsRegularCase()
                swipeOffset = UIScreen.main.bounds.height * 0.3 // Position slightly below

                // Step 3: Slide new view up into place
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                    swipeOffset = 0
                    isTransitioning = false
                }

                // Haptic for new case arrival
                HapticManager.shared.newCaseArrived()
            }
        }
    }

    /// The next case after a swipe is never the daily.
    private func markAsRegularCase() {
        finishedEntryID = nil
        reviewBackInDays = nil
        resumedFromSave = gameSession.modelContext != nil && gameSession.gameState == .playing
        isDailyCase = false
        if caseContext == .daily { caseContext = .random }
        // The swiped-in case is on screen now: open its attempt.
        startAttempt()
    }

    private func snapBack() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
            swipeOffset = 0
        }
        HapticManager.shared.swipeSnapBack()
    }
    
    // MARK: - Helper Methods
    private func submitGuess() {
        let trimmedGuess = currentGuess.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedGuess.isEmpty else { return }
        
        // Check for duplicate guess
        let normalizedGuess = trimmedGuess.lowercased()
        let isDuplicate = gameSession.guesses.contains { existingGuess in
            existingGuess.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == normalizedGuess
        }
        
        if isDuplicate {
            attempt?.emit("guess_rejected", ["guess": .text(trimmedGuess), "reason": .string("duplicate")])
            HapticManager.shared.incorrectGuess()
            resultMessage = "You've already guessed '\(trimmedGuess)'. Try a different diagnosis."
            showingResult = true
            return
        }
        
        let isCorrect = currentCase.isCorrectDiagnosis(trimmedGuess)
        let previousGuessCount = gameSession.guesses.count
        
        let isFinalChance = gameSession.hintsRevealed >= gameSession.maxHints && gameSession.gameState == .playing
        
        // Track diagnosis submission
        AnalyticsManager.shared.track("diagnosis_submitted", properties: [
            "case_id": currentCase.id.uuidString,
            "guess": trimmedGuess,
            "is_correct": isCorrect,
            "guess_number": previousGuessCount + 1,
            "hints_revealed": gameSession.hintsRevealed,
            "is_daily": isDailyCase
        ])

        // play_events, keyed as the web's: indexes and clue counts are the
        // values before this guess lands.
        if gameSession.gameState == .playing, let a = attempt {
            if let prev = gameSession.guesses.last {
                a.emit("answer_changed", [
                    "from": .text(prev), "to": .text(trimmedGuess),
                    "guess_index": .integer(previousGuessCount),
                ])
            }
            a.emit("guess_submitted", [
                "guess": .text(trimmedGuess),
                "guess_index": .integer(previousGuessCount),
                "correct": .bool(isCorrect),
                "hints_visible": .integer(gameSession.hintsRevealed),
                "picked_suggestion": .bool(suggestions.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedGuess
                }),
                "confidence": .null,
                "matches_suspect": .null,
            ])
        }

        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            gameSession.makeGuess(trimmedGuess, isCorrect: isCorrect)
        }
        saveProgress()
        
        // Only update stats if the guess was actually added (not a duplicate)
        if gameSession.guesses.count > previousGuessCount {
            if isCorrect {
                HapticManager.shared.correctGuess()
                resultMessage = "Correct! You diagnosed \(currentCase.diagnosis) in \(gameSession.guesses.count) guess(es)!"
                
                // Trigger confetti!
                showConfetti = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    showConfetti = false
                }
                
                updateStats(won: true)
            } else if gameSession.gameState == .lost {
                HapticManager.shared.incorrectGuess()
                resultMessage = "Game Over! The correct diagnosis was \(currentCase.diagnosis)."
                updateStats(won: false)
            } else {
                // Incorrect but game continues
                HapticManager.shared.incorrectGuess()
                // Auto-reveal next hint with haptic
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    HapticManager.shared.hintRevealed()
                }
            }
        }
        
        if !isCorrect && isFinalChance {
            resultMessage = "Final guess incorrect. The correct diagnosis was \(currentCase.diagnosis)."
        }
        
        currentGuess = ""
        showingSuggestions = false
    }
    
    private func updateSuggestions(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            showingSuggestions = false
            return
        }
        // Use centralized lexicon for autocomplete
        suggestions = DiagnosisLexicon.suggestions(matching: trimmed)
        showingSuggestions = !suggestions.isEmpty
    }
    
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    
    /// `case_completed` (and, for an Rx case, `rx_case_completed`), with the
    /// web's keys. Mechanics the phone doesn't have yet (second look, suspect
    /// pin, confidence) send the values the web sends when they're unused.
    private func endAttemptCompleted(won: Bool) {
        guard let a = attempt, !a.isEnded else { return }
        let hintsUsed = won ? gameSession.hintsRevealedAtWin : gameSession.hintsRevealed
        let guessCount = gameSession.guesses.count
        a.end("case_completed", [
            "won": .bool(won),
            "guess_count": .integer(guessCount),
            "hints_used": .integer(hintsUsed),
            "score": .integer(won ? gameSession.score : 0),
            "second_look": .bool(false),
            "suspect_pinned": .bool(false),
            "suspect_correct": .null,
            "calibration": .null,
            "rx": rxTrait.map { .string($0.rawValue) } ?? .null,
        ])
        if let rxTrait {
            a.emit("rx_case_completed", [
                "trait": .string(rxTrait.rawValue),
                "won": .bool(won),
                "met": .bool(rxMet(won: won)),
                "hints_used": .integer(hintsUsed),
                "guess_count": .integer(guessCount),
            ])
        }
    }

    private func updateStats(won: Bool) {
        // Close the play-tracking attempt for every finished case, reviews and
        // practice included, as the web's PlayCase does.
        endAttemptCompleted(won: won)
        if isReview {
            let hints = won ? gameSession.hintsRevealedAtWin : gameSession.hintsRevealed
            reviewBackInDays = TrainingGround.recordReview(
                caseID: currentCase.id, won: won, guessCount: gameSession.guesses.count,
                hintsUsed: hints, context: modelContext)
            return
        }
        if isPractice {
            AnalyticsManager.shared.track("practice_replay_finished", properties: [
                "case_id": currentCase.id.uuidString, "won": won,
            ])
            return
        }
        let isPro = SubscriptionManager.shared.hasProAccess()
        
        // Use the actual hints revealed at win time for stats, not the display count
        let actualHintsUsed = won ? gameSession.hintsRevealedAtWin : gameSession.hintsRevealed
        
        // Fetch or create player stats
        let descriptor = FetchDescriptor<PlayerStats>()
        var reviewStreak = 0
        if let stats = try? modelContext.fetch(descriptor).first {
            // Check level before adding score
            let oldLevel = stats.trainingLevel
            
            stats.recordGame(won: won, guessCount: gameSession.guesses.count, score: gameSession.score, isPro: isPro)

            // Mirror to the account immediately. Syncing only on launch and on
            // backgrounding meant finishing a case and then checking the web
            // showed nothing until the app happened to be backgrounded — which
            // is the opposite of the expected order, since people check the web
            // *because* they just did something. force: true bypasses the
            // debounce; the server merge is idempotent so an extra call is
            // cheap.
            Task { await ProgressSyncManager.shared.pushIfPossible(force: true) }

            // Check if level changed
            let newLevelData = stats.trainingLevel
            if newLevelData.rank != oldLevel.rank || newLevelData.level != oldLevel.level {
                newLevel = newLevelData
                // Delay showing level up until after game completion
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    showingLevelUp = true
                }
            }
            
            // Mark daily case as completed
            if isDailyCase {
                stats.markDailyCaseCompleted()
            }
            
            reviewStreak = stats.currentStreak

            // Check for streak milestones. A loss stores the milestone and the
            // ask waits for the next win.
            if stats.currentStreak % 7 == 0 && stats.currentStreak > 0 {
                AnalyticsManager.shared.trackStreakMilestone(streak: stats.currentStreak)
                AppStoreReviewManager.shared.streakAchieved(stats.currentStreak, won: won)
            }
            
            // Check achievements
            checkAchievements(stats: stats, won: won, hintsUsed: actualHintsUsed)

            // Rebuild reminders now that today counts as played (any case).
            SmartNotificationManager.shared.refreshReminders(stats: stats)
            SmartNotificationManager.shared.askAfterFirstCaseIfNeeded(stats: stats)
        } else {
            let newStats = PlayerStats()
            newStats.recordGame(won: won, guessCount: gameSession.guesses.count, score: gameSession.score, isPro: isPro)
            reviewStreak = newStats.currentStreak

            // Mark daily case as completed
            if isDailyCase {
                newStats.markDailyCaseCompleted()
            }

            modelContext.insert(newStats)

            // Check achievements for new stats
            checkAchievements(stats: newStats, won: won, hintsUsed: actualHintsUsed)

            SmartNotificationManager.shared.refreshReminders(stats: newStats)
            SmartNotificationManager.shared.askAfterFirstCaseIfNeeded(stats: newStats)
        }
        
        // Save to case history - use actual hints used
        let historyEntry = CaseHistoryEntry(
            caseID: currentCase.id,
            diagnosis: currentCase.diagnosis,
            category: currentCase.category,
            difficulty: currentCase.difficulty,
            wasCorrect: won,
            guessCount: gameSession.guesses.count,
            score: gameSession.score,
            hintsUsed: actualHintsUsed,
            guesses: gameSession.guesses,
            wasDailyCase: isDailyCase
        )
        // Same id as the attempt, as on the web (entryId = attempt.id), so
        // case_history.attempt_id joins this play's play_events.
        if let attempt { historyEntry.id = attempt.id }
        modelContext.insert(historyEntry)
        finishedEntryID = historyEntry.id

        // Weak Spots log, by the server's rule (record_case_play) so the web
        // and the phone list the same items: every loss, plus wins that
        // needed help (an extra clue, a 4th+ guess, or every clue).
        let neededHelp = won && (actualHintsUsed >= 2 || gameSession.guesses.count >= 4)
        var miss: MissedItem?
        if !won || neededHelp {
            miss = MistakeLog.record(modelContext,
                                     source: isDailyCase ? .dailyCase : (caseContext == .random ? .randomCase : .browseCase),
                                     topic: currentCase.category,
                                     item: currentCase.diagnosis,
                                     detail: neededHelp ? "needed_help" : "")
        }

        try? modelContext.save()

        // Hand the case to the server's referee before any sync runs (the
        // push Task above starts after this function returns).
        CasePlayRecorder.shared.enqueue(entry: historyEntry, playMode: playMode, miss: miss)
        
        // PostHog's case_completed now comes from the play_events attempt
        // (endAttemptCompleted), in the web's shape, so it isn't sent twice.

        // perfect_score only fires when hintsUsed == 1. This call keeps the
        // default of 5, so that branch stays unreachable. Left that way on purpose.
        AppStoreReviewManager.shared.gameCompleted(won: won, streak: reviewStreak)

        // Leaderboard: invite players who haven't joined, after an early win.
        //
        // Scores need no push from here any more (the board reads totals that
        // sync_progress already updated). The invite used to fire only on the
        // very first win and mark itself seen before presenting. If anything
        // else was on screen at that moment (a perfect first game reaches 500
        // and levels the player up, a sheet that this one can't present over)
        // SwiftUI dropped it, and the invite never came back. Now it is marked seen only when it actually
        // appears (see the sheet's onAppear), skips a turn when another sheet
        // is up, and tries again on the next few wins.
        if won, leaderboardProfile == nil, !hasSeenLeaderboardPrompt {
            let statsDescriptor = FetchDescriptor<PlayerStats>()
            if let currentStats = try? modelContext.fetch(statsDescriptor).first,
               (1...5).contains(currentStats.gamesWon) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    guard !showingLevelUp, !showingLeaderboardSetup else { return }
                    showingLeaderboardSetup = true
                }
            }
        }
    }
    
    private func checkAchievements(stats: PlayerStats, won: Bool, hintsUsed: Int) {
        // Fetch or create achievement progress
        let progressDescriptor = FetchDescriptor<AchievementProgress>()
        let progress: AchievementProgress
        
        if let existingProgress = try? modelContext.fetch(progressDescriptor).first {
            progress = existingProgress
        } else {
            progress = AchievementProgress()
            modelContext.insert(progress)
        }
        
        // Check achievements - use the actual hints used
        let newlyUnlocked = AchievementManager.shared.checkAchievements(
            stats: stats,
            progress: progress,
            lastGameWon: won,
            lastGameHints: hintsUsed,
            lastGameScore: gameSession.score,
            lastGameCategory: currentCase.category,
            wasDailyCase: isDailyCase,
            modelContext: modelContext
        )
        
        // Show first unlocked achievement
        if let firstUnlocked = newlyUnlocked.first {
            unlockedAchievement = firstUnlocked
            
            // Delay showing achievement until after other animations
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                showingAchievementUnlock = true
                HapticManager.shared.achievementUnlocked()
                
                // Auto-hide after 3 seconds
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    withAnimation {
                        showingAchievementUnlock = false
                    }
                }
            }
        }
    }
}

// MARK: - Hint Card
/// Shown on a case the player left mid-play and opened again, so the clues
/// and spent guesses read as theirs rather than a glitch.
struct ResumedCaseNote: View {
    let hints: Int
    let guesses: Int

    private var detail: String {
        let clues = hints == 1 ? "1 clue" : "\(hints) clues"
        switch guesses {
        case 0: return "\(clues) showing"
        case 1: return "\(clues) showing, 1 guess used"
        default: return "\(clues) showing, \(guesses) guesses used"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.uturn.forward.circle.fill")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 1) {
                Text("Picking up where you left off")
                    .font(.caption.weight(.semibold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct HintCard: View {
    let number: Int
    let hint: String
    let isRevealed: Bool
    
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.subheadline)
                .fontWeight(.semibold)
                .frame(width: 28, height: 28)
                .background(isRevealed ? Color.blue : Color.gray)
                .foregroundStyle(.white)
                .clipShape(Circle())
            
            if isRevealed {
                Text(hint)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.gray)
                    Text("Locked")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
        }
        .padding(12)
        .background(isRevealed ? Color.blue.opacity(0.08) : Color.gray.opacity(0.05))
        .cornerRadius(10)
    }
}

// MARK: - Compact Hint Card
struct CompactHintCard: View {
    let number: Int
    let hint: String
    let isRevealed: Bool
    
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(.caption)
                .fontWeight(.semibold)
                .frame(width: 20, height: 20)
                .background(isRevealed ? Color.blue : Color.gray)
                .foregroundStyle(.white)
                .clipShape(Circle())
            
            if isRevealed {
                Text(hint)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.gray)
                    Text("Locked")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
        }
        .padding(8)
        .background(isRevealed ? Color.blue.opacity(0.08) : Color.gray.opacity(0.05))
        .cornerRadius(8)
    }
}

#Preview {
    NavigationStack {
        GameView(medicalCase: CaseLibrary.getSampleCases()[0])
            .modelContainer(for: [GameSession.self, PlayerStats.self], inMemory: true)
    }
}

// MARK: - Level Up Celebration View
struct LevelUpView: View {
    @Environment(\.dismiss) private var dismiss
    let level: MedicalTrainingLevel
    
    var body: some View {
        ZStack {
            // Background
            Color.black.opacity(0.4)
                .ignoresSafeArea()
            
            // Card
            VStack(spacing: 24) {
                // Celebration Icon
                ZStack {
                    Circle()
                        .fill(colorForString(level.color).opacity(0.2))
                        .frame(width: 120, height: 120)
                    
                    Image(systemName: level.icon)
                        .font(.system(size: 60))
                        .foregroundStyle(colorForString(level.color))
                }
                .overlay(
                    Image(systemName: "sparkles")
                        .font(.system(size: 30))
                        .foregroundStyle(.yellow)
                        .offset(x: -50, y: -50)
                        .rotationEffect(.degrees(-15))
                )
                .overlay(
                    Image(systemName: "sparkles")
                        .font(.system(size: 20))
                        .foregroundStyle(.yellow)
                        .offset(x: 50, y: -40)
                        .rotationEffect(.degrees(15))
                )
                
                VStack(spacing: 8) {
                    Text("Level Up!")
                        .font(.title)
                        .fontWeight(.bold)
                    
                    Text(level.displayTitle)
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundStyle(colorForString(level.color))
                    
                    Text(level.title)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                
                // Congratulations message
                Text(getCongratulatoryMessage(for: level))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                
                // Continue button
                Button {
                    dismiss()
                } label: {
                    Text("Continue")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(colorForString(level.color))
                        .foregroundStyle(.white)
                        .cornerRadius(12)
                }
                .padding(.horizontal)
            }
            .padding(32)
            .background(Color(.systemBackground))
            .cornerRadius(24)
            .shadow(radius: 20)
            .padding(.horizontal, 40)
        }
    }
    
    private func getCongratulatoryMessage(for level: MedicalTrainingLevel) -> String {
        switch level.rank {
        case "MS1", "MS2":
            return "You're building a strong foundation in medical knowledge!"
        case "MS3", "MS4":
            return "Your clinical reasoning skills are developing nicely!"
        case "Intern":
            return "You're handling cases like a true intern! Keep it up!"
        case "Resident":
            return "Your diagnostic skills are at resident level! Impressive!"
        case "Fellow":
            return "You're specializing in excellence! Outstanding work!"
        case "Attending":
            return "You're diagnosing like an attending physician! Exceptional!"
        case "Chief":
            return "Leadership level achieved! You're a medical expert!"
        case "Legend":
            return "You're a true medical legend! Simply outstanding!"
        default:
            return "Amazing progress! Keep learning and growing!"
        }
    }
    
    private func colorForString(_ colorString: String) -> Color {
        switch colorString {
        case "cyan": return .cyan
        case "blue": return .blue
        case "green": return .green
        case "purple": return .purple
        case "indigo": return .indigo
        case "orange": return .orange
        case "red": return .red
        case "yellow": return .yellow
        case "pink": return .pink
        case "mint": return .mint
        case "teal": return .teal
        default: return .blue
        }
    }
}

// MARK: - Confetti View
struct ConfettiView: View {
    @Binding var isActive: Bool
    @State private var confettiPieces: [ConfettiPiece] = []
    
    var body: some View {
        ZStack {
            ForEach(confettiPieces) { piece in
                ConfettiPieceView(piece: piece)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onChange(of: isActive) { oldValue, newValue in
            if newValue {
                generateConfetti()
            } else {
                confettiPieces.removeAll()
            }
        }
    }
    
    private func generateConfetti() {
        let colors: [Color] = [.red, .blue, .green, .yellow, .orange, .pink, .purple, .cyan]
        confettiPieces = (0..<100).map { _ in
            ConfettiPiece(
                color: colors.randomElement()!,
                x: CGFloat.random(in: 0...UIScreen.main.bounds.width),
                y: -50,
                rotation: Double.random(in: 0...360),
                scale: CGFloat.random(in: 0.5...1.0)
            )
        }
    }
}
struct ConfettiPiece: Identifiable {
    let id = UUID()
    let color: Color
    let x: CGFloat
    let y: CGFloat
    let rotation: Double
    let scale: CGFloat
}

struct ConfettiPieceView: View {
    let piece: ConfettiPiece
    @State private var yOffset: CGFloat = 0
    @State private var rotationAmount: Double = 0
    
    var body: some View {
        Circle()
            .fill(piece.color)
            .frame(width: 10 * piece.scale, height: 10 * piece.scale)
            .rotationEffect(.degrees(rotationAmount))
            .position(x: piece.x, y: piece.y + yOffset)
            .onAppear {
                withAnimation(
                    .easeIn(duration: Double.random(in: 1.5...3.0))
                ) {
                    yOffset = UIScreen.main.bounds.height + 100
                    rotationAmount = Double.random(in: 360...1080)
                }
            }
    }
}

// MARK: - Difficulty Badge

struct DifficultyBadge: View {
    let difficulty: Int

    private var label: String {
        switch difficulty {
        case 1: return "Easy"
        case 2: return "Medium"
        case 3: return "Hard"
        case 4: return "Expert"
        default: return "Legendary"
        }
    }

    private var color: Color {
        switch difficulty {
        case 1: return .green
        case 2: return .blue
        case 3: return .orange
        case 4: return .red
        default: return .purple
        }
    }

    var body: some View {
        Text(label)
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .cornerRadius(8)
    }
}

// MARK: - Diagnosis Link Button

/// Tappable diagnosis that opens AMBOSS search
struct DiagnosisLinkButton: View {
    let diagnosis: String
    var color: Color = .blue
    
    private var ambossURL: URL? {
        let query = diagnosis.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? diagnosis
        return URL(string: "https://next.amboss.com/us/search?q=\(query)")
    }
    
    var body: some View {
        Button {
            if let url = ambossURL {
                UIApplication.shared.open(url)
            }
        } label: {
            HStack(spacing: 6) {
                Text(diagnosis)
                    .font(.body)
                    .bold()
                
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
            }
            .foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Hint Performance View
/// Visual representation of how many hints were needed
struct HintPerformanceView: View {
    let hintsUsed: Int
    let maxHints: Int = 5
    
    private var performanceEmoji: String {
        switch hintsUsed {
        case 1: return "🔥"
        case 2: return "⭐️"
        case 3: return "✨"
        case 4: return "👍"
        case 5: return "✅"
        default: return "✅"
        }
    }
    
    private var performanceColor: Color {
        switch hintsUsed {
        case 1: return .orange
        case 2: return .yellow
        case 3: return .green
        case 4: return .blue
        default: return .purple
        }
    }
    
    var body: some View {
        HStack(spacing: 4) {
            // Dots visualization (compact)
            HStack(spacing: 4) {
                ForEach(0..<maxHints, id: \.self) { index in
                    Circle()
                        .fill(index < hintsUsed ? performanceColor : Color(.systemGray4))
                        .frame(width: 10, height: 10)
                        .scaleEffect(index < hintsUsed ? 1.0 : 0.8)
                }
            }
            
            Text(performanceEmoji)
                .font(.caption)
        }
    }
}


