//
//  AssignmentsView.swift
//  Rounds
//
//  What the student's faculty assigned, from `my_faculty_assignments`, the
//  same list the web shows on its home page and at /app/assignments.
//
//  Done / Late / Open is the server's answer, worked out from case_history.
//  Only plays made after the assignment was set count: one on or before the
//  due day is Done, only later ones is Late, none is Open. Playing the case
//  (or a case in the topic) on either app is what marks it; there is no
//  separate "mark done" button on the web either.
//
//  An unplayed case assignment is shown as "Assigned case N", never by its
//  diagnosis (FacultyAssignment.displayTitle): the diagnosis is the answer.
//

import SwiftUI
import SwiftData
import UIKit

struct AssignmentsView: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var history: [CaseHistoryEntry]
    @State private var playing: AssignedPlay?
    @State private var showingPaywall = false
    @State private var unavailable: String?

    private var store: StudyProfileStore { StudyProfileStore.shared }
    private var subscription: SubscriptionManager { SubscriptionManager.shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("From your school, with the day they are due.")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)

                    if store.assignments.isEmpty {
                        Text("Nothing is assigned right now.")
                            .font(.system(.body, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                    } else {
                        ForEach(store.assignments) { item in
                            Button { open(item) } label: { AssignmentRow(item: item) }
                                .buttonStyle(PressableButtonStyle())
                        }
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Assignments")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable { await store.refresh() }
            .navigationDestination(item: $playing) { play in
                GameView(
                    medicalCase: play.medicalCase,
                    caseContext: play.topic.map { .category($0) } ?? .random,
                    onRequestNextCase: { _, excludingID in
                        guard let topic = play.topic else { return nil }
                        return Self.caseInTopic(topic, excluding: solvedIDs + [excludingID])
                    }
                )
            }
            .onChange(of: playing) { _, now in
                // Back from a case: ask the server again so Done shows up.
                if now == nil { Task { await store.refresh() } }
            }
            .sheet(isPresented: $showingPaywall) { RoundsPaywallView() }
            .alert("Not on this phone yet", isPresented: Binding(
                get: { unavailable != nil }, set: { if !$0 { unavailable = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(unavailable ?? "")
            }
        }
    }

    private var solvedIDs: [UUID] {
        history.filter(\.wasCorrect).map(\.caseID)
    }

    private func open(_ item: FacultyAssignment) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // Specific cases are Pro on both apps (web: /app/play/case and the
        // library; iOS: Browse Cases), so assigned ones follow the same rule.
        guard subscription.isProUser else {
            AnalyticsManager.shared.trackPaywallViewed(source: "assignments")
            showingPaywall = true
            return
        }
        switch item.kind {
        case .case:
            guard let id = item.caseID,
                  let medicalCase = CaseLibrary.getSampleCases().first(where: { $0.id == id }) else {
                unavailable = "This case hasn't reached the app yet. Pull to refresh later, or open it on getrounds.app."
                return
            }
            playing = AssignedPlay(medicalCase: medicalCase, topic: nil)
        case .topic:
            guard let medicalCase = Self.caseInTopic(item.topic, excluding: solvedIDs)
                    ?? Self.caseInTopic(item.topic, excluding: []) else {
                unavailable = "No \(item.topic) cases are on this phone yet."
                return
            }
            playing = AssignedPlay(medicalCase: medicalCase, topic: item.topic)
        }
        AnalyticsManager.shared.track("assignment_opened", properties: ["kind": item.kind.rawValue, "status": item.status.rawValue])
    }

    /// A case the server will count toward a topic assignment. Same match as
    /// `my_faculty_assignments`: the whole category, or the part before the
    /// first "/", compared without case.
    static func caseInTopic(_ topic: String, excluding: [UUID]) -> MedicalCase? {
        let wanted = topic.lowercased()
        return CaseLibrary.getSampleCases()
            .filter { c in
                let cat = c.category.lowercased()
                let head = cat.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? cat
                return (cat == wanted || head == wanted) && !excluding.contains(c.id)
            }
            .randomElement()
    }
}

/// What the game screen is opened with.
struct AssignedPlay: Identifiable, Hashable {
    let medicalCase: MedicalCase
    /// Set for topic assignments, so "next case" stays in the topic.
    let topic: String?
    var id: UUID { medicalCase.id }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.topic == b.topic }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(topic) }
}

// MARK: - Row

struct AssignmentRow: View {
    let item: FacultyAssignment

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: item.kind == .case ? "stethoscope" : "books.vertical.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(item.kind == .case ? "Case" : "Topic") · Due \(StudyProfileStore.shortLabel(item.dueOn))")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            StatusChip(status: item.status)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.kind == .case ? "Plays this case" : "Plays a case in this topic")
    }
}

/// Done / Late / Open, in the web's colours (green, orange, blue).
struct StatusChip: View {
    let status: FacultyAssignment.Status

    private var label: String {
        switch status {
        case .done: return "Done"
        case .late: return "Late"
        case .open: return "Open"
        }
    }

    private var tint: Color {
        switch status {
        case .done: return .green
        case .late: return .orange
        case .open: return .blue
        }
    }

    var body: some View {
        Text(label)
            .font(.system(.caption, design: .rounded).weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}
