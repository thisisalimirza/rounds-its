//
//  StudyHomeViews.swift
//  Rounds
//
//  The study bits on the home tabs, kept small so the app doesn't feel busy:
//    • StreakStudyLine: one quiet line inside the Progress tab's streak card,
//      today's goal ring (3 a day as on the web, or the player's own goal)
//      and, only when an exam date is set, the days left ("42 days to Step 1").
//    • DailyGoalPill: the same goal on the Play tab, above the daily case,
//      with a menu to change it. Turns green when it's met.
//    • AssignmentsHomeRow: one slim row on the Play tab, shown only when the
//      student's faculty assigned something. Opens the list.
//
//  Everything comes from `StudyProfileStore`, which reads the server.
//

import SwiftUI
import SwiftData
import UIKit

// MARK: - Streak card line

struct StreakStudyLine: View {
    /// Changes when a case finishes (games played), so the ring refreshes.
    let refreshKey: Int

    @Query private var todayEntries: [CaseHistoryEntry]
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(StudyProfileStore.dailyGoalKey) private var storedGoal = StudyProfileStore.defaultDailyGoal

    private var store: StudyProfileStore { StudyProfileStore.shared }
    private var goal: Int { StudyProfileStore.dailyGoal(storedGoal) }

    init(refreshKey: Int) {
        self.refreshKey = refreshKey
        let start = Calendar.current.startOfDay(for: Date())
        _todayEntries = Query(filter: #Predicate<CaseHistoryEntry> { $0.playedAt >= start })
    }

    private var done: Int { min(store.todayCount(local: todayEntries.count), goal) }

    var body: some View {
        Group {
            if store.isEnabled {
                HStack(spacing: 6) {
                    GoalRing(done: done, goal: goal, size: 14, lineWidth: 2.5)
                    Text(done >= goal
                         ? "Daily goal done"
                         : "\(done) of \(goal) today")
                    if let days = store.daysUntilExam {
                        Text("·").foregroundStyle(.tertiary)
                        Text(days == 0 ? "\(store.targetExam?.name ?? "Exam") day" : "\(days) \(days == 1 ? "day" : "days") to \(examName)")
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(.caption, design: .rounded).weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
                .accessibilityIdentifier("progress.studyLine")
            }
        }
        .task(id: "\(refreshKey)-\(AccountManager.shared.authUserID?.uuidString ?? "")") {
            guard store.isEnabled else { return }
            await store.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, store.isEnabled { Task { await store.refresh() } }
        }
    }

    /// "Step 1", "Step 2 CK", or "exam" when no exam is chosen.
    private var examName: String { store.targetExam?.name ?? "exam" }

    private var accessibilityText: String {
        var parts = ["Daily goal: \(done) of \(goal) cases today"]
        if let days = store.daysUntilExam {
            parts.append(days == 0 ? "\(store.targetExam?.name ?? "Exam") day" : "\(days) days until \(examName)")
        }
        return parts.joined(separator: ". ")
    }
}

// MARK: - Play tab row

struct AssignmentsHomeRow: View {
    let refreshKey: Int

    @Environment(\.scenePhase) private var scenePhase
    @State private var showingAssignments = false

    private var store: StudyProfileStore { StudyProfileStore.shared }

    var body: some View {
        Group {
            if store.isEnabled, !store.assignments.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showingAssignments = true
                } label: {
                    row
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.horizontal, 20)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .accessibilityIdentifier("home.assignments")
            }
        }
        .animation(.spring(duration: 0.35), value: store.assignments.isEmpty)
        .task(id: "\(refreshKey)-\(AccountManager.shared.authUserID?.uuidString ?? "")") {
            guard store.isEnabled else { return }
            await store.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, store.isEnabled { Task { await store.refresh() } }
        }
        .sheet(isPresented: $showingAssignments) {
            AssignmentsView()
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-assignmentsPreview") { showingAssignments = true }
        }
        #endif
    }

    private var subtitle: String {
        let open = store.assignments.filter { $0.status == .open }
        guard let next = open.first else { return "All done. Nice work." }
        return "Next: \(next.title) · due \(StudyProfileStore.shortLabel(next.dueOn))"
    }

    private var row: some View {
        HStack(spacing: 10) {
            Image(systemName: "checklist")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Assignments")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if store.openAssignmentCount > 0 {
                Text("\(store.openAssignmentCount) due")
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)))
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.systemBackground).opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.purple.opacity(0.15), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.openAssignmentCount > 0
            ? "Assignments: \(store.openAssignmentCount) due. \(subtitle)"
            : "Assignments: all done")
        .accessibilityHint("Opens what your school assigned")
    }
}

// MARK: - Play tab goal

/// Today's progress toward the daily goal, on the Play tab before the player
/// picks a case: "2 of 3 today" with a ring that fills, green with a check
/// and a light haptic once the goal is met. Tapping it offers the goal choices.
struct DailyGoalPill: View {
    @Query private var todayEntries: [CaseHistoryEntry]
    @AppStorage(StudyProfileStore.dailyGoalKey) private var storedGoal = StudyProfileStore.defaultDailyGoal
    /// Pops the check once when the goal is met while the pill is on screen.
    @State private var celebrate = false

    private var store: StudyProfileStore { StudyProfileStore.shared }
    private var goal: Int { StudyProfileStore.dailyGoal(storedGoal) }
    private var done: Int { min(store.todayCount(local: todayEntries.count), goal) }
    private var complete: Bool { done >= goal }

    init() {
        let start = Calendar.current.startOfDay(for: Date())
        _todayEntries = Query(filter: #Predicate<CaseHistoryEntry> { $0.playedAt >= start })
    }

    var body: some View {
        if store.isEnabled {
            Menu {
                Picker("Daily goal", selection: $storedGoal) {
                    ForEach(StudyProfileStore.dailyGoalChoices, id: \.self) { n in
                        Text("\(n) \(n == 1 ? "case" : "cases") a day").tag(n)
                    }
                }
            } label: {
                pill
            }
            .menuOrder(.fixed)
            .buttonStyle(PressableButtonStyle())
            .sensoryFeedback(.success, trigger: complete) { old, new in !old && new }
            .onChange(of: complete) { old, new in
                guard !old, new else { return }
                celebrate = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.2))
                    celebrate = false
                }
            }
            .accessibilityLabel(complete
                ? "Daily goal done: \(goal) of \(goal) cases today"
                : "Daily goal: \(done) of \(goal) cases today")
            .accessibilityHint("Change your daily goal")
            .accessibilityIdentifier("home.dailyGoal")
        }
    }

    private var pill: some View {
        HStack(spacing: 6) {
            ZStack {
                GoalRing(done: done, goal: goal, size: 16, lineWidth: 2.5)
                if complete {
                    Image(systemName: "checkmark")
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundStyle(.green)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .scaleEffect(celebrate ? 1.35 : 1)
            .animation(.spring(response: 0.35, dampingFraction: 0.45), value: celebrate)

            Text(complete ? "Daily goal done" : "\(done) of \(goal) today")
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .foregroundStyle(complete ? AnyShapeStyle(Color.green) : AnyShapeStyle(Color.primary))
                .monospacedDigit()
                .contentTransition(.numericText())
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(complete ? Color.green.opacity(0.14) : Color(.systemBackground).opacity(0.85))
        )
        .overlay(
            Capsule().stroke(complete ? Color.green.opacity(0.3) : Color.purple.opacity(0.15), lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.3), value: complete)
        .animation(.easeOut(duration: 0.3), value: done)
    }
}

// MARK: - Ring

/// Today's goal as a ring that closes: blue→purple while going, green when done
/// (the web's GoalRing colours).
struct GoalRing: View {
    let done: Int
    let goal: Int
    var size: CGFloat = 18
    var lineWidth: CGFloat = 3

    private var complete: Bool { done >= goal }

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(done, goal)) / CGFloat(goal))
                .stroke(
                    complete
                        ? AnyShapeStyle(Color.green)
                        : AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.7), value: done)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
