//
//  TrainingGroundView.swift
//  Rounds
//
//  One home for learning from mistakes, in three sections that each answer
//  one question (TRAINING_GROUND_LAYOUT.md, shared with the web):
//
//    Today          "What should I do now?"     reviews due + today's Rx set
//    Your patterns  "Where am I losing points?" topics you miss + how you reason
//    Library        "Where's that thing I saw?" past cases, illness scripts, study plan
//
//  The engines are unchanged: FSRS reviews (TrainingGround.swift), Rounds Rx
//  and the fingerprint (ReasoningStore), Weak Spots (MissedItem).
//

import SwiftUI
import SwiftData
import UIKit

// MARK: - Shared counts

extension ReasoningStore {
    /// Today's Rx cases not played yet (0 when Rx is off or has no set).
    var rxLeftToday: Int {
        guard Self.rxEnabled, isTraining, let rx, rx.plan != nil else { return 0 }
        return rx.slots.filter { $0.play == nil }.count
    }
}

// MARK: - Progress tab card

struct TrainingGroundCard: View {
    @Query private var history: [CaseHistoryEntry]
    @State private var reasoning = ReasoningStore.shared
    let action: () -> Void

    var body: some View {
        let deck = TrainingGround.deck(history: history, library: TrainingGround.library())
        let summary = TrainingGroundScheduler.summarize(deck, startOfToday: TrainingGround.startOfToday)
        let forToday = summary.dueToday + reasoning.rxLeftToday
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
                    Text(subtitle(deckIsEmpty: deck.isEmpty, forToday: forToday))
                        .font(.caption).foregroundStyle(.white.opacity(0.9))
                }
                Spacer()
                if forToday > 0 {
                    Text("\(forToday) for today")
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
        .task { await reasoning.refresh() }
        .accessibilityLabel("Training Ground, \(subtitle(deckIsEmpty: deck.isEmpty, forToday: forToday))")
    }

    private func subtitle(deckIsEmpty: Bool, forToday: Int) -> String {
        if forToday > 0 { return "Your training for today, in one tap" }
        if deckIsEmpty { return "Learn from every case you miss" }
        return "All caught up · your patterns and library"
    }
}

// MARK: - Hub

struct TrainingGroundView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var history: [CaseHistoryEntry]
    @Query(sort: \MissedItem.timestamp, order: .reverse) private var misses: [MissedItem]

    @State private var reasoning = ReasoningStore.shared
    @State private var showingWeakSpots = false
    @State private var showingStudyPlan = false
    @State private var showingHistory = false
    @State private var showingScripts = false
    @State private var showingPaywall = false
    @State private var showingReview = false
    @State private var reviewStart: MedicalCase?
    @State private var rxCase: RxContent.RxCaseRoute?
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
                VStack(alignment: .leading, spacing: 28) {
                    section("Today", promise: "Your training for today, in one tap.") {
                        todayCard(summary: summary, due: due, deck: deck, library: library)
                    }
                    if hasPatterns(deck: deck) {
                        section("Your patterns", promise: "Where you lose points, and why.") {
                            patternsCard(deck: deck)
                        }
                    }
                    section("Library", promise: "Look anything up.") {
                        libraryCard
                    }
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
            .navigationDestination(item: $rxCase) { route in
                if let medicalCase = CaseStore.shared.cases.first(where: { $0.id == route.caseID }) {
                    GameView(medicalCase: medicalCase, caseContext: .category(medicalCase.category), rxTrait: route.trait)
                }
            }
            .onChange(of: rxCase) { _, now in
                // Back from an Rx case: today's set now shows the play.
                if now == nil { Task { await reasoning.refresh(force: true) } }
            }
            .sheet(isPresented: $showingWeakSpots) { WeakSpotsView() }
            .sheet(isPresented: $showingStudyPlan) { StudyPlanView() }
            .sheet(isPresented: $showingHistory) { CaseHistoryView() }
            .sheet(isPresented: $showingScripts) { IllnessScriptsView() }
            .sheet(isPresented: $showingPaywall) { RoundsPaywallView() }
            .task { await reasoning.refresh() }
        }
        .onAppear {
            AnalyticsManager.shared.track("training_ground_opened", properties: [
                "due": summary.dueToday, "deck": deck.count, "rx_left": reasoning.rxLeftToday,
            ])
        }
    }

    // MARK: Section frame

    private func section<Content: View>(_ title: String, promise: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text(promise)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            content()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: 1. Today

    /// Today's Rx set, only once the player has opted in to daily practice.
    private var rxPlan: RxPlan? {
        ReasoningStore.rxEnabled && reasoning.isTraining ? reasoning.rx?.plan : nil
    }

    private func todayCard(summary: TrainingGroundScheduler.Summary, due: [TrainingGroundScheduler.Card],
                           deck: [TrainingGroundScheduler.Card], library: [UUID: MedicalCase]) -> some View {
        let rxLeft = reasoning.rxLeftToday
        let total = summary.dueToday + rxLeft
        return card {
            VStack(spacing: 0) {
                if total > 0 {
                    VStack(spacing: 2) {
                        Text("\(total)")
                            .font(.system(size: 52, weight: .bold, design: .rounded))
                            .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                        Text("for today")
                            .font(.system(.headline, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 18)
                    .padding(.bottom, 10)
                    .accessibilityElement(children: .combine)
                } else {
                    caughtUp(summary: summary, deckIsEmpty: deck.isEmpty)
                }

                // The queue, each part saying why it's here.
                if summary.dueToday > 0 {
                    Divider().padding(.leading, 60)
                    queueRow(icon: "arrow.counterclockwise", colors: [.blue, .purple],
                             title: summary.dueToday == 1 ? "1 case coming back" : "\(summary.dueToday) cases coming back",
                             tag: reviewTag(due.first), trailing: nil)
                }
                if let plan = rxPlan, let rx = reasoning.rx {
                    Divider().padding(.leading, 60)
                    NavigationLink { RxContent() } label: {
                        queueRow(icon: "pills.fill", colors: [.purple, .pink],
                                 title: "Today's habit set · Rounds Rx",
                                 tag: "\(plan.emoji) Trains your \((reasoning.fingerprint?.growth?.label ?? plan.name).lowercased()) · \(plan.chip.lowercased())",
                                 trailing: rxLeft > 0 ? "\(rxLeft) left" : "Done · \(rx.met)/\(RoundsRx.size)",
                                 chevron: true)
                    }
                    .buttonStyle(.plain)
                }

                if total > 0 {
                    GatePrimaryButton(title: "Start", busyTitle: "", isBusy: false, isEnabled: true) {
                        startNext(due: due, library: library)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    if summary.dueToday > 0 {
                        Text("Reviews are free and don't touch your score or streak.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 8)
                            .padding(.horizontal, 16)
                    }
                }

                if !deck.isEmpty {
                    NavigationLink {
                        ScheduleDetailView(deck: deck, summary: summary)
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(summary.inRotation) in rotation · \(summary.mastered) mastered")
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, total > 0 ? 4 : 0)
                } else {
                    Spacer().frame(height: 16)
                }
            }
        }
    }

    private func caughtUp(summary: TrainingGroundScheduler.Summary, deckIsEmpty: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: deckIsEmpty ? "sparkles" : "checkmark.seal.fill")
                .font(.system(size: 36))
                .foregroundStyle(deckIsEmpty ? .purple : .green)
            Text(deckIsEmpty ? "Nothing here yet" : "All caught up")
                .font(.system(.title3, design: .rounded).weight(.bold))
            Text(caughtUpLine(summary: summary, deckIsEmpty: deckIsEmpty))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private func caughtUpLine(summary: TrainingGroundScheduler.Summary, deckIsEmpty: Bool) -> String {
        if deckIsEmpty { return "When you miss a case, it comes back here just before you'd forget it." }
        guard let next = summary.nextDueAt else { return "Nothing comes back this week." }
        let days = TrainingGround.daysFromToday(to: next)
        return days <= 1 ? "Your next case comes back tomorrow." : "Your next case comes back in \(days) days."
    }

    /// "Next: Neurology · missed 9 days ago". Category only, never the answer.
    private func reviewTag(_ card: TrainingGroundScheduler.Card?) -> String {
        guard let card else { return "Coming back" }
        let category = card.category.isEmpty ? "A case" : card.category
        return "Next: \(category) · \(TrainingGround.missedLine(card).lowercased())"
    }

    private func queueRow(icon: String, colors: [Color], title: String, tag: String,
                          trailing: String?, chevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.subheadline, design: .rounded).weight(.semibold))
                Text(tag).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing).font(.caption.weight(.semibold)).foregroundStyle(.purple)
            }
            if chevron {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// One queue: reviews first (most overdue first), then today's Rx cases.
    private func startNext(due: [TrainingGroundScheduler.Card], library: [UUID: MedicalCase]) {
        if let first = due.first.flatMap({ library[$0.caseID] }) {
            session = ReviewSession()
            reviewStart = first
            showingReview = true
            AnalyticsManager.shared.track("training_review_started", properties: ["due": due.count])
            return
        }
        if let plan = rxPlan,
           let slot = reasoning.rx?.slots.first(where: { $0.play == nil }),
           let id = UUID(uuidString: slot.caseID) {
            rxCase = RxContent.RxCaseRoute(caseID: id, trait: plan.trait)
            AnalyticsManager.shared.track("training_rx_started", properties: ["trait": plan.trait.rawValue])
        }
    }

    // MARK: 2. Your patterns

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

    private var fingerprint: Fingerprint? {
        guard ReasoningStore.fingerprintEnabled, let fp = reasoning.fingerprint, fp.cases > 0 else { return nil }
        return fp
    }

    private func hasPatterns(deck: [TrainingGroundScheduler.Card]) -> Bool {
        !topTopics(deck: deck).isEmpty || fingerprint != nil
    }

    private func patternsCard(deck: [TrainingGroundScheduler.Card]) -> some View {
        let topics = topTopics(deck: deck)
        return card {
            VStack(alignment: .leading, spacing: 0) {
                if !topics.isEmpty {
                    Button { showingWeakSpots = true } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            halfHeader(icon: "square.stack.3d.up.fill", color: .orange,
                                       title: "Topics", subtitle: "What you miss")
                            FlowChips(items: topics.map { "\($0.topic) · \($0.count)" })
                                .padding(.leading, 44)
                        }
                        .padding(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if !topics.isEmpty && fingerprint != nil { Divider().padding(.leading, 60) }
                if let fp = fingerprint {
                    if fp.unlocked {
                        NavigationLink { FingerprintContent() } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                halfHeader(icon: "touchid", color: .blue, title: "Habits", subtitle: "How you reason")
                                Text(habitLine(fp))
                                    .font(.subheadline.weight(.medium))
                                    .padding(.leading, 44)
                            }
                            .padding(16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            halfHeader(icon: "touchid", color: .blue, title: "Habits", subtitle: "How you reason",
                                       chevron: false)
                            let left = max(0, fp.unlockAt - fp.cases)
                            Text(left == 1 ? "1 more case to reveal it" : "\(left) more cases to reveal it")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 44)
                        }
                        .padding(16)
                    }
                }
            }
        }
    }

    /// "🔁 The Comeback Kid · Habit to train: first guess"
    private func habitLine(_ fp: Fingerprint) -> String {
        let name = fp.archetype.map { "\($0.emoji) \($0.name)" } ?? "Your reasoning style"
        if let growth = fp.growth { return "\(name) · Habit to train: \(growth.label.lowercased())" }
        return name
    }

    private func halfHeader(icon: String, color: Color, title: String, subtitle: String,
                            chevron: Bool = true) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(.headline, design: .rounded))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if chevron { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
        }
    }

    // MARK: 3. Library

    private var libraryCard: some View {
        card {
            VStack(spacing: 0) {
                libraryRow(icon: "clock.arrow.circlepath", color: .cyan, title: "Past cases",
                           subtitle: "Every case you've played.", locked: !isPro) {
                    if isPro { showingHistory = true } else { showingPaywall = true }
                }
                Divider().padding(.leading, 60)
                libraryRow(icon: "book.closed.fill", color: .teal, title: "Illness scripts",
                           subtitle: "The disease behind every case.", locked: false) {
                    showingScripts = true
                }
                Divider().padding(.leading, 60)
                libraryRow(icon: "list.bullet.clipboard.fill", color: .indigo, title: "Study plan",
                           subtitle: "A reading list built from your misses.", locked: !isPro) {
                    if isPro { showingStudyPlan = true } else { showingPaywall = true }
                }
            }
        }
    }

    private func libraryRow(icon: String, color: Color, title: String, subtitle: String,
                            locked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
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
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Schedule detail (behind "N in rotation · M mastered")

/// The 7-day forecast, what's coming back (no diagnoses), and how it works.
struct ScheduleDetailView: View {
    let deck: [TrainingGroundScheduler.Card]
    let summary: TrainingGroundScheduler.Summary

    var body: some View {
        let today = TrainingGround.startOfToday
        ScrollView {
            VStack(spacing: 16) {
                forecast(today: today)
                upNext
                Text("Cases you miss come back just before you'd forget them, using FSRS, the scheduler Anki uses. Each review pushes the next one further out.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .padding()
            .adaptiveContentWidth()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Coming back")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func forecast(today: Date) -> some View {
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
                stat(summary.inRotation, "In rotation", .blue)
                Divider().frame(height: 32)
                stat(summary.mastered, "Mastered", .green)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var upNext: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Up next")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .padding(.bottom, 8)
            ForEach(Array(deck.prefix(8).enumerated()), id: \.element.caseID) { index, card in
                if index > 0 { Divider() }
                HStack(spacing: 12) {
                    Circle()
                        .fill(card.state.isMastered ? Color.green : Color.purple.opacity(0.6))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.category.isEmpty ? "Case" : card.category)
                            .font(.subheadline.weight(.medium))
                        Text(TrainingGround.missedLine(card))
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

    private func dayLabel(_ index: Int, today: Date) -> String {
        if index == 0 { return "Today" }
        let date = Calendar.current.date(byAdding: .day, value: index, to: today) ?? today
        return date.formatted(.dateTime.weekday(.abbreviated))
    }

    private func stat(_ value: Int, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func dueLabel(_ card: TrainingGroundScheduler.Card) -> String {
        switch TrainingGround.daysFromToday(to: card.state.dueAt) {
        case ..<1: return "Due now"
        case 1: return "Tomorrow"
        case let n: return "In \(n) days"
        }
    }
}

// MARK: - Review banner (play screen)

/// The review counterpart of `RxBanner`: says why this case is back.
struct ReviewBanner: View {
    let caseID: UUID
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        let card = TrainingGround.deck(context: modelContext).first { $0.caseID == caseID }
        HStack(spacing: 12) {
            Image(systemName: "arrow.counterclockwise")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text("Coming back".uppercased())
                    .font(.system(.caption2, design: .rounded).weight(.semibold))
                    .tracking(0.5)
                    .foregroundStyle(.purple)
                Text(card.map { TrainingGround.missedLine($0) } ?? "A case you missed")
                    .font(.subheadline)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Capsules on one line, wrapping onto the next only when they don't fit.
private struct FlowChips: View {
    let items: [String]
    var body: some View {
        WrapLayout(spacing: 6) { chips }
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

/// Left-aligned rows that wrap, like words in a sentence.
private struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
