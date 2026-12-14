//
//  TodayStrip.swift
//  Rounds
//
//  One quiet row on the Play tab, above the daily case:
//    • today's goal ring (3 cases a day, as on the web),
//    • days until the exam, when an exam date is set,
//    • an Assignments chip, only when the student's faculty assigned anything.
//
//  Everything comes from `StudyProfileStore`, which reads the server.
//

import SwiftUI
import SwiftData
import UIKit

struct TodayStrip: View {
    /// Changes whenever a case finishes (the player's games-played count), so
    /// the ring and assignment statuses refresh after each play.
    let refreshKey: Int

    @Query private var todayEntries: [CaseHistoryEntry]
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingAssignments = false

    private var store: StudyProfileStore { StudyProfileStore.shared }

    init(refreshKey: Int) {
        self.refreshKey = refreshKey
        let start = Calendar.current.startOfDay(for: Date())
        _todayEntries = Query(filter: #Predicate<CaseHistoryEntry> { $0.playedAt >= start })
    }

    var body: some View {
        // Full labels when they fit; shorter ones on narrow phones.
        Group {
            if store.isEnabled {
                ViewThatFits(in: .horizontal) {
                    chips(ringCompact: false, examCompact: false)
                    chips(ringCompact: true, examCompact: false)
                    chips(ringCompact: true, examCompact: true)
                }
            }
        }
        .padding(.horizontal, 20)
        .animation(.spring(duration: 0.35), value: store.assignments.count)
        .animation(.spring(duration: 0.35), value: store.examDate)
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
    private func chips(ringCompact: Bool, examCompact: Bool) -> some View {
        HStack(spacing: 8) {
            GoalRingChip(done: store.todayCount(local: todayEntries.count), compact: ringCompact)

            if let days = store.daysUntilExam {
                ExamCountdownChip(days: days, compact: examCompact)
            }

            if !store.assignments.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showingAssignments = true
                } label: {
                    AssignmentsChip(open: store.openAssignmentCount)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityIdentifier("home.assignments")
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - Chips

/// Today's goal as a ring that closes. Same goal and colours as the web's GoalRing.
struct GoalRingChip: View {
    let done: Int
    var compact = false
    private var goal: Int { StudyProfileStore.dailyGoal }
    private var shown: Int { min(done, goal) }
    private var complete: Bool { shown >= goal }

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: CGFloat(shown) / CGFloat(goal))
                    .stroke(
                        complete
                            ? AnyShapeStyle(Color.green)
                            : AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.7), value: shown)
                if complete {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(.green)
                }
            }
            .frame(width: 18, height: 18)

            Text("\(shown)/\(goal)")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
            if !compact {
                Text("today")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .chipBackground(tint: complete ? .green : nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(complete
            ? "Daily goal complete: \(goal) cases today"
            : "Daily goal: \(shown) of \(goal) cases today")
        .accessibilityIdentifier("home.goalRing")
    }
}

/// "42 days to exam", or "Exam day" on the day itself.
struct ExamCountdownChip: View {
    let days: Int
    var compact = false

    private var label: String {
        if days == 0 { return "Exam day" }
        let unit = days == 1 ? "day" : "days"
        return compact ? "\(days) \(unit) left" : "\(days) \(unit) to exam"
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "calendar")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
            Text(label)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
        }
        .chipBackground(tint: nil)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(days == 0 ? "Exam day. You've got this." : "\(days) \(days == 1 ? "day" : "days") until your exam")
        .accessibilityIdentifier("home.examCountdown")
    }
}

struct AssignmentsChip: View {
    let open: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: open > 0 ? "checklist" : "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
            Text(open > 0 ? "\(open) due" : "Assigned")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .opacity(0.8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule().fill(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
        )
        .shadow(color: .purple.opacity(0.25), radius: 4, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(open > 0 ? "Assignments: \(open) due" : "Assignments: all done")
        .accessibilityHint("Opens what your school assigned")
    }
}

private extension View {
    func chipBackground(tint: Color?) -> some View {
        self
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(tint.map { $0.opacity(0.14) } ?? Color(.secondarySystemBackground))
            )
            .foregroundStyle(tint ?? .primary)
    }
}
