//
//  StudySettingsSection.swift
//  Rounds
//
//  Two Settings sections, using the same server columns and RPC as the web's
//  profile and settings pages (see StudyProfileStore):
//    Study:   exam date (with its countdown), target score, daily goal.
//    Sharing: count me in my school's class report, show me in community
//             activity, include my play in research.
//

import SwiftUI
import SwiftData
import UIKit

struct StudySettingsSection: View {
    /// Opens the account screen, for players who haven't saved progress to an account yet.
    let onSignIn: () -> Void

    @Query private var todayEntries: [CaseHistoryEntry]
    @State private var showingExamDate = false
    @State private var togglePending = false
    @State private var errorMessage: String?
    @State private var editingScore = false
    @State private var scoreText = ""

    private var store: StudyProfileStore { StudyProfileStore.shared }

    init(onSignIn: @escaping () -> Void) {
        self.onSignIn = onSignIn
        let start = Calendar.current.startOfDay(for: Date())
        _todayEntries = Query(filter: #Predicate<CaseHistoryEntry> { $0.playedAt >= start })
    }

    var body: some View {
        Section {
            firstRow
            if store.canEdit {
                targetScoreRow
            }
            dailyGoalRow
        } header: {
            Label("Study", systemImage: "graduationcap.fill")
        } footer: {
            if store.canEdit {
                Text("Synced with getrounds.app.")
            }
        }

        if store.canEdit {
            Section {
                cohortRow
                activityRow
                if store.researchToggleEnabled, store.researchOptOut != nil {
                    researchRow
                }
            } header: {
                Label("Sharing", systemImage: "person.2.fill")
            } footer: {
                Text("Your school sees combined totals; turning off the class report leaves your cases out of them. Community activity can show your leaderboard name when you solve the daily case, set a Rapid Fire best or hit a streak milestone. Your own cases, history and assignments stay as they are.")
            }
        }
    }

    /// Carries the section's sheet, alert and refresh. They sit on one row on
    /// purpose: modifiers on a List `Section` are copied onto every row, which
    /// would stack three sheets on one flag and dismiss Settings itself.
    private var firstRow: some View {
        Group {
            if store.canEdit {
                examDateRow
            } else {
                signInRow
            }
        }
        .task { await store.refresh() }
        .sheet(isPresented: $showingExamDate) {
            ExamDateSheet()
        }
        .alert("Couldn't save that", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-examDatePreview") { showingExamDate = true }
        }
        #endif
    }

    // MARK: - Rows

    private var examDateRow: some View {
        Button {
            showingExamDate = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Exam date")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(examSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(store.examDate == nil ? "Set" : "Change")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
        }
        .accessibilityIdentifier("settings.examDate")
    }

    private var examSubtitle: String {
        guard let day = store.examDate else { return "Not set. Adds a countdown to your streak card." }
        let label = StudyProfileStore.longLabel(day)
        switch store.daysUntilExam {
        case .some(0): return "\(label) · Today. You've got this."
        case .some(let n): return "\(label) · \(n) \(n == 1 ? "day" : "days") to go"
        case .none: return "\(label) · Passed"
        }
    }

    private var signInRow: some View {
        Button(action: onSignIn) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Exam date & class report")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text("Save your progress to an account to set these.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// Read-only, like the web: the goal is a fixed 3 cases a day.
    private var dailyGoalRow: some View {
        let done = min(store.todayCount(local: todayEntries.count), StudyProfileStore.dailyGoal)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Daily goal")
                    .font(.body)
                Text("\(StudyProfileStore.dailyGoal) cases a day, shown on your streak card")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                GoalRing(done: done)
                Text("\(done)/\(StudyProfileStore.dailyGoal)")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var targetScoreRow: some View {
        Button {
            scoreText = store.targetScore.map(String.init) ?? ""
            editingScore = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Target score")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(store.targetScore.map { "Aiming for \($0)" } ?? "Not set")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(store.targetScore == nil ? "Set" : "Change")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
        }
        .accessibilityIdentifier("settings.targetScore")
        .alert("Target score", isPresented: $editingScore) {
            TextField("e.g. 250", text: $scoreText)
                .keyboardType(.numberPad)
            Button("Save") { saveScore(scoreText) }
            if store.targetScore != nil {
                Button("Remove", role: .destructive) { saveScore("") }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Between 1 and 300.")
        }
    }

    private func saveScore(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let score: Int? = trimmed.isEmpty ? nil : Int(trimmed)
        if !trimmed.isEmpty && score == nil {
            errorMessage = StudyProfileStore.SaveError.badScore.errorDescription
            return
        }
        Task {
            do { try await store.saveTargetScore(score) }
            catch { errorMessage = (error as? LocalizedError)?.errorDescription ?? "Check your connection and try again." }
        }
    }

    private var activityRow: some View {
        Toggle(isOn: Binding(
            get: { store.showInActivity },
            set: { on in write { try await store.setShowInActivity(on) } }
        )) {
            Text("Show me in community activity")
                .font(.body)
        }
        .tint(.blue)
        .disabled(togglePending || !store.profileLoaded)
        .accessibilityIdentifier("settings.showInActivity")
    }

    private var researchRow: some View {
        Toggle(isOn: Binding(
            get: { store.researchOptOut == false },
            set: { include in write { try await store.setResearchOptOut(!include) } }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Include my play in de-identified research")
                    .font(.body)
                Text("No name, email, school or dates attached.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .tint(.blue)
        .disabled(togglePending || !store.profileLoaded)
        .accessibilityIdentifier("settings.research")
    }

    private func write(_ action: @escaping () async throws -> Void) {
        togglePending = true
        Task {
            do { try await action() }
            catch { errorMessage = (error as? LocalizedError)?.errorDescription ?? "Check your connection and try again." }
            togglePending = false
        }
    }

    private var cohortRow: some View {
        Toggle(isOn: Binding(
            get: { store.countedInClass },
            set: { setCounted($0) }
        )) {
            Text("Count me in my school's class report")
                .font(.body)
        }
        .tint(.blue)
        .disabled(togglePending || !store.profileLoaded)
        .accessibilityIdentifier("settings.cohortReporting")
    }

    private func setCounted(_ on: Bool) {
        togglePending = true
        Task {
            do {
                try await store.setCountedInClass(on)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Check your connection and try again."
            }
            togglePending = false
        }
    }
}

// MARK: - Exam date sheet

struct ExamDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()
    @State private var saving = false
    @State private var errorMessage: String?

    private var store: StudyProfileStore { StudyProfileStore.shared }

    private var range: ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: Date())
        let far = Calendar.current.date(byAdding: .year, value: 5, to: today) ?? today
        return today...far
    }

    private var pickedDays: Int? {
        StudyProfileStore.daysUntil(LocalDay.key(date), today: LocalDay.key())
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 6) {
                        Text(pickedDays.map { $0 == 0 ? "Exam day" : "\($0) \($0 == 1 ? "day" : "days") to go" } ?? " ")
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(.snappy, value: pickedDays)
                        Text("Shown on your streak card and on getrounds.app.")
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 4)

                    DatePicker("Exam date", selection: $date, in: range, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .tint(.purple)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    GatePrimaryButton(title: "Save exam date", busyTitle: "Saving…",
                                      isBusy: saving, isEnabled: true) {
                        save(LocalDay.key(date))
                    }

                    if store.examDate != nil {
                        Button(role: .destructive) {
                            save(nil)
                        } label: {
                            Text("Remove exam date")
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        }
                        .disabled(saving)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Exam date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            if let day = store.examDate, let existing = StudyProfileStore.localDate(day), range.contains(existing) {
                date = existing
            }
        }
    }

    private func save(_ day: String?) {
        saving = true
        errorMessage = nil
        Task {
            do {
                try await store.saveExamDate(day)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't save that. Try again."
            }
            saving = false
        }
    }
}
