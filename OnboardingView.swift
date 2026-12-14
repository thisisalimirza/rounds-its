//
//  OnboardingView.swift
//  Rounds
//
//  First-launch onboarding: four short, animated screens that end in today's
//  case. It used to be six pages of bullet lists; new players now see the
//  game working instead of reading about it, and learn the one rule that
//  matters most: when you're unsure, take a clue instead of guessing.
//
//  Shares its look with the account gate (SaveProgressGateView): the same
//  backdrop, gradient button and step dots, so the first minutes of the app
//  feel like one thing.
//

import SwiftUI

extension Notification.Name {
    /// Posted when onboarding ends with "Play today's case"; ContentView opens
    /// the daily case once the onboarding sheet has gone.
    static let roundsStartDailyCase = Notification.Name("rounds.startDailyCase")
}

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var page = 0
    @State private var remindersOn: Bool?   // nil = not asked yet

    private let pageCount = 4

    var body: some View {
        ZStack {
            GateBackground()

            VStack(spacing: 0) {
                HStack {
                    StepDots(current: page, total: pageCount, offset: 0)
                    Spacer()
                    if page < pageCount - 1 {
                        Button("Skip") { complete(.skip) }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .frame(height: 44)

                TabView(selection: $page) {
                    WelcomePage(isActive: page == 0).tag(0)
                    HowItWorksPage(isActive: page == 1).tag(1)
                    SmartBeatsLuckyPage(isActive: page == 2).tag(2)
                    StreakPage(isActive: page == 3, remindersOn: remindersOn, askForReminders: askForReminders).tag(3)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                VStack(spacing: 10) {
                    if page < pageCount - 1 {
                        GatePrimaryButton(title: ctaTitle, busyTitle: "", isBusy: false, isEnabled: true) {
                            withAnimation(.spring(duration: 0.45)) { page += 1 }
                        }
                    } else {
                        GatePrimaryButton(title: "Play today's case", busyTitle: "", isBusy: false, isEnabled: true) {
                            complete(.play)
                        }
                        Button("I'll look around first") { complete(.explore) }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .onChange(of: page) { _, new in
            AnalyticsManager.shared.track("onboarding_step_viewed", properties: ["step": new])
        }
        .onAppear {
            AnalyticsManager.shared.track("onboarding_step_viewed", properties: ["step": 0])
        }
    }

    private var ctaTitle: String {
        switch page {
        case 0: "Show me how"
        case 1: "Got it"
        default: "Makes sense"
        }
    }

    private func askForReminders() {
        SmartNotificationManager.shared.requestAuthorization { granted in
            DispatchQueue.main.async {
                withAnimation(.spring(duration: 0.35)) { remindersOn = granted }
                if granted {
                    SmartNotificationManager.shared.refreshReminders(stats: PlayerStats())
                }
            }
            AnalyticsManager.shared.track("onboarding_reminders_response", properties: ["granted": granted])
        }
    }

    private enum Exit: String { case play, explore, skip }

    private func complete(_ exit: Exit) {
        hasCompletedOnboarding = true

        // Anyone who didn't answer the reminder card is still asked, as
        // onboarding always did. Streak reminders are a large part of why
        // people come back, so this keeps the opt-in rate where it was.
        if remindersOn == nil {
            SmartNotificationManager.shared.requestAuthorization { granted in
                if granted {
                    SmartNotificationManager.shared.refreshReminders(stats: PlayerStats())
                }
            }
        }

        AnalyticsManager.shared.track("onboarding_completed", properties: [
            "exit": exit.rawValue,
            "last_step": page,
            "reminders": remindersOn.map { $0 ? "on" : "off" } ?? "asked_at_end",
        ])
        dismiss()
        if exit == .play {
            NotificationCenter.default.post(name: .roundsStartDailyCase, object: nil)
        }
    }
}

// MARK: - Page 1: Welcome

private struct WelcomePage: View {
    let isActive: Bool
    @State private var appeared = false

    var body: some View {
        OnboardingPageScroll {
            ZStack {
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 128, height: 128)
                    .shadow(color: .purple.opacity(0.35), radius: 24, y: 12)
                Image(systemName: "cross.case.fill")
                    .font(.system(size: 58, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .scaleEffect(appeared ? 1 : 0.5)
            .rotationEffect(.degrees(appeared ? 0 : -12))
            .padding(.top, 36)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                (Text("Welcome to ") + Text("Rounds").foregroundStyle(
                    LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)))
                    .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                    .multilineTextAlignment(.center)
                Text("One clinical case a day. Read the clues, make the diagnosis, keep your streak alive.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 12)

            VStack(spacing: 10) {
                FeatureRow(emoji: "🩺", title: "Real clinical vignettes", subtitle: "Written like the cases on your exams")
                FeatureRow(emoji: "🧠", title: "Built for Step 1", subtitle: "Practice clinical reasoning, not just recall")
                FeatureRow(emoji: "⏱️", title: "A few minutes a day", subtitle: "Small enough to never skip")
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 24)
        }
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.6)) { appeared = true }
        }
    }
}

private struct FeatureRow: View {
    let emoji: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Text(emoji)
                .font(.title2)
                .frame(width: 44, height: 44)
                .background(Circle().fill(.background))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.background.opacity(0.7)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Page 2: How a case works

/// A case playing itself: first clue, a wrong guess that opens the second
/// clue, then the right answer. Loops while the page is on screen.
private struct HowItWorksPage: View {
    let isActive: Bool
    @State private var step = 0   // 0 clue1 · 1 wrong guess · 2 clue2 · 3 solved
    @State private var cardVisible = true

    var body: some View {
        OnboardingPageScroll {
            OnboardingTitle(title: "How a case works",
                            subtitle: "You start with one clue. Each wrong guess opens the next one. Diagnose it before you run out.")

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Infectious Disease").pill(.blue)
                    Text("Medium").pill(.blue)
                    Spacer()
                }
                ClueRow(number: 1, text: "8-year-old with a tender, swollen lymph node in the armpit", revealed: true)
                if step >= 1 {
                    GuessBubble(text: "Lymphoma", correct: false)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
                ClueRow(number: 2, text: "Brought home a new kitten three weeks ago", revealed: step >= 2)
                if step >= 3 {
                    GuessBubble(text: "Cat scratch disease", correct: true)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.background))
            .shadow(color: .black.opacity(0.06), radius: 16, y: 8)
            .opacity(cardVisible ? 1 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Example case. Clue 1: an 8-year-old with a swollen lymph node in the armpit. A wrong guess, lymphoma, opens clue 2: a new kitten three weeks ago. The correct answer is cat scratch disease.")

            Text("Up to 5 clues and 5 guesses. Type any name for the diagnosis; common synonyms count.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: isActive) {
            guard isActive else { return }
            step = 0
            while !Task.isCancelled {
                for next in 1...3 {
                    try? await Task.sleep(for: .seconds(next == 1 ? 1.2 : 1.0))
                    if Task.isCancelled { return }
                    withAnimation(.spring(duration: 0.45)) { step = next }
                    if next == 1 { UINotificationFeedbackGenerator().notificationOccurred(.error) }
                }
                try? await Task.sleep(for: .seconds(2.6))
                if Task.isCancelled { return }
                // Fade out, reset unseen, fade back in. Animating the reset
                // itself collapsed the card with rows overlapping mid-way.
                withAnimation(.easeOut(duration: 0.25)) { cardVisible = false }
                try? await Task.sleep(for: .milliseconds(300))
                step = 0
                withAnimation(.easeIn(duration: 0.3)) { cardVisible = true }
            }
        }
    }
}

private struct ClueRow: View {
    let number: Int
    let text: String
    let revealed: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(revealed ? Color.blue : Color.gray.opacity(0.6)))
            if revealed {
                Text(text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            } else {
                Label("Locked", systemImage: "lock.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(revealed ? Color.blue.opacity(0.1) : Color.gray.opacity(0.08)))
    }
}

private struct GuessBubble: View {
    let text: String
    let correct: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: correct ? "checkmark.circle.fill" : "xmark.circle.fill")
            Text(text).fontWeight(.semibold)
            Spacer(minLength: 0)
            if correct { Text("🎉") }
        }
        .font(.subheadline)
        .foregroundStyle(correct ? Color.green : Color.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Capsule().fill((correct ? Color.green : Color.red).opacity(0.12)))
    }
}

// MARK: - Page 3: Smart beats lucky

/// The scoring lesson: on the same case, taking a clue beats guessing early.
/// A wrong guess costs 100 *and* opens a clue (another 50 at the end); asking
/// for the clue directly costs just the 50. Numbers follow
/// GameSession.calculateScore: 500 − 100 per guess − 50 per clue after the first.
private struct SmartBeatsLuckyPage: View {
    let isActive: Bool
    @State private var shown = false

    var body: some View {
        OnboardingPageScroll {
            OnboardingTitle(title: "Smart beats lucky",
                            subtitle: "Rounds rewards knowing what you know, and what you don't. Not sure yet? Take another clue. It costs far less than a wrong guess.")

            VStack(spacing: 12) {
                SharpestPathCard(shown: shown)
                PathCard(
                    title: "Guessed too early",
                    emoji: "🎯",
                    steps: [("xmark.circle.fill", .red, "Lymphoma", "−100"),
                            ("checkmark.circle.fill", .green, "Cat scratch disease", "on clue 2, −50")],
                    score: 250, tint: .orange, highlighted: false, shown: shown)
                PathCard(
                    title: "Took a clue first",
                    emoji: "💡",
                    steps: [("lightbulb.fill", .yellow, "Asked for clue 2", "−50"),
                            ("checkmark.circle.fill", .green, "Cat scratch disease", "first guess")],
                    score: 350, tint: .green, highlighted: true, shown: shown)
            }

            HStack(spacing: 8) {
                CostChip(label: "Each guess", value: "−100", tint: .red)
                CostChip(label: "Each extra clue", value: "−50", tint: .orange)
            }
        }
        .onChange(of: isActive) { _, active in
            shown = false
            guard active else { return }
            withAnimation(.spring(response: 0.6, dampingFraction: 0.7).delay(0.15)) { shown = true }
        }
        .onAppear {
            if isActive { withAnimation(.spring(response: 0.6, dampingFraction: 0.7)) { shown = true } }
        }
    }
}

private struct PathCard: View {
    let title: String
    let emoji: String
    let steps: [(String, Color, String, String)]
    let score: Int
    let tint: Color
    let highlighted: Bool
    let shown: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(emoji)
                    Text(title).font(.subheadline.weight(.bold))
                    if highlighted {
                        Text("Smarter").pill(.green)
                    }
                }
                ForEach(steps.indices, id: \.self) { i in
                    let step = steps[i]
                    HStack(spacing: 6) {
                        Image(systemName: step.0).foregroundStyle(step.1)
                        Text(step.2).fontWeight(.medium)
                        Text("· \(step.3)").foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                Text("\(shown ? score : 0)")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                    .monospacedDigit()
                Text("pts").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(highlighted ? Color.green.opacity(0.6) : Color.clear, lineWidth: 2))
        .shadow(color: .black.opacity(0.05), radius: 12, y: 6)
        .scaleEffect(shown && highlighted ? 1.02 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(score) points")
    }
}

/// The top of the scale: right on the first clue, with nothing spent.
private struct SharpestPathCard: View {
    let shown: Bool

    var body: some View {
        HStack(spacing: 14) {
            Text("🏆").font(.title)
            VStack(alignment: .leading, spacing: 2) {
                Text("Nailed it on clue 1").font(.subheadline.weight(.bold))
                Text("Our best players do this often. Sure? Go for it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                Text("\(shown ? 400 : 0)")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom))
                    .contentTransition(.numericText())
                    .monospacedDigit()
                Text("pts").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Color.yellow.opacity(0.18), Color.orange.opacity(0.10)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Nailed it on clue 1: 400 points, the best possible score")
    }
}

private struct CostChip: View {
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.system(.headline, design: .rounded).weight(.heavy)).foregroundStyle(tint)
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.opacity(0.7)))
    }
}

// MARK: - Page 4: Streak + reminders

private struct StreakPage: View {
    let isActive: Bool
    let remindersOn: Bool?
    let askForReminders: () -> Void
    @State private var lit = 0

    private let days = ["M", "T", "W", "T", "F", "S", "S"]

    var body: some View {
        OnboardingPageScroll {
            OnboardingTitle(title: "Keep the 🔥 going",
                            subtitle: "Play at least one case a day and your streak grows. Miss a day and it starts over.")

            HStack(spacing: 8) {
                ForEach(days.indices, id: \.self) { i in
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(i < lit ? AnyShapeStyle(LinearGradient(colors: [.orange, .red], startPoint: .top, endPoint: .bottom))
                                              : AnyShapeStyle(Color.gray.opacity(0.15)))
                                .frame(width: 38, height: 38)
                            Text("🔥")
                                .font(.system(size: 18))
                                .opacity(i < lit ? 1 : 0.25)
                                .scaleEffect(i == lit - 1 ? 1.25 : 1)
                        }
                        Text(days[i]).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.background))
            .shadow(color: .black.opacity(0.05), radius: 12, y: 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("A week of daily streak flames")

            HStack(spacing: 10) {
                Text("❄️").font(.title3)
                Text("Pro players get a free streak freeze every week, for the days life happens.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.cyan.opacity(0.1)))

            reminderCard
        }
        .task(id: isActive) {
            guard isActive else { return }
            lit = 0
            for i in 1...days.count {
                try? await Task.sleep(for: .milliseconds(180))
                if Task.isCancelled { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { lit = i }
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    @ViewBuilder
    private var reminderCard: some View {
        HStack(spacing: 12) {
            Image(systemName: remindersOn == true ? "bell.badge.fill" : "bell.fill")
                .font(.title3)
                .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .top, endPoint: .bottom))
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(remindersOn == true ? "Reminders are on" : "Want a nudge before it breaks?")
                    .font(.subheadline.weight(.semibold))
                Text(remindersOn == false
                     ? "No problem. You can turn them on later in Settings."
                     : "One friendly reminder on days you haven't played.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if remindersOn == nil {
                Button("Turn on", action: askForReminders)
                    .font(.subheadline.weight(.bold))
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.purple)
            } else if remindersOn == true {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.background))
        .shadow(color: .black.opacity(0.05), radius: 12, y: 6)
    }
}

// MARK: - Shared bits

private struct OnboardingPageScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 22) { content }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }
}

private struct OnboardingTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 20)
    }
}

private extension Text {
    func pill(_ tint: Color) -> some View {
        self.font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(0.12)))
    }
}

#Preview {
    OnboardingView()
}
