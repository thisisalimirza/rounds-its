//
//  ContentView.swift
//  Rounds
//
//  Created by Ali Mirza on 12/9/25.
//

import SwiftUI
import SwiftData
import UserNotifications

/// Identifiable wrapper so a condition name can drive `.sheet(item:)`.
private struct OpenScript: Identifiable {
    let condition: String
    var id: String { condition }
}

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    #if DEBUG
    // Design previews opened by launch arguments; dismissible like any sheet.
    @State private var debugDebriefPreview = ProcessInfo.processInfo.arguments.contains("-debriefPreview")
    @State private var debugScriptPreview = ProcessInfo.processInfo.arguments.contains("-scriptBuildingPreview")
    @State private var debugParityPreview = WebParityPreview.requested
    #endif
    @Query private var playerStats: [PlayerStats]
    @Query private var achievementProgressList: [AchievementProgress]
    /// Only read to name the user's school in the securing prompt — "your place
    /// at Downstate" is a stake; "your leaderboard rank" is a feature name.
    @Query private var leaderboardProfiles: [LeaderboardProfile]
    @Query(filter: #Predicate<CaseHistoryEntry> { entry in entry.wasCorrect == false })
    private var missedCaseEntries: [CaseHistoryEntry]
    @State private var currentCase: MedicalCase?
    @State private var isDailyCase = false
    @State private var showingGame = false
    @State private var showingStats = false // streak pill and the Progress tab's card
    @State private var showingAbout = false
    @State private var showingCaseBrowser = false
    @State private var showingFeedback = false
    @State private var showingPracticeExams = false
    @State private var showingDailyCompleteAlert = false
    @State private var showingPaywall = false
    @State private var showingConfetti = false
    #if DEBUG
    @State private var showingDebugMenu = false
    #endif
    @State private var showingCaseHistory = false
    @State private var showingAchievements = false
    @State private var showingCategoryAnalytics = false
    @State private var showingLeaderboard = false
    @State private var showingGameModes = false
    @State private var showingCalculators = false
    @State private var showingDifferential = false
    @State private var showingIllnessScripts = false
    @State private var showingShelfPrep = Shelf.usesSampleData
    @State private var showingWeakSpots = false
    /// Opens at launch with sample data under `-trainingGroundSample` (DEBUG).
    @State private var showingTrainingGround = TrainingGround.isSampleMode
    @State private var showingInviteRedeem = false
    @State private var inviteCodeToRedeem: String?
    @State private var showingSecureAccount = false
    #if DEBUG
    private static var demoPlayer: Bool { DemoPlayer.requested }
    #else
    private static let demoPlayer = false
    #endif
    @State private var securePromptReasonValue: AccountManager.SecurePromptReason = .generic
    @State private var selectedTab: HomeTab = .play
    @State private var showingFreezeSaved = false
    @State private var freezeSavedDays = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingWhatsNew = false
    @State private var showingRoadmap = false
    @StateObject private var whatsNewManager = WhatsNewManager.shared

    private var subscriptionManager: SubscriptionManager { SubscriptionManager.shared }
    private var differentialAccess: DifferentialAccessManager { DifferentialAccessManager.shared }

    private var stats: PlayerStats {
        if let existingStats = playerStats.first {
            return existingStats
        } else {
            let newStats = PlayerStats()
            modelContext.insert(newStats)
            try? modelContext.save()
            return newStats
        }
    }

    private var hasPlayedDailyToday: Bool {
        stats.hasPlayedDailyCaseToday()
    }

    /// Spends a streak freeze if one covers a missed day, and zeroes a streak
    /// that is already broken, so the pill never shows a stale number.
    /// Waits until Pro status is known: at launch every paying user briefly
    /// reads as free, and acting then is what used to eat their freezes.
    /// Runs on launch, when Pro status arrives, and on return to foreground;
    /// it is idempotent, so the sheet appears only when a freeze is spent.
    private func refreshStreakIfReady() {
        guard subscriptionManager.entitlementsKnown,
              let stats = playerStats.first else { return }
        let before = (stats.currentStreak, stats.streakFreezesAvailable, stats.lastPlayedDate)
        let used = stats.refreshStreakForToday(isPro: subscriptionManager.hasProAccess())
        let after = (stats.currentStreak, stats.streakFreezesAvailable, stats.lastPlayedDate)
        guard before != after else { return }

        try? modelContext.save()
        Task { await ProgressSyncManager.shared.pushIfPossible(force: true) }
        if used > 0 {
            freezeSavedDays = used
            showingFreezeSaved = true
            AnalyticsManager.shared.track("streak_freeze_used", properties: [
                "days_saved": used, "streak": stats.currentStreak,
            ])
        }
    }

    private var achievementBadgeText: String {
        let unlockedCount = achievementProgressList.first?.unlockedAchievements.count ?? 0
        let totalCount = Achievement.allCases.count
        return "\(unlockedCount)/\(totalCount)"
    }

    /// The recommended version whose "update available" bar was closed.
    @AppStorage("dismissedUpdatePrompt") private var dismissedUpdatePrompt = ""

    var body: some View {
        NavigationStack {
            ZStack {
                // Adaptive gradient background (light/dark mode)
                LinearGradient(
                    colors: [Color.blue.opacity(0.1), Color.purple.opacity(0.1)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                VStack(spacing: 0) {
                    // MARK: - Compact Header
                    HStack {
                        // Logo + Title — fixed size so right-side pills can't squeeze it
                        HStack(spacing: 10) {
                            AnimatedLogo()

                            Text("Rounds")
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [.blue, .purple],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                #if DEBUG
                                .onTapGesture(count: 3) {
                                    showingDebugMenu = true
                                }
                                #endif

                            if subscriptionManager.hasProAccess() {
                                ProBadge(size: .small)
                            }
                        }
                        .layoutPriority(1)

                        Spacer(minLength: 8)

                        HStack(spacing: 8) {
                            // Badges shortcut with unlocked/total count
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                showingAchievements = true
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "medal.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.yellow)
                                    Text(achievementBadgeText)
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule()
                                        .fill(Color(.systemBackground))
                                        .shadow(color: .yellow.opacity(0.25), radius: 4, y: 2)
                                )
                            }
                            .buttonStyle(.plain)

                            // Streak Pill — tap to open our stats screen (streak
                            // calendar + highlights, integrated with analytics)
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                showingStats = true
                            } label: {
                                AnimatedStreakPill(streak: stats.currentStreak, freezes: stats.streakFreezesAvailable, isPro: subscriptionManager.hasProAccess())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Current streak: \(stats.currentStreak). Tap for stats.")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 12)

                    // MARK: - Not-backed-up banner

                    // Deliberately its own full-width row rather than a pill in
                    // the header. The header already carries the logo, title,
                    // Pro badge, achievements and streak; adding a sixth item
                    // squeezed the row until the title truncated to "R…" and the
                    // Pro badge and streak pill both clipped. A banner also has
                    // room to say what is actually at risk, which "Not synced"
                    // on its own does not.
                    if AccountManager.shared.isReady,
                       AccountManager.shared.isAnonymousAccount {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            // Tapping the banner is a deliberate choice, so the
                            // sheet should still open on the strongest true
                            // stake rather than the generic copy.
                            if let stats = playerStats.first,
                               let reason = securePromptReason(for: stats) {
                                securePromptReasonValue = reason
                            } else {
                                securePromptReasonValue = .generic
                            }
                            showingSecureAccount = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.icloud.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.orange)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Your progress isn't backed up")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text("Sign in so it survives a new phone")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer(minLength: 8)

                                Text("Sign in")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.orange)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.orange.opacity(0.12))
                            )
                            .padding(.horizontal, 20)
                            .padding(.bottom, 12)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Your progress isn't backed up. Tap to sign in.")
                    }

                    // MARK: - Server-driven bar (announcement or update)
                    // Written by Rounds staff in the web admin, same rows the
                    // web shows; see ServerDriven.swift.
                    if let bar = AnnouncementCenter.shared.bar {
                        AnnouncementBar(announcement: bar)
                            .padding(.bottom, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    } else if ServerConfig.shared.updateRecommended,
                              dismissedUpdatePrompt != ServerConfig.shared.recommendedVersion {
                        UpdateAvailableBar { dismissedUpdatePrompt = ServerConfig.shared.recommendedVersion ?? "" }
                            .padding(.bottom, 10)
                    }

                    // MARK: - Main Content (Tab-based)
                    TabView(selection: $selectedTab) {
                        // PLAY TAB
                        playTabContent
                            .tag(HomeTab.play)

                        // PRACTICE TAB
                        practiceTabContent
                            .tag(HomeTab.practice)

                        // PROGRESS TAB
                        progressTabContent
                            .tag(HomeTab.progress)

                        // MORE TAB
                        moreTabContent
                            .tag(HomeTab.more)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))

                    // MARK: - Bottom Tab Bar with bounce animations
                    EnhancedTabBar(selectedTab: $selectedTab)
                        .padding(.bottom, 8)
                }
                .adaptiveContentWidth()

            }
            .navigationDestination(isPresented: $showingGame) {
                if let currentCase = currentCase {
                    GameView(
                        medicalCase: currentCase,
                        isDailyCase: isDailyCase,
                        caseContext: isDailyCase ? .daily : .random,
                        onRequestNextCase: { context, excludingID in
                            // A random case you haven't solved yet, as on the web
                            // (lost cases stay eligible); any case once all are solved.
                            return CaseLibrary.getRandomCase(excluding: solvedCaseIDs() + [excludingID])
                                ?? CaseLibrary.getRandomCase(excluding: [excludingID])
                        }
                    )
                }
            }
            .sheet(item: Binding(
                get: { AnnouncementCenter.shared.popup },
                set: { if $0 == nil, let p = AnnouncementCenter.shared.popup { AnnouncementCenter.shared.dismiss(p, sendEvent: false) } }
            )) { popup in
                AnnouncementPopup(announcement: popup)
            }
            .sheet(isPresented: $showingStats) {
                StatsView()
            }
            #if DEBUG
            .sheet(isPresented: $debugDebriefPreview) {
                CaseDebriefPreviewScreen()
            }
            .sheet(isPresented: $debugParityPreview) {
                WebParityPreview()
            }
            .sheet(isPresented: $debugScriptPreview) {
                NavigationStack {
                    IllnessScriptBuildingView(condition: "Pancreatic Cancer")
                        .background(Color(.systemGroupedBackground))
                        .navigationTitle("Pancreatic Cancer")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            #endif
            .sheet(isPresented: $showingCategoryAnalytics) {
                // "Analytics" now surfaces the personalized study plan built from
                // the user's weak spots (Pro). StudyPlanView handles its own gate.
                StudyPlanView()
            }
            .sheet(isPresented: $showingCaseHistory) {
                CaseHistoryView()
            }
            .sheet(isPresented: $showingAchievements) {
                AchievementsView()
            }
            .sheet(isPresented: $showingLeaderboard) {
                LeaderboardView()
            }
            .fullScreenCover(isPresented: $showingGameModes) {
                GameModesView()
            }
            .sheet(isPresented: $showingCalculators) {
                ClinicalCalculatorsView()
            }
            .sheet(isPresented: $showingDifferential) {
                DifferentialDiagnosisView()
            }
            .sheet(isPresented: $showingWeakSpots) {
                WeakSpotsView()
            }
            .sheet(isPresented: $showingTrainingGround) {
                TrainingGroundView()
            }
            .sheet(isPresented: $showingIllnessScripts) {
                IllnessScriptsView()
            }
            .fullScreenCover(isPresented: $showingShelfPrep) {
                ShelfPrepHomeView()
            }
            // Tapped "script ready" notification: open that script.
            .sheet(item: Binding(
                get: { NotificationRouter.shared.illnessScriptToOpen.map(OpenScript.init) },
                set: { NotificationRouter.shared.illnessScriptToOpen = $0?.condition }
            )) { item in
                IllnessScriptSheet(condition: item.condition, reason: "review")
            }
            .sheet(isPresented: $showingAbout) {
                AboutView()
            }
            .sheet(isPresented: $showingInviteRedeem) {
                AccountView(initialCode: inviteCodeToRedeem)
            }
            .sheet(isPresented: $showingSecureAccount, onDismiss: {
                // Full height, not a medium detent — see SecureAccountPromptView.
                // Mark the nudge as spent only once it has actually been seen.
                // Marking before presentation meant that if the sheet failed to
                // present — plausible here, since this view stacks 19 .sheet
                // modifiers and only one can be up at a time — the user was
                // permanently recorded as prompted without ever seeing it.
                AccountManager.shared.markAccountSecuringPrompted(reason: securePromptReasonValue)
            }) {
                SecureAccountPromptView(
                    reason: securePromptReasonValue,
                    currentStreak: playerStats.first?.currentStreak ?? 0,
                    casesPlayed: playerStats.first?.gamesPlayed ?? 0,
                    hasPro: SubscriptionManager.shared.hasProAccess(),
                    schoolName: leaderboardProfiles.first?.schoolName
                )
            }
            .onChange(of: DeepLinkManager.shared.pendingInviteCode) { _, newValue in
                if let code = newValue {
                    inviteCodeToRedeem = code
                    showingInviteRedeem = true
                    _ = DeepLinkManager.shared.consumePendingInvite()
                }
            }
            .onAppear {
                if let code = DeepLinkManager.shared.consumePendingInvite() {
                    inviteCodeToRedeem = code
                    showingInviteRedeem = true
                }
            }
            #if DEBUG
            .sheet(isPresented: $showingDebugMenu) {
                DebugMenuView()
            }
            #endif
            .sheet(isPresented: $showingCaseBrowser) {
                CaseBrowserView()
            }
            .sheet(isPresented: $showingFeedback) {
                FeedbackView()
            }
            .sheet(isPresented: $showingPracticeExams) {
                PracticeExamsView()
            }
            .sheet(isPresented: $showingPaywall) {
                RoundsPaywallView(
                    onPurchaseCompleted: { _ in
                        showingConfetti = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            showingConfetti = false
                        }
                    },
                    onRestoreCompleted: { _ in
                        if subscriptionManager.hasProAccess() {
                            showingConfetti = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                                showingConfetti = false
                            }
                        }
                    }
                )
            }
            .overlay {
                ConfettiView(isActive: $showingConfetti)
            }
            .alert("Daily Case Complete!", isPresented: $showingDailyCompleteAlert) {
                Button(FreeRandomPlays.canPlay(isPro: subscriptionManager.isProUser) ? "Play Random Case" : "Unlock Random Cases") {
                    // Pro, or one of today's free random plays.
                    if FreeRandomPlays.canPlay(isPro: subscriptionManager.isProUser) {
                        FreeRandomPlays.recordPlay(isPro: subscriptionManager.isProUser)
                        startRandomGame()
                    } else {
                        showingPaywall = true
                    }
                }
                Button("OK", role: .cancel) { }
            } message: {
                Text("Come back tomorrow for a new challenge, or play a random case now.")
            }
            .sheet(isPresented: $showingFreezeSaved) {
                StreakSavedSheet(daysSaved: freezeSavedDays, streak: stats.currentStreak)
                    .presentationDetents([.medium])
            }
            .sheet(isPresented: $showingWhatsNew) {
                if let data = whatsNewManager.whatsNewData {
                    WhatsNewView(data: data) {
                        whatsNewManager.markAsSeen()
                    }
                    .presentationDetents([.large])
                    .interactiveDismissDisabled()
                }
            }
            .sheet(isPresented: $showingRoadmap) {
                RoadmapSignupView()
                    .presentationDetents([.large])
            }
            // Pro status usually lands a moment after launch; the streak check
            // waits for it (see refreshStreakIfReady).
            .onChange(of: subscriptionManager.entitlementsKnown) { _, _ in refreshStreakIfReady() }
            // Onboarding's last button: "Play today's case". Wait for its
            // sheet to finish leaving before presenting the game.
            .onReceive(NotificationCenter.default.publisher(for: .roundsStartDailyCase)) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if !hasPlayedDailyToday { startNewGame() }
                }
            }
            // Left open overnight, the app needs the same check on return.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshStreakIfReady() }
            }
            .onAppear {
                AnalyticsManager.shared.trackAppLaunch()
                SessionTracker.shared.startSession()

                refreshStreakIfReady()

                // Refresh personalized reminders from the latest state each launch
                SmartNotificationManager.shared.refreshReminders(stats: stats, achievements: achievementProgressList.first)

                // Check for deep linked case
                checkForDeepLinkedCase()

                // Keep the Pro study plan warm in the background so it's instant
                // when opened. No-ops for free users or when nothing has changed.
                Task {
                    await StudyPlanStore.shared.refreshIfNeeded(context: modelContext, isPro: subscriptionManager.isProUser)
                }
                // Mirror the global illness-script library to the device so any
                // script opens instantly. Incremental + throttled; free, as on the web.
                Task {
                    await IllnessLibraryStore.shared.syncFullLibrary()
                }
            }
            .task {
                // Decide What's New vs. a gentle "secure your account" nudge —
                // never both in the same session.
                whatsNewManager.checkForWhatsNew()
                if whatsNewManager.shouldShowWhatsNew {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    showingWhatsNew = true
                } else {
                    // Wait for the account to actually be ready before deciding.
                    //
                    // This previously read `AccountManager.shared.isReady` inline.
                    // That is set only after bootstrap's two network round trips
                    // (anonymous sign-in, then my-status), while this .task runs
                    // the moment the view appears — so on a cold launch the check
                    // essentially always lost the race and read false. Because
                    // .task runs once per appearance and nothing re-evaluated
                    // when isReady later flipped, the nudge never fired for
                    // anyone. bootstrap() is deduplicated, so awaiting it here
                    // joins the launch-time call rather than starting a second.
                    await AccountManager.shared.bootstrap()

                    // Ask when there is something to point at, not on a timer.
                    //
                    // This used to fire on `gamesPlayed >= 1` and then never
                    // again, because the flag behind it was one-shot. So the
                    // single ask anyone ever got arrived at their least
                    // invested moment — one game in, when "protect your
                    // progress" honestly means "protect this one thing you did
                    // once". Someone forty days deep could not be asked at all.
                    //
                    // Now the moment picks itself, in descending order of what
                    // the user would actually mind losing.
                    if AccountManager.shared.canOfferAccountSecuring,
                       !Self.demoPlayer,
                       let reason = securePromptReason(for: stats) {
                        securePromptReasonValue = reason
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        showingSecureAccount = true
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // Check for deep linked case
                checkForDeepLinkedCase()
                // Reschedule notifications with fresh context every time the app comes to foreground.
                // This ensures the message reflects today's actual play state and streak.
                SmartNotificationManager.shared.clearBadge()
                if let stats = playerStats.first {
                    SmartNotificationManager.shared.refreshReminders(stats: stats)
                }
            }
        }
    }

    // MARK: - Play Tab Content
    private var playTabContent: some View {
        VStack(spacing: 16) {
            Spacer()

            // Only when faculty assigned something (StudyHomeViews.swift)
            AssignmentsHomeRow(refreshKey: stats.gamesPlayed)

            // "How did Step 1 go?" or a practice exam score, one card at a
            // time, behind app_config.enable_exam_results (ExamResults.swift)
            ExamResultsHomeCard(refreshKey: stats.gamesPlayed)

            // Daily Case Number, then today's progress toward the daily goal
            // (StudyHomeViews.swift), seen before picking a case.
            VStack(spacing: 8) {
                DailyGoalPill()
                Text("Case #\(Self.getDailyCaseNumber())")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .tracking(2)
            }

            // HERO: Daily Case Button with enhanced animations
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if hasPlayedDailyToday {
                    showingDailyCompleteAlert = true
                } else {
                    startNewGame()
                }
            } label: {
                EnhancedDailyCaseButton(
                    isCompleted: hasPlayedDailyToday,
                    streak: stats.currentStreak
                )
            }

            // Secondary Actions with press feedback
            HStack(spacing: 12) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if FreeRandomPlays.canPlay(isPro: subscriptionManager.isProUser) {
                        FreeRandomPlays.recordPlay(isPro: subscriptionManager.isProUser)
                        startRandomGame()
                    } else {
                        showingPaywall = true
                    }
                } label: {
                    PunchyActionButton(
                        icon: "shuffle",
                        title: "Random Case",
                        color: .purple,
                        // No lock while today's free plays last.
                        isLocked: !FreeRandomPlays.canPlay(isPro: subscriptionManager.isProUser)
                    )
                }
                .pressEffect()

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showingCaseBrowser = true
                } label: {
                    PunchyActionButton(
                        icon: "list.bullet.clipboard",
                        title: "Browse Cases",
                        color: .green,
                        isLocked: !subscriptionManager.isProUser
                    )
                }
                .pressEffect()
            }
            .padding(.horizontal, 20)

            // Secondary row: Leaderboard + Case History
            HStack(spacing: 12) {
                // Says what it does for the player right now: "JOIN" until they
                // are on the board, then their rank this week. It used to read
                // just "Leaderboard" either way, so nothing on the home screen
                // said joining existed.
                EnhancedFeatureCard(
                    icon: "trophy.fill",
                    title: "Leaderboard",
                    badgeText: leaderboardBadge,
                    color: .orange
                ) {
                    showingLeaderboard = true
                }
                .accessibilityIdentifier("home.leaderboard")
                .task(id: leaderboardProfiles.first?.displayName) {
                    if leaderboardProfiles.first != nil {
                        await LeaderboardManager.shared.load(.week, .everyone)
                    }
                }

                EnhancedFeatureCard(
                    icon: "clock.arrow.circlepath",
                    title: "Past Cases",
                    badgeText: (!subscriptionManager.isProUser || missedCaseEntries.isEmpty) ? nil : "\(missedCaseEntries.count) missed",
                    color: .cyan,
                    isLocked: !subscriptionManager.isProUser
                ) {
                    if subscriptionManager.isProUser {
                        showingCaseHistory = true
                    } else {
                        showingPaywall = true
                    }
                }
            }
            .padding(.horizontal, 20)

            // More game modes
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showingGameModes = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Game Modes")
                                .font(.system(.headline, design: .rounded))
                                .foregroundStyle(.white)
                            // Until each new mode has been played (GameModesView.swift).
                            if NewGameModes.shared.hasUnplayed {
                                NewTag(onGradient: true)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        Text("Case Connections & more ways to play")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding()
                .background(
                    LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 16)
                )
                .shadow(color: .purple.opacity(0.25), radius: 6, y: 3)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .animation(.spring(duration: 0.35), value: NewGameModes.shared.hasUnplayed)
            .accessibilityIdentifier("home.gameModes")

            Spacer()
        }
    }

    // MARK: - Practice Tab Content
    private var practiceTabContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text("Practice Tools")
                        .font(.system(.title3, design: .rounded).weight(.bold))
                    Text("Master-clinician tools to use before anyone teaches you.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 8)

                PracticeToolCard(
                    icon: "function",
                    title: "Clinical Calculators",
                    subtitle: "PHQ-9, FIB-4, CHA₂DS₂-VASc, HAS-BLED & more — searchable, with when-to-use guidance",
                    colors: [.blue, .purple],
                    available: true
                ) { showingCalculators = true }

                PracticeToolCard(
                    icon: "stethoscope",
                    title: "Differential Diagnosis Builder",
                    subtitle: "Type your findings, get an instant differential with supporting evidence & next steps",
                    colors: [.teal, .green],
                    available: true,
                    locked: !subscriptionManager.isProUser && differentialAccess.freeUsesRemaining == 0,
                    trialText: (!subscriptionManager.isProUser && differentialAccess.freeUsesRemaining > 0)
                        ? "\(differentialAccess.freeUsesRemaining) free left" : nil
                ) {
                    if differentialAccess.canUse(isPro: subscriptionManager.isProUser) {
                        showingDifferential = true
                    } else {
                        showingPaywall = true
                    }
                }

                PracticeToolCard(
                    icon: "books.vertical.fill",
                    title: "Illness Scripts",
                    subtitle: "Every condition in Rounds — presentation, workup, pathophys & pivots",
                    colors: [.blue, .indigo],
                    available: true
                ) { showingIllnessScripts = true }

                if Shelf.isEnabled {
                    PracticeToolCard(
                        icon: "list.bullet.clipboard.fill",
                        title: "Question Banks",
                        subtitle: "Shelf and Step 1 practice blocks, with an explanation for every choice",
                        colors: [.blue, .purple],
                        available: true
                    ) { showingShelfPrep = true }
                }

                PracticeToolCard(
                    icon: "cross.case.fill",
                    title: "High-Yield Playbooks",
                    subtitle: "Step-by-step workups for common presentations",
                    colors: [.indigo, .blue],
                    available: false
                )

                Text("More tools coming soon.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Progress Tab Content
    private var progressTabContent: some View {
        VStack(spacing: 16) {
            Spacer()

            // The whole card opens Statistics; it replaced the separate
            // Statistics button, which opened the same screen.
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showingStats = true
            } label: {
                CompactStreakCard(stats: stats, isPro: subscriptionManager.hasProAccess())
            }
            .buttonStyle(PressableButtonStyle())
            .breathing(intensity: 0.01, duration: 3.0)
            .padding(.horizontal, 20)
            .accessibilityHint("Opens your stats")
            .accessibilityIdentifier("progress.streakCard")

            // With the Training Ground on, Study Plan lives inside it.
            if !TrainingGround.isEnabled {
                EnhancedFeatureCard(
                    icon: "list.bullet.clipboard.fill",
                    title: "Study Plan",
                    color: .indigo,
                    isLocked: !subscriptionManager.isProUser
                ) {
                    if subscriptionManager.isProUser {
                        showingCategoryAnalytics = true
                    } else {
                        showingPaywall = true
                    }
                }
                .padding(.horizontal, 20)
            }

            // Training Ground: due reviews, Weak Spots, Study Plan, Past Cases.
            if TrainingGround.isEnabled {
                TrainingGroundCard { showingTrainingGround = true }
                    .padding(.horizontal, 20)
            } else {
            // Weak Spots — universal review of everything missed
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showingWeakSpots = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "brain.head.profile")
                        .font(.title2).foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Weak Spots")
                            .font(.system(.headline, design: .rounded)).foregroundStyle(.white)
                        Text("Review what you've missed across all modes")
                            .font(.caption).foregroundStyle(.white.opacity(0.9))
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.9))
                }
                .padding()
                .background(
                    LinearGradient(colors: [.orange, .pink], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 16)
                )
                .shadow(color: .orange.opacity(0.25), radius: 6, y: 3)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            }

            Spacer()
        }
    }

    // MARK: - More Tab Content
    private var moreTabContent: some View {
        VStack(spacing: 16) {
            Spacer()

            VStack(spacing: 12) {
                // Roadmap & Early Access - prominently placed at top
                if !RoadmapEmailManager.shared.hasSignedUp {
                    RoadmapCard {
                        showingRoadmap = true
                    }
                }

                if !subscriptionManager.isProUser {
                    PunchyMenuItem(icon: "crown.fill", title: "Upgrade to Pro", subtitle: "Unlock all features", color: .orange) {
                        showingPaywall = true
                    }
                }

                PunchyMenuItem(icon: "sparkles", title: "What's New", subtitle: "See the latest updates", color: .purple) {
                    whatsNewManager.forceShow()
                    showingWhatsNew = true
                }

                if ExamResultsStore.shared.isAvailable {
                    PunchyMenuItem(icon: "chart.line.uptrend.xyaxis", title: "Practice exams", subtitle: "Your scores and chance of passing", color: .blue) {
                        showingPracticeExams = true
                    }
                }

                PunchyMenuItem(icon: "envelope.fill", title: "Feedback & Ideas", subtitle: "Share thoughts & vote on what's next", color: .green) {
                    showingFeedback = true
                }

                PunchyMenuItem(icon: "gearshape.fill", title: "Settings", subtitle: "Preferences & account", color: .gray) {
                    showingAbout = true
                }

                // Show a subtle "signed up" indicator after signup
                if RoadmapEmailManager.shared.hasSignedUp {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("You're on the early access list")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 20)

            Spacer()
        }
    }
    
    @MainActor
    private func trackAppLaunchSafely() async {
        // Track analytics in a safe, non-blocking way
        AnalyticsManager.shared.trackAppLaunch()
        SessionTracker.shared.startSession()
    }
    
    private func startNewGame() {
        // The scheduled case wins when the day has one.
        //
        // The seeded fallback below picks by *index* into the library array,
        // so its answer depends on the array's length and order: adding a
        // single case silently changes the daily case for every date, past and
        // future. That was survivable while the library only changed at
        // release. Now that cases are edited server-side it is not, so the
        // schedule is explicit — and curatable.
        //
        // Looked up on the device's own calendar day, matching the seed below
        // and the way every daily puzzle behaves: a new case at your local
        // midnight, not the server's.
        if let scheduled = CaseStore.shared.scheduledCase(for: Date()) {
            currentCase = scheduled
            isDailyCase = true
            showingGame = true
            return
        }

        // Fallback for any day the schedule doesn't cover, and the only path
        // on builds that predate it. Kept so the two agree during rollout: the
        // schedule was generated by reproducing exactly this calculation.
        let seed = Self.getDailyCaseSeed()
        var generator = SeededRandomNumberGenerator(seed: seed)

        let cases = CaseLibrary.getSampleCases()
        if let randomCase = cases.randomElement(using: &generator) {
            currentCase = randomCase
            isDailyCase = true
            showingGame = true
        }
    }
    
    /// Generate a deterministic seed from the current date.
    ///
    /// Note this reads the *device's* calendar, so despite the long-standing
    /// comment claiming otherwise, this has never been the same for all users
    /// worldwide at the same moment — it is the same for everyone in a given
    /// timezone, rolling over at each user's local midnight. That is the usual
    /// daily-puzzle convention and the schedule preserves it deliberately.
    static func getDailyCaseSeed() -> Int {
        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents([.year, .month, .day], from: Date())
        // Create a deterministic integer: YYYYMMDD format
        let year = components.year ?? 2025
        let month = components.month ?? 1
        let day = components.day ?? 1
        return year * 10000 + month * 100 + day
    }
    
    /// Get the daily case number (days since Jan 1, 2025)
    static func getDailyCaseNumber() -> Int {
        guard let startDate = Calendar.current.date(from: DateComponents(year: 2025, month: 1, day: 1)) else {
            // Fallback: use a simple day-of-year calculation
            let components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
            let yearsSince2025 = (components.year ?? 2025) - 2025
            let dayOfYear = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
            return yearsSince2025 * 365 + dayOfYear
        }
        let today = Calendar.current.startOfDay(for: Date())
        let daysSinceStart = Calendar.current.dateComponents([.day], from: startDate, to: today).day ?? 0
        return daysSinceStart + 1
    }
    
    /// Cases this player has solved (won), from local history, which also
    /// holds plays merged from the web. Random skips these, like the web's
    /// getRandomCase.
    private func solvedCaseIDs() -> [UUID] {
        let won = FetchDescriptor<CaseHistoryEntry>(predicate: #Predicate { $0.wasCorrect })
        return ((try? modelContext.fetch(won)) ?? []).map(\.caseID)
    }

    private func startRandomGame() {
        if let randomCase = CaseLibrary.getRandomCase(excluding: solvedCaseIDs()) ?? CaseLibrary.getRandomCase() {
            currentCase = randomCase
            isDailyCase = false
            showingGame = true
        }
    }

    /// The most compelling true thing we can say to this user right now.
    ///
    /// Ordered by what someone would actually mind losing, not by what is
    /// easiest to detect. Returns nil when the honest answer is "nothing much
    /// yet" — asking someone two games in to protect their progress invites the
    /// obvious reply, and burns one of only four asks doing it.
    private var leaderboardBadge: String? {
        guard leaderboardProfiles.first != nil else { return "JOIN" }
        return LeaderboardManager.shared.homeRank.map { "#\($0)" }
    }

    private func securePromptReason(for stats: PlayerStats) -> AccountManager.SecurePromptReason? {
        // Three games is the floor for having anything worth a sentence about.
        guard stats.gamesPlayed >= 3 else { return nil }

        // Money first. Pro is the one thing here the user has actually paid
        // for, and the only loss that is measurable in currency.
        if SubscriptionManager.shared.hasProAccess() { return .proUnlocked }

        // A streak that is also the personal best was, near enough, just set —
        // and a streak is the thing daily-habit players care most about.
        if stats.currentStreak >= 3, stats.currentStreak == stats.maxStreak { return .bestStreak }

        // A place on a board is public and comparative, which makes it feel
        // owned in a way a private stat does not.
        if let school = leaderboardProfiles.first?.schoolName, !school.isEmpty { return .leaderboard }

        if stats.gamesPlayed >= 25 { return .milestone }

        return .generic
    }

    private func checkForDeepLinkedCase() {
        // Check if there's a pending case from a deep link
        guard let caseIDString = DeepLinkManager.shared.consumePendingCase(),
              let caseUUID = UUID(uuidString: caseIDString) else {
            return
        }

        // Find the case in the library
        let allCases = CaseLibrary.getSampleCases()
        if let linkedCase = allCases.first(where: { $0.id == caseUUID }) {
            currentCase = linkedCase
            isDailyCase = false
            showingGame = true
        }
    }
}

// MARK: - Home Tab Enum
// MARK: - Practice Tool Card

struct PracticeToolCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let colors: [Color]
    let available: Bool
    var locked: Bool = false
    var trialText: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        Button {
            if available { UIImpactFeedbackGenerator(style: .light).impactOccurred(); action?() }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 52, height: 52)
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer()

                if !available {
                    Text("SOON")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                } else if locked {
                    Label("PRO", systemImage: "crown.fill")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(LinearGradient(colors: [.orange, .pink], startPoint: .leading, endPoint: .trailing)))
                } else if let trialText {
                    Text(trialText)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .opacity(available ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .disabled(!available)
    }
}

enum HomeTab: String, CaseIterable {
    case play = "Play"
    case practice = "Practice"
    case progress = "Progress"
    case more = "More"

    var icon: String {
        switch self {
        case .play: return "play.circle.fill"
        case .practice: return "stethoscope"
        case .progress: return "chart.line.uptrend.xyaxis"
        case .more: return "ellipsis.circle.fill"
        }
    }
}

// MARK: - Home Tab Bar (Adaptive)
struct HomeTabBar: View {
    @Binding var selectedTab: HomeTab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HomeTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 22))
                            .symbolRenderingMode(.hierarchical)

                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(selectedTab == tab ? .blue : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.1), radius: 10, y: 2)
        )
        .padding(.horizontal, 40)
    }
}

// MARK: - Streak Pill Adaptive
struct StreakPillAdaptive: View {
    let streak: Int
    let freezes: Int
    let isPro: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text("🔥")
                .font(.system(size: 16))

            Text("\(streak)")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.orange)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color(.systemBackground))
                .shadow(color: .orange.opacity(0.2), radius: 4, y: 2)
        )
    }
}

// MARK: - Hero Daily Case Button (Adaptive)
struct HeroDailyCaseButton: View {
    let isCompleted: Bool
    let streak: Int

    var body: some View {
        VStack(spacing: 12) {
            if isCompleted {
                // Completed State
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.15))
                        .frame(width: 80, height: 80)

                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                }

                Text("Daily Complete!")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.green)

                Text("Come back tomorrow")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                // Play State
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [.blue, .cyan],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 80, height: 80)
                        .shadow(color: .blue.opacity(0.4), radius: 12, x: 0, y: 6)

                    Image(systemName: "play.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.white)
                        .offset(x: 2)
                }

                Text("Play Daily Case")
                    .font(.system(size: 20, weight: .bold, design: .rounded))

                if streak > 0 {
                    Text("Keep your \(streak)-day streak alive!")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                } else {
                    Text("Start your streak today")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color(.systemBackground))
                .shadow(color: isCompleted ? .green.opacity(0.15) : .blue.opacity(0.15), radius: 12, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(isCompleted ? Color.green.opacity(0.3) : Color.blue.opacity(0.3), lineWidth: 1)
        )
        .padding(.horizontal, 20)
    }
}

// MARK: - Punchy Action Button
struct PunchyActionButton: View {
    let icon: String
    let title: String
    let color: Color
    var isLocked: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isLocked ? "lock.fill" : icon)
                .font(.system(size: 16, weight: .semibold))

            Text(title)
                .font(.system(size: 14, weight: .semibold))

            if isLocked {
                ProBadge(size: .small)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isLocked ? color.opacity(0.5) : color)
        )
        .opacity(isLocked ? 0.8 : 1)
    }
}

// MARK: - Punchy Feature Card
struct PunchyFeatureCard: View {
    let icon: String
    let title: String
    var badgeText: String? = nil
    let color: Color
    var isLocked: Bool = false
    var action: (() -> Void)? = nil

    var body: some View {
        Button(action: { action?() }) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.3), color.opacity(0.15)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 40, height: 40)

                    Image(systemName: isLocked ? "lock.fill" : icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isLocked ? .gray : color)
                }

                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isLocked ? .secondary : .primary)
                        .lineLimit(1)

                    if let badge = badgeText {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(color)
                    } else if isLocked {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.orange)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(.systemBackground))
                    .shadow(color: color.opacity(0.15), radius: 6, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(color.opacity(0.2), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .opacity(isLocked ? 0.7 : 1)
    }
}

// MARK: - Stats + Analytics Combined Modal

struct StatsAnalyticsView: View {
    let isPro: Bool
    let onShowPaywall: () -> Void
    @State private var selectedTab = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // Each child (StatsView / CategoryAnalyticsView) already owns its own
        // NavigationStack + Done button, so we just wrap them in a TabView.
        TabView(selection: $selectedTab) {
            StatsView()
                .tabItem { Label("Statistics", systemImage: "chart.bar.fill") }
                .tag(0)

            Group {
                if isPro {
                    CategoryAnalyticsView()
                } else {
                    NavigationStack {
                        VStack(spacing: 20) {
                            Spacer()
                            Image(systemName: "chart.pie.fill")
                                .font(.system(size: 56))
                                .foregroundStyle(.indigo.opacity(0.6))
                            Text("Analytics is a Pro feature")
                                .font(.title3.bold())
                            Text("Upgrade to see how you perform across every category.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 40)
                            Button("Upgrade to Pro") {
                                dismiss()
                                onShowPaywall()
                            }
                            .buttonStyle(.borderedProminent)
                            Spacer()
                        }
                        .navigationTitle("Analytics")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("Done") { dismiss() }
                            }
                        }
                    }
                }
            }
            .tabItem { Label("Analytics", systemImage: "chart.pie.fill") }
            .tag(1)
        }
    }
}

// MARK: - Compact Streak Card (Progress Tab)
struct CompactStreakCard: View {
    let stats: PlayerStats
    let isPro: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                HStack(spacing: 12) {
                    Text("🔥")
                        .font(.system(size: 40))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(stats.currentStreak)")
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [.orange, .red],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                            Text("Day Streak")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.secondary)
                        }

                        Text(streakMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                // Best streak
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(stats.maxStreak)")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.orange.opacity(0.6))
                    Text("best")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // Goal ring + exam countdown, one quiet line (StudyHomeViews.swift)
            StreakStudyLine(refreshKey: stats.gamesPlayed)

            // Weekly Heatmap
            HStack(spacing: 6) {
                ForEach((0..<7).reversed(), id: \.self) { dayIndex in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(colorForDay(dayIndex))
                            .frame(height: 28)

                        Text(dayLabel(for: dayIndex))
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Quick stats
            HStack(spacing: 0) {
                QuickStat(label: "Played", value: "\(stats.gamesPlayed)")
                    .frame(maxWidth: .infinity)
                Divider().frame(height: 24)
                QuickStat(label: "Win Rate", value: "\(stats.winPercentage)%")
                    .frame(maxWidth: .infinity)
                Divider().frame(height: 24)
                QuickStat(label: "Best", value: "\(stats.maxStreak)")
                    .frame(maxWidth: .infinity)
            }

            // Says the card opens something; the Progress tab wraps it in a button.
            HStack(spacing: 4) {
                Text("See all stats")
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
            }
            .font(.system(.caption, design: .rounded).weight(.semibold))
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityHidden(true)
        }
        .foregroundStyle(.primary)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .orange.opacity(0.1), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.orange.opacity(0.2), lineWidth: 1)
        )
    }

    private var streakMessage: String {
        if stats.currentStreak == 0 { return "Start today! 💪" }
        else if stats.currentStreak == 1 { return "Great start! 🌟" }
        else if stats.currentStreak < 7 { return "On fire! 🚀" }
        else if stats.currentStreak < 30 { return "Amazing! 🎯" }
        else { return "Legendary! 👑" }
    }

    private func colorForDay(_ dayIndex: Int) -> Color {
        guard stats.lastPlayedDate != nil else { return Color(.systemGray5) }
        if stats.currentStreak > 0 && dayIndex < stats.currentStreak {
            let intensity = 1.0 - (Double(dayIndex) * 0.12)
            return Color.orange.opacity(max(0.6, intensity))
        }
        return Color(.systemGray5)
    }

    private func dayLabel(for index: Int) -> String {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: -index, to: Date()) ?? Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter.string(from: date).prefix(1).uppercased()
    }
}

// MARK: - Punchy Menu Item
struct PunchyMenuItem: View {
    let icon: String
    let title: String
    let subtitle: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(color.opacity(0.15))
                        .frame(width: 44, height: 44)

                    Image(systemName: icon)
                        .font(.system(size: 18))
                        .foregroundStyle(color)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))

                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(.systemBackground))
                    .shadow(color: color.opacity(0.1), radius: 6, y: 2)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Streak Recovery Sheet
/// Celebratory notice shown when a streak freeze automatically protected the streak.
struct StreakSavedSheet: View {
    @Environment(\.dismiss) private var dismiss
    let daysSaved: Int
    let streak: Int

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.15))
                    .frame(width: 100, height: 100)
                Text("❄️")
                    .font(.system(size: 50))
            }

            VStack(spacing: 8) {
                Text("Streak Freeze Used!")
                    .font(.system(size: 24, weight: .bold, design: .rounded))

                Text(daysSaved == 1
                     ? "You missed a day, so a streak freeze kicked in automatically to protect your \(streak)-day streak. 🔥"
                     : "A few streak freezes kicked in automatically to protect your \(streak)-day streak. 🔥")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Button {
                dismiss()
            } label: {
                Text("Keep it going")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)
                    )
                    .cornerRadius(14)
            }
            .padding(.horizontal, 40)

            Text("Pro members get a streak freeze each week.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()
        }
    }
}

// MARK: - Quick Stat View (kept for compatibility)
struct QuickStat: View {
    let label: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3)
                .bold()
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Legacy Views (kept for compatibility)
struct CompactStreakStatsView: View {
    let stats: PlayerStats
    var body: some View { EmptyView() }
}

struct FeatureCardButton: View {
    let icon: String
    let title: String
    let color: Color
    var isPro: Bool = false
    var isProUser: Bool = true
    var badgeText: String? = nil
    let action: () -> Void
    var body: some View { EmptyView() }
}

struct SecondaryButton: View {
    let icon: String
    let title: String
    let color: Color
    let action: () -> Void
    var body: some View { EmptyView() }
}

// MARK: - Gamified Streak Card (Keep for backwards compatibility)
struct StreakCardView: View {
    let stats: PlayerStats
    
    var body: some View {
        CompactStreakStatsView(stats: stats)
    }
}

// MARK: - Stats Card (Keep for backwards compatibility)
struct StatsCardView: View {
    let stats: PlayerStats
    
    var body: some View {
        EmptyView()
    }
}

// MARK: - Activity Heatmap (Keep for backwards compatibility)
struct ActivityHeatmapView: View {
    let stats: PlayerStats
    
    var body: some View {
        EmptyView()
    }
}

// MARK: - Seeded Random Number Generator
struct SeededRandomNumberGenerator: RandomNumberGenerator {
    private var state: UInt64
    
    init(seed: Int) {
        state = UInt64(truncatingIfNeeded: seed)
    }
    
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [PlayerStats.self], inMemory: true)
}

// MARK: - Achievement Progress Badge

struct AchievementProgressBadge: View {
    @Query private var progressList: [AchievementProgress]
    
    private var progress: AchievementProgress? {
        progressList.first
    }
    
    private var unlockedCount: Int {
        progress?.unlockedAchievements.count ?? 0
    }
    
    private var totalCount: Int {
        Achievement.allCases.count
    }
    
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "trophy.fill")
                .font(.caption)
                .foregroundStyle(.yellow)
            
            Text("\(unlockedCount)/\(totalCount)")
                .font(.caption)
                .fontWeight(.semibold)
            
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
    }
}

// MARK: - Streak Freeze Indicator

struct StreakFreezeIndicator: View {
    let freezesAvailable: Int
    let isPro: Bool
    
    var body: some View {
        if isPro && freezesAvailable > 0 {
            HStack(spacing: 4) {
                Image(systemName: "snowflake")
                    .font(.caption2)
                Text("\(freezesAvailable)")
                    .font(.caption2)
                    .fontWeight(.semibold)
            }
            .foregroundStyle(.cyan)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.cyan.opacity(0.15))
            .cornerRadius(8)
        }
    }
}

import MessageUI

// FeedbackSheet was replaced by FeedbackView (Supabase-backed feedback + a
// community feature-request board). See FeedbackView.swift.

// MARK: - Streak Detail Modal
struct StreakDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var playerStats: [PlayerStats]
    @Query(sort: \CaseHistoryEntry.playedAt) private var historyEntries: [CaseHistoryEntry]

    private var stats: PlayerStats? { playerStats.first }

    private static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    // Map "yyyy-MM-dd" → case count
    private var activityByDay: [String: Int] {
        var map: [String: Int] = [:]
        for entry in historyEntries {
            let key = Self.dayFmt.string(from: entry.playedAt)
            map[key, default: 0] += 1
        }
        return map
    }

    // True max streak computed from actual history (fixes stale PlayerStats.maxStreak)
    private var computedMaxStreak: Int {
        let stored = stats?.maxStreak ?? 0
        let days = Set(historyEntries.map { Self.dayFmt.string(from: $0.playedAt) })
            .sorted()
        guard days.count > 1 else { return max(stored, days.isEmpty ? 0 : 1) }
        var best = 1, run = 1
        let calendar = Calendar.current
        for i in 1..<days.count {
            guard let prev = Self.dayFmt.date(from: days[i-1]),
                  let curr = Self.dayFmt.date(from: days[i]) else { continue }
            let gap = calendar.dateComponents([.day], from: prev, to: curr).day ?? 0
            if gap == 1 { run += 1; best = max(best, run) } else { run = 1 }
        }
        return max(best, stored)
    }

    // 52 full weeks ending with the current week (Mon-Sun rows per column)
    // Each column is one week: index 0 = Mon, index 6 = Sun
    private var weeks: [[Date?]] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2 // Monday
        let today = calendar.startOfDay(for: Date())
        // Weekday offset from Monday (Mon=0, Tue=1, … Sun=6)
        let weekdayRaw = calendar.component(.weekday, from: today) // 1=Sun..7=Sat
        let offsetFromMonday = (weekdayRaw + 5) % 7 // Mon→0, Tue→1, … Sun→6

        // The last column ends on the Sunday of the current week
        guard let currentSunday = calendar.date(byAdding: .day, value: 6 - offsetFromMonday, to: today) else { return [] }

        var result: [[Date?]] = []
        for weekIndex in stride(from: 51, through: 0, by: -1) {
            var week: [Date?] = Array(repeating: nil, count: 7)
            for dayIndex in 0..<7 {
                let daysBack = weekIndex * 7 + (6 - dayIndex)
                if let d = calendar.date(byAdding: .day, value: -daysBack, to: currentSunday) {
                    week[dayIndex] = d
                }
            }
            result.append(week)
        }
        return result
    }

    // Returns list of (weekIndex, monthAbbrev) for month header labels
    private var monthLabels: [(index: Int, text: String)] {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM"
        var labels: [(Int, String)] = []
        var lastMonth = -1
        for (i, week) in weeks.enumerated() {
            if let firstDay = week.compactMap({ $0 }).first {
                let month = Calendar.current.component(.month, from: firstDay)
                if month != lastMonth {
                    labels.append((i, fmt.string(from: firstDay)))
                    lastMonth = month
                }
            }
        }
        return labels
    }

    private func cellColor(for date: Date?) -> Color {
        guard let date else { return Color.clear }
        if date > Date() { return Color(.systemGray6) }
        let count = activityByDay[Self.dayFmt.string(from: date)] ?? 0
        switch count {
        case 0: return Color(.systemGray5)
        case 1: return Color.orange.opacity(0.35)
        case 2: return Color.orange.opacity(0.6)
        case 3: return Color.orange.opacity(0.8)
        default: return Color.orange
        }
    }

    private var legendColors: [Color] {
        [Color(.systemGray5), .orange.opacity(0.35), .orange.opacity(0.6), .orange.opacity(0.8), .orange]
    }

    private var streakMessage: String {
        let s = stats?.currentStreak ?? 0
        if s == 0 { return "Start today! 💪" }
        else if s == 1 { return "Great start! 🌟" }
        else if s < 7 { return "On fire! 🚀" }
        else if s < 30 { return "Amazing! 🎯" }
        else { return "Legendary! 👑" }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    // ── Hero ──────────────────────────────────────────
                    VStack(spacing: 6) {
                        Text("🔥")
                            .font(.system(size: 64))
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(stats?.currentStreak ?? 0)")
                                .font(.system(size: 56, weight: .bold, design: .rounded))
                                .foregroundStyle(
                                    LinearGradient(colors: [.orange, .red], startPoint: .leading, endPoint: .trailing)
                                )
                            Text("day streak")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Text(streakMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)

                    // ── Stats Grid ───────────────────────────────────
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        StreakStatCell(label: "Best Streak", value: "\(computedMaxStreak)", icon: "crown.fill", color: .orange)
                        StreakStatCell(label: "Total Played", value: "\(stats?.gamesPlayed ?? 0)", icon: "checkmark.circle.fill", color: .blue)
                        StreakStatCell(label: "Win Rate", value: "\(stats?.winPercentage ?? 0)%", icon: "target", color: .green)
                    }
                    .padding(.horizontal, 20)

                    // ── Activity Heatmap ─────────────────────────────
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Activity")
                            .font(.headline)
                            .padding(.horizontal, 20)

                        HStack(alignment: .top, spacing: 4) {
                            // Day labels — hard-pinned 16pt wide so ScrollView gets the rest
                            VStack(spacing: 0) {
                                Rectangle().fill(.clear).frame(width: 16, height: 16)
                                VStack(spacing: 3) {
                                    ForEach(Array(["M","T","W","T","F","S","S"].enumerated()), id: \.offset) { _, lbl in
                                        Text(lbl)
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 16, height: 12, alignment: .trailing)
                                    }
                                }
                            }
                            .frame(width: 16) // ← hard pin: nothing inside can flex this wider

                            // Full 52-week scrollable grid, auto-positioned to current week
                            ScrollViewReader { proxy in
                                ScrollView(.horizontal, showsIndicators: false) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        // Month labels: ZStack so text isn't clipped by column width
                                        ZStack(alignment: .topLeading) {
                                            Rectangle().fill(.clear)
                                                .frame(width: CGFloat(weeks.count) * 15, height: 16)
                                            ForEach(monthLabels, id: \.index) { month in
                                                Text(month.text)
                                                    .font(.system(size: 9, weight: .medium))
                                                    .foregroundStyle(.secondary)
                                                    .fixedSize()
                                                    .offset(x: CGFloat(month.index) * 15)
                                            }
                                        }
                                        // Cell grid
                                        HStack(spacing: 3) {
                                            ForEach(0..<weeks.count, id: \.self) { wi in
                                                VStack(spacing: 3) {
                                                    ForEach(0..<7, id: \.self) { di in
                                                        RoundedRectangle(cornerRadius: 2)
                                                            .fill(cellColor(for: weeks[wi][di]))
                                                            .frame(width: 12, height: 12)
                                                    }
                                                }
                                                .id(wi)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 4)
                                }
                                .onAppear {
                                    proxy.scrollTo(weeks.count - 1, anchor: .trailing)
                                }
                            }
                        }
                        .padding(.horizontal, 20)

                        // Legend
                        HStack(spacing: 4) {
                            Spacer()
                            Text("Less")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                            ForEach(legendColors.indices, id: \.self) { i in
                                RoundedRectangle(cornerRadius: 2).fill(legendColors[i]).frame(width: 12, height: 12)
                            }
                            Text("More")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 20)
                    }
                    .padding(.vertical, 16)
                    .background(Color(.systemBackground))
                    .cornerRadius(16)
                    .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
                    .padding(.horizontal, 20)

                    Spacer(minLength: 24)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Streak")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

struct StreakStatCell: View {
    let label: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded))
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.systemBackground))
        .cornerRadius(14)
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
    }
}

struct FeedbackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""

    private var mailtoURL: URL? {
        let to = "support@braskgroup.com"
        let subject = "Rounds Feedback"
        let body = message.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let urlString = "mailto:\(to)?subject=\(subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&body=\(body)"
        return URL(string: urlString)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Tell us what you think")
                    .font(.headline)

                TextEditor(text: $message)
                    .frame(height: 180)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.systemGray4)))

                Button {
                    if let url = mailtoURL {
                        UIApplication.shared.open(url)
                    }
                    dismiss()
                } label: {
                    Label("Send via Mail", systemImage: "paperplane.fill")
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.blue)
                        .foregroundStyle(.white)
                        .cornerRadius(10)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Feedback")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

