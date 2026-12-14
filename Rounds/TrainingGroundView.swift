//
//  TrainingGroundView.swift
//  Rounds
//
//  One home for learning from mistakes: due reviews (FSRS), Weak Spots, the
//  Study Plan and Past Cases. Reached from the Training Ground card on the
//  Progress tab. See TrainingGround.swift for how the schedule is built.
//

import SwiftUI
import SwiftData
import UIKit

// MARK: - Progress tab card

struct TrainingGroundCard: View {
    @Query private var history: [CaseHistoryEntry]
    let action: () -> Void

    var body: some View {
        let deck = TrainingGround.deck(history: history, library: TrainingGround.library())
        let summary = TrainingGroundScheduler.summarize(deck, startOfToday: TrainingGround.startOfToday)
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "dumbbell.fill")
                    .font(.title2).foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Training Ground")
                        .font(.system(.headline, design: .rounded)).foregroundStyle(.white)
                    Text(subtitle(deck: deck, summary: summary))
                        .font(.caption).foregroundStyle(.white.opacity(0.9))
                }
                Spacer()
                if summary.dueToday > 0 {
                    Text("\(summary.dueToday) due")
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white.opacity(0.25), in: Capsule())
                        .foregroundStyle(.white)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.9))
            }
            .padding()
            .background(
                LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .shadow(color: .purple.opacity(0.25), radius: 6, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Training Ground, \(subtitle(deck: deck, summary: summary))")
    }

    private func subtitle(deck: [TrainingGroundScheduler.Card], summary: TrainingGroundScheduler.Summary) -> String {
        if deck.isEmpty { return "Cases you miss come back here to review" }
        if summary.dueToday > 0 {
            return summary.dueToday == 1 ? "1 case ready to review" : "\(summary.dueToday) cases ready to review"
        }
        return "All caught up · weak spots, study plan, past cases"
    }
}

// MARK: - Hub

struct TrainingGroundView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var history: [CaseHistoryEntry]
    @Query(sort: \MissedItem.timestamp, order: .reverse) private var misses: [MissedItem]

    @State private var showingWeakSpots = false
    @State private var showingStudyPlan = false
    @State private var showingHistory = false
    @State private var showingPaywall = false
    @State private var showingReview = false
    @State private var reviewStart: MedicalCase?
    @State private var session = ReviewSession()

    private var isPro: Bool { SubscriptionManager.shared.isProUser }

    /// Cases done in the current review run, so a swipe never repeats one.
    final class ReviewSession { var done: Set<UUID> = [] }

    var body: some View {
        let library = TrainingGround.library()
        let deck = TrainingGround.deck(history: history, library: library)
        let today = TrainingGround.startOfToday
        let summary = TrainingGroundScheduler.summarize(deck, startOfToday: today)
        let due = TrainingGroundScheduler.dueCards(deck, startOfToday: today)

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    dueCard(summary: summary, due: due, library: library, deckIsEmpty: deck.isEmpty)
                    if !deck.isEmpty {
                        forecastCard(summary: summary, today: today)
                    }
                    weakSpotsCard(deck: deck)
                    // "Your reasoning" (Rounds Rx, Reasoning Fingerprint): one
                    // compact section, hidden while it has nothing to show.
                    TrainingGroundReasoningSection()
                    toolsCard
                    if !deck.isEmpty {
                        upNextCard(deck: deck)
                    }
                    Text("Cases you miss come back just before you'd forget them, using FSRS, the scheduler Anki uses.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                }
                .padding()
                .adaptiveContentWidth()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Training Ground")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showingReview) {
                if let start = reviewStart {
                    GameView(
                        medicalCase: start,
                        caseContext: .random,
                        onRequestNextCase: { [session, modelContext] _, current in
                            session.done.insert(current)
                            return TrainingGround.nextDueCase(context: modelContext, skipping: session.done)
                        },
                        isReview: true
                    )
                }
            }
            .sheet(isPresented: $showingWeakSpots) { WeakSpotsView() }
            .sheet(isPresented: $showingStudyPlan) { StudyPlanView() }
            .sheet(isPresented: $showingHistory) { CaseHistoryView() }
            .sheet(isPresented: $showingPaywall) { RoundsPaywallView() }
        }
        .onAppear {
            AnalyticsManager.shared.track("training_ground_opened", properties: [
                "due": summary.dueToday, "deck": deck.count,
            ])
        }
    }

    // MARK: Due today

    private func dueCard(summary: TrainingGroundScheduler.Summary, due: [TrainingGroundScheduler.Card],
                         library: [UUID: MedicalCase], deckIsEmpty: Bool) -> some View {
        VStack(spacing: 14) {
            if summary.dueToday > 0 {
                VStack(spacing: 4) {
                    Text("\(summary.dueToday)")
                        .font(.system(size: 52, weight: .bold, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                    Text(summary.dueToday == 1 ? "case due today" : "cases due today")
                        .font(.system(.headline, design: .rounded))
                    Text("Free for everyone. Reviews don't touch your score or streak.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                GatePrimaryButton(title: "Start review", busyTitle: "", isBusy: false, isEnabled: true) {
                    guard let first = due.first.flatMap({ library[$0.caseID] }) else { return }
                    session = ReviewSession()
                    reviewStart = first
                    showingReview = true
                    AnalyticsManager.shared.track("training_review_started", properties: ["due": summary.dueToday])
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: deckIsEmpty ? "sparkles" : "checkmark.seal.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(deckIsEmpty ? .purple : .green)
                    Text(deckIsEmpty ? "Nothing to review yet" : "All caught up")
                        .font(.system(.title3, design: .rounded).weight(.bold))
                    Text(caughtUpLine(summary: summary, deckIsEmpty: deckIsEmpty))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func caughtUpLine(summary: TrainingGroundScheduler.Summary, deckIsEmpty: Bool) -> String {
        if deckIsEmpty { return "When you miss a case, it comes back here a few days later." }
        guard let next = summary.nextDueAt else { return "Nothing due this week." }
        let days = TrainingGround.daysFromToday(to: next)
        return days <= 1 ? "Your next case is due tomorrow." : "Your next case is due in \(days) days."
    }

    // MARK: Forecast

    private func forecastCard(summary: TrainingGroundScheduler.Summary, today: Date) -> some View {
        let peak = max(1, summary.forecast.max() ?? 1)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Next 7 days")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(summary.forecast.enumerated()), id: \.offset) { index, count in
                    VStack(spacing: 4) {
                        Text(count > 0 ? "\(count)" : "")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(index == 0 ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .bottom, endPoint: .top))
                                             : AnyShapeStyle(Color.purple.opacity(count > 0 ? 0.45 : 0.12)))
                            .frame(height: max(4, 56 * CGFloat(count) / CGFloat(peak)))
                        Text(dayLabel(index, today: today))
                            .font(.caption2)
                            .foregroundStyle(index == 0 ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(height: 92, alignment: .bottom)
            HStack(spacing: 0) {
                statTile(value: summary.inRotation, label: "In rotation", color: .blue)
                Divider().frame(height: 32)
                statTile(value: summary.mastered, label: "Mastered", color: .green)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func dayLabel(_ index: Int, today: Date) -> String {
        if index == 0 { return "Today" }
        let date = Calendar.current.date(byAdding: .day, value: index, to: today) ?? today
        return date.formatted(.dateTime.weekday(.abbreviated))
    }

    private func statTile(value: Int, label: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Weak spots

    private func topTopics(deck: [TrainingGroundScheduler.Card]) -> [(topic: String, count: Int)] {
        var counts: [String: Int] = [:]
        if TrainingGround.isSampleMode {
            for card in deck { counts[card.category, default: 0] += 1 }
        } else {
            for miss in misses where miss.sourceKind?.isWrongAnswer ?? true {
                counts[miss.topic.isEmpty ? "General" : miss.topic, default: 0] += 1
            }
        }
        return counts.map { (topic: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.topic < $1.topic }
            .prefix(3).map { $0 }
    }

    private func weakSpotsCard(deck: [TrainingGroundScheduler.Card]) -> some View {
        let topics = topTopics(deck: deck)
        return Button { showingWeakSpots = true } label: {
            VStack(alignment: .leading, spacing: 10) {
                rowHeader(icon: "brain.head.profile", color: .orange, title: "Weak spots",
                          subtitle: topics.isEmpty ? "What you've missed across all modes" : "Your most-missed topics")
                if !topics.isEmpty {
                    FlowChips(items: topics.map { "\($0.topic) · \($0.count)" })
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Study plan + past cases

    private var toolsCard: some View {
        VStack(spacing: 0) {
            Button {
                if isPro { showingStudyPlan = true } else { showingPaywall = true }
            } label: {
                rowHeader(icon: "list.bullet.clipboard.fill", color: .indigo, title: "Study plan",
                          subtitle: "A plan built from your weak spots", locked: !isPro)
                    .padding(16)
            }
            .buttonStyle(.plain)
            Divider().padding(.leading, 60)
            Button {
                if isPro { showingHistory = true } else { showingPaywall = true }
            } label: {
                rowHeader(icon: "clock.arrow.circlepath", color: .cyan, title: "Past cases",
                          subtitle: "Every case you've played, to look back on", locked: !isPro)
                    .padding(16)
            }
            .buttonStyle(.plain)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func rowHeader(icon: String, color: Color, title: String, subtitle: String, locked: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(.headline, design: .rounded))
                    if locked { ProBadge(size: .small) }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    // MARK: Up next (no diagnoses: no spoilers)

    private func upNextCard(deck: [TrainingGroundScheduler.Card]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Up next")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .padding(.bottom, 8)
            ForEach(Array(deck.prefix(6).enumerated()), id: \.element.caseID) { index, card in
                if index > 0 { Divider() }
                HStack(spacing: 12) {
                    Circle()
                        .fill(card.state.isMastered ? Color.green : Color.purple.opacity(0.6))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.category.isEmpty ? "Case" : card.category)
                            .font(.subheadline.weight(.medium))
                        Text(missedLine(card))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(dueLabel(card))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TrainingGround.daysFromToday(to: card.state.dueAt) <= 0 ? .purple : .secondary)
                }
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func missedLine(_ card: TrainingGroundScheduler.Card) -> String {
        guard let lapse = card.state.lastLapseAt else { return "Reviewed" }
        switch -TrainingGround.daysFromToday(to: lapse) {
        case ..<1: return "Missed today"
        case 1: return "Missed yesterday"
        case let n: return "Missed \(n) days ago"
        }
    }

    private func dueLabel(_ card: TrainingGroundScheduler.Card) -> String {
        switch TrainingGround.daysFromToday(to: card.state.dueAt) {
        case ..<1: return "Due now"
        case 1: return "Tomorrow"
        case let n: return "In \(n) days"
        }
    }
}

/// Small wrapping row of capsules.
private struct FlowChips: View {
    let items: [String]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(alignment: .leading, spacing: 6) { chips }
        }
    }
    @ViewBuilder private var chips: some View {
        ForEach(items, id: \.self) { item in
            Text(item)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .foregroundStyle(.orange)
        }
    }
}
