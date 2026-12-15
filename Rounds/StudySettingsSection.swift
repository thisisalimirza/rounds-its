//
//  StudySettingsSection.swift
//  Rounds
//
//  Two Settings sections, using the same server columns and RPC as the web's
//  profile and settings pages (see StudyProfileStore):
//    Study:   your exam (Step 1 or Step 2 CK, its date and a goal that fits
//             it), daily goal.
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
    @State private var showingExamPlan = false
    @State private var showingMyExams = false
    @State private var togglePending = false
    @State private var errorMessage: String?

    private var store: StudyProfileStore { StudyProfileStore.shared }

    init(onSignIn: @escaping () -> Void) {
        self.onSignIn = onSignIn
        let start = Calendar.current.startOfDay(for: Date())
        _todayEntries = Query(filter: #Predicate<CaseHistoryEntry> { $0.playedAt >= start })
    }

    var body: some View {
        Section {
            firstRow
            if ExamResultsStore.shared.isAvailable {
                myExamsRow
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
                examPlanRow
            } else {
                signInRow
            }
        }
        .task { await store.refresh() }
        .sheet(isPresented: $showingExamPlan) {
            ExamPlanSheet()
        }
        .alert("Couldn't save that", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-examDatePreview") { showingExamPlan = true }
        }
        #endif
    }

    // MARK: - Rows

    private var examPlanRow: some View {
        Button {
            showingExamPlan = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your exam")
                        .font(.body)
                        .foregroundStyle(Color.primary)
                    Text(examSubtitle)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    if let exam = store.targetExam, let goal = store.currentGoal {
                        Text(StudyProfileStore.goalLabel(goal, exam: exam))
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }
                Spacer()
                Text(store.targetExam == nil && store.examDate == nil ? "Set" : "Change")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
        }
        .accessibilityIdentifier("settings.examPlan")
    }

    /// Real results and practice exams (ExamResults.swift), behind
    /// app_config.enable_exam_results. Carries its own sheet.
    private var myExamsRow: some View {
        Button {
            showingMyExams = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("My exams")
                        .font(.body)
                        .foregroundStyle(Color.primary)
                    Text("Your real results and practice exam scores")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $showingMyExams) {
            MyExamsView()
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-myExamsPreview") { showingMyExams = true }
        }
        #endif
        .accessibilityIdentifier("settings.myExams")
    }

    private var examSubtitle: String {
        let name = store.targetExam?.name
        guard let day = store.examDate else {
            return name.map { "\($0) · no date yet" } ?? "Not set. Adds a countdown and a goal."
        }
        let label = [name, StudyProfileStore.longLabel(day)].compactMap { $0 }.joined(separator: " · ")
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

// MARK: - Exam plan sheet

/// Which exam, when, and a goal that fits it. Step 1 is pass/fail, so its
/// goal is an NBME practice-exam percent correct; Step 2 CK has a score.
struct ExamPlanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var exam: TargetExam = .step1
    @State private var date = Date()
    @State private var hasDate = true
    @State private var epcText = ""
    @State private var scoreText = ""
    @State private var saving = false
    @State private var errorMessage: String?
    @FocusState private var goalFocused: Bool

    private var store: StudyProfileStore { StudyProfileStore.shared }

    private var range: ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: Date())
        let far = Calendar.current.date(byAdding: .year, value: 5, to: today) ?? today
        return today...far
    }

    private var pickedDays: Int? {
        StudyProfileStore.daysUntil(LocalDay.key(date), today: LocalDay.key())
    }

    private var goalText: Binding<String> { exam == .step1 ? $epcText : $scoreText }
    private var typedGoal: Int? { Int(goalText.wrappedValue.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 6) {
                        Text(pickedDays.map { $0 == 0 ? "\(exam.name) day" : "\($0) \($0 == 1 ? "day" : "days") to \(exam.name)" } ?? " ")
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

                    Picker("Exam", selection: $exam) {
                        ForEach(TargetExam.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("examPlan.exam")

                    VStack(spacing: 0) {
                        DatePicker("Exam date", selection: $date, in: range, displayedComponents: .date)
                            .font(.system(.body, design: .rounded))
                            .tint(.purple)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        Divider().padding(.leading, 16)
                        goalRow
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )

                    goalNote

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    GatePrimaryButton(title: "Save", busyTitle: "Saving…",
                                      isBusy: saving, isEnabled: true) {
                        save()
                    }

                    if store.targetExam != nil || store.examDate != nil {
                        Button(role: .destructive) {
                            remove()
                        } label: {
                            Text("Remove my exam")
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        }
                        .disabled(saving)
                    }
                }
                .padding(20)
                .animation(.snappy, value: exam)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Your exam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { goalFocused = false }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear(perform: fillFromStore)
    }

    private var goalRow: some View {
        HStack {
            Text(exam == .step1 ? "Target NBME EPC" : "Target score")
                .font(.system(.body, design: .rounded))
            Spacer()
            TextField(exam == .step1 ? "e.g. 68" : "e.g. 250", text: goalText)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .frame(width: 70)
                .focused($goalFocused)
                .accessibilityIdentifier("examPlan.goal")
            if exam == .step1 {
                Text("%")
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// What the goal means for this exam, and for Step 1, how it compares
    /// with the usual passing mark.
    @ViewBuilder
    private var goalNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            if exam == .step1 {
                Text("Step 1 is pass/fail, so set a goal for your NBME practice exams instead: the percent correct (EPC). On average, about \(TargetExam.step1PassingEPC)% is what it takes to pass.")
                if let goal = typedGoal, TargetExam.step1.goalRange.contains(goal) {
                    Label(goal >= TargetExam.step1PassingEPC ? "At or above the usual passing mark" : "Below the usual passing mark",
                          systemImage: goal >= TargetExam.step1PassingEPC ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(goal >= TargetExam.step1PassingEPC ? .green : .orange)
                        .fontWeight(.semibold)
                }
            } else {
                Text("Step 2 CK is scored. Set the three-digit score you're aiming for, between 1 and 300.")
            }
        }
        .font(.system(.footnote, design: .rounded))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private func fillFromStore() {
        exam = store.targetExam ?? .step1
        if let day = store.examDate, let existing = StudyProfileStore.localDate(day), range.contains(existing) {
            date = existing
        }
        epcText = store.targetEPC.map(String.init) ?? ""
        scoreText = store.targetScore.map(String.init) ?? ""
    }

    private func save() {
        let trimmed = goalText.wrappedValue.trimmingCharacters(in: .whitespaces)
        let goal: Int? = trimmed.isEmpty ? nil : Int(trimmed)
        if !trimmed.isEmpty, goal.map({ exam.goalRange.contains($0) }) != true {
            errorMessage = StudyProfileStore.SaveError.badGoal(exam).errorDescription
            return
        }
        run { try await store.saveExamPlan(exam: exam, date: LocalDay.key(date), goal: goal) }
    }

    private func remove() {
        run { try await store.saveExamPlan(exam: nil, date: nil, goal: nil) }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        goalFocused = false
        saving = true
        errorMessage = nil
        Task {
            do {
                try await action()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't save that. Try again."
            }
            saving = false
        }
    }
}
