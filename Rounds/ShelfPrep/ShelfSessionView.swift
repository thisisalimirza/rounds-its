//
//  ShelfSessionView.swift
//  Rounds
//
//  One block, item by item: the web's ShelfSession
//  (rounds-web app/app/shelf-prep/[blockId]/ShelfSession.tsx), shared by
//  Shelf Prep and Step 1 Prep. Same rules:
//    - Tutor: pick, Submit, see the key and every explanation. Timed: picks
//      save as you go, answers appear only when the block ends; the clock
//      counts down 90 s per item and ends the block at zero.
//    - Mark, strike out, notes, lab values and a calculator.
//    - Moving between items saves the time spent and your place, so Suspend
//      (or closing on the web) resumes on either app.
//    - Review (a finished block) is read-only and shows "% chose this".
//

import SwiftUI
import UIKit
import Observation
import Supabase

@Observable
@MainActor
final class ShelfSessionModel {
    let blockID: String
    let label: String
    let mode: String
    let review: Bool
    let timeLimit: Int
    let stats: [String: ShelfChoiceStat]
    var questions: [ShelfQuestion]
    var answers: [String: ShelfAnswer]
    var idx: Int
    var elapsed: Int
    var busy = false
    var saveFailed = false
    private var itemStart = Date()
    private let backend: ShelfBackend

    init(load: ShelfLoad, startIndex: Int?, backend: ShelfBackend) {
        let b = load.block!
        self.backend = backend
        blockID = b.id
        label = ShelfCatalog.blockLabel(exam: b.exam ?? "shelf", clerkship: b.clerkship,
                                        discipline: b.scope?.discipline ?? "", system: b.scope?.system ?? "")
        mode = b.mode
        review = b.status == "completed"
        timeLimit = b.time_limit_sec
        stats = load.stats ?? [:]
        let qs = load.questions ?? []
        questions = qs
        answers = Dictionary((load.answers ?? []).map { ($0.question_id, $0) }, uniquingKeysWith: { a, _ in a })
        let qCount = max(1, qs.count)
        idx = max(0, min(qCount - 1, startIndex ?? b.current_index))
        elapsed = b.elapsed_sec
    }

    var isTutor: Bool { mode == "tutor" }
    var question: ShelfQuestion? { questions.indices.contains(idx) ? questions[idx] : nil }

    var answer: ShelfAnswer {
        let q = question
        return answers[q?.id ?? ""] ?? ShelfAnswer(question_id: q?.id ?? "", position: idx, selected: nil, is_correct: nil,
                                                    marked: false, struck: [], note: "", time_sec: 0)
    }

    var revealed: Bool { question?.correct != nil }
    var locked: Bool { review || (isTutor && revealed) }
    var remaining: Int { timeLimit - elapsed }
    var answeredCount: Int { answers.values.filter { $0.selected != nil }.count }
    var isLast: Bool { idx == questions.count - 1 }

    var proceedTitle: String {
        if isTutor && !review && !revealed { return "Submit" }
        if isLast { return review ? "Back to results" : "End Block" }
        return "Next Item"
    }

    var proceedEnabled: Bool { !(isTutor && !review && !revealed && answer.selected == nil) }

    func pct(_ label: String) -> Int {
        guard let q = question, let s = stats[q.id], s.total > 0 else { return 0 }
        return ShelfRules.pct(s.byChoice[label] ?? 0, s.total)
    }

    private func patch(_ id: String, _ change: (inout ShelfAnswer) -> Void) {
        var a = answers[id] ?? ShelfAnswer(question_id: id, position: idx, selected: nil, is_correct: nil, marked: false, struck: [], note: "", time_sec: 0)
        change(&a)
        answers[id] = a
    }

    private func flushTime() -> Int {
        let spent = Int(Date().timeIntervalSince(itemStart).rounded())
        itemStart = Date()
        return spent
    }

    nonisolated struct Extra {
        var selected: String?? = nil
        var marked: Bool? = nil
        var struck: [String]? = nil
        var note: String? = nil
    }

    /// saveItem: the time spent on this item, any change, and the place in the block.
    @discardableResult
    func persist(_ extra: Extra = Extra(), submit: Bool = false, nextIndex: Int? = nil) async -> Bool {
        guard !review, let q = question else { return false }
        let spent = flushTime()
        let cur = answers[q.id]
        let timeSec = (cur?.time_sec ?? 0) + spent
        patch(q.id) { $0.time_sec = timeSec }
        var item: [String: AnyJSON] = ["question_id": .string(q.id), "time_sec": .integer(timeSec)]
        if let sel = extra.selected { item["selected"] = sel.map { AnyJSON.string($0) } ?? .null }
        if let m = extra.marked { item["marked"] = .bool(m) }
        if let s = extra.struck { item["struck"] = .array(s.map { AnyJSON.string($0) }) }
        if let n = extra.note { item["note"] = .string(n) }
        do {
            let res = try await backend.save(blockID: blockID, item: item, index: nextIndex ?? idx, elapsed: elapsed, submit: submit)
            saveFailed = !res.ok
            if res.ok, let r = res.reveal {
                if let i = questions.firstIndex(where: { $0.id == q.id }) {
                    questions[i].correct = r.correct
                    questions[i].objective = r.objective
                    questions[i].choices = r.choices
                }
                let picked = (extra.selected ?? nil) ?? cur?.selected
                patch(q.id) { $0.is_correct = picked == r.correct }
            }
            return res.ok
        } catch {
            saveFailed = true
            return false
        }
    }

    func go(_ n: Int) {
        guard n >= 0, n < questions.count else { return }
        if !review { Task { await persist(nextIndex: n) } } else { _ = flushTime() }
        idx = n
    }

    func choose(_ label: String) {
        guard !locked, let q = question else { return }
        patch(q.id) { $0.selected = label }
        if !isTutor { Task { await persist(Extra(selected: .some(label))) } }
    }

    func toggleStrike(_ label: String) {
        guard !review, let q = question else { return }
        let a = answer
        let struck = a.struck.contains(label) ? a.struck.filter { $0 != label } : a.struck + [label]
        patch(q.id) { $0.struck = struck }
        Task { await persist(Extra(struck: struck)) }
    }

    func toggleMark() {
        guard !review, let q = question else { return }
        let on = !answer.marked
        patch(q.id) { $0.marked = on }
        Task { await persist(Extra(marked: on)) }
    }

    func setNote(_ text: String) {
        guard !review, let q = question else { return }
        patch(q.id) { $0.note = text }
    }

    func saveNote() {
        guard !review else { return }
        let text = answer.note
        Task { await persist(Extra(note: text)) }
    }

    /// Submit in tutor mode; otherwise "next" (the last item asks to end).
    /// Returns true when the end-of-block question should be shown.
    func proceed() async -> ProceedResult {
        if isTutor && !review && !revealed, let sel = answer.selected {
            busy = true
            await persist(Extra(selected: .some(sel)), submit: true)
            busy = false
            return .stay
        }
        if idx < questions.count - 1 { go(idx + 1); return .stay }
        return review ? .exitReview : .askEnd
    }

    enum ProceedResult { case stay, askEnd, exitReview }

    func end() async -> Bool {
        busy = true
        if !review { await persist() }
        let res = try? await backend.finish(blockID: blockID, action: "end", index: idx, elapsed: elapsed)
        busy = false
        return res?.ok ?? false
    }

    func suspend() async -> Bool {
        busy = true
        await persist()
        let res = try? await backend.finish(blockID: blockID, action: "suspend", index: idx, elapsed: elapsed)
        busy = false
        return res?.ok ?? false
    }

    func tick() { if !review { elapsed += 1 } }
}

// MARK: - View

struct ShelfSessionView: View {
    @State var model: ShelfSessionModel
    /// Called once the block is scored (reload into results).
    let onEnded: () -> Void
    /// Called after Suspend, or leaving review.
    let onClose: () -> Void

    enum Panel: String, Identifiable { case list, labs, notes, calc, settings, tutorial; var id: String { rawValue } }
    @State private var panel: Panel?
    @State private var askEnd = false
    @State private var endFailed = false
    @AppStorage("shelf.fontScale") private var fontScale: Double = 1
    @AppStorage("shelf.hideTimer") private var hideTimer = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if let q = model.question {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            Color.clear.frame(height: 0).id("top")
                            itemMeta(q)
                            Text(q.stem)
                                .font(.system(size: 17 * fontScale))
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            choices(q)
                            if model.revealed { explanation(q) }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                    }
                    .onChange(of: model.idx) { _, _ in proxy.scrollTo("top", anchor: .top) }
                }
            } else {
                ContentUnavailableView("This block has no items", systemImage: "tray")
            }
        }
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .bottom) { bottomBar }
        .task(id: model.review) {
            guard !model.review else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { break }
                model.tick()
                if model.mode == "timed", model.timeLimit > 0, model.remaining <= 0, !model.busy {
                    if await model.end() { onEnded() }
                    break
                }
            }
        }
        .sheet(item: $panel) { p in
            NavigationStack { panelContent(p) }
                .presentationDetents(p == .list || p == .calc ? [.medium, .large] : [.large])
                .presentationDragIndicator(.visible)
        }
        .alert("End block?", isPresented: $askEnd) {
            Button("Cancel", role: .cancel) {}
            Button("End Block") { Task { if await model.end() { onEnded() } else { endFailed = true } } }
        } message: {
            let left = model.questions.count - model.answeredCount
            Text("You have answered \(model.answeredCount) of \(model.questions.count) items\(left > 0 ? "; \(left) will be scored as omitted" : ""). End the block and see your results?")
        }
        .alert("Couldn't end the block", isPresented: $endFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again. Your answers are saved.")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if model.review {
                    Button { onClose() } label: {
                        Label("Results", systemImage: "chevron.left").font(.system(.subheadline, design: .rounded).weight(.semibold))
                    }
                } else {
                    Button {
                        Task { if await model.suspend() { onClose() } else { model.saveFailed = true } }
                    } label: {
                        Label("Suspend", systemImage: "pause.fill").font(.system(.subheadline, design: .rounded).weight(.semibold))
                    }
                    .disabled(model.busy)
                    .accessibilityHint("Saves your place so you can resume later, here or on the web")
                }
                Spacer()
                VStack(spacing: 1) {
                    Text("Item \(model.idx + 1) of \(model.questions.count)")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                    if let q = model.question {
                        Text("ID \(ShelfCatalog.displayQid(q.qid))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                toolsMenu
            }
            HStack(spacing: 8) {
                clockPill
                Spacer()
                Button { panel = .list } label: {
                    Label("Items", systemImage: "square.grid.3x3.fill")
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Capsule().fill(Color(.secondarySystemGroupedBackground)))
                }
                Button { model.toggleMark() } label: {
                    Label(model.answer.marked ? "Marked" : "Mark", systemImage: model.answer.marked ? "flag.fill" : "flag")
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                        .foregroundStyle(model.answer.marked ? .white : .primary)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Capsule().fill(model.answer.marked ? AnyShapeStyle(Color.red.gradient) : AnyShapeStyle(Color(.secondarySystemGroupedBackground))))
                }
                .disabled(model.review)
                .accessibilityLabel(model.answer.marked ? "Unmark question" : "Mark question")
            }
            .buttonStyle(.plain)
            if model.saveFailed {
                Label("Couldn't save. Check your connection; your next change will try again.", systemImage: "wifi.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var clockPill: some View {
        let text: String
        var urgent = false
        if model.review {
            text = "Review · \(model.answeredCount)/\(model.questions.count) answered"
        } else if hideTimer {
            text = "Timer hidden"
        } else if model.mode == "timed" {
            text = "Time left " + Self.clock(model.remaining)
            urgent = model.remaining <= 60
        } else {
            text = "Tutor · " + Self.clock(model.elapsed)
        }
        return HStack(spacing: 5) {
            Image(systemName: model.mode == "timed" && !model.review ? "timer" : "clock")
            Text(text).monospacedDigit()
        }
        .font(.system(.footnote, design: .rounded).weight(.semibold))
        .foregroundStyle(urgent ? .white : .primary)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Capsule().fill(urgent ? AnyShapeStyle(Color.red) : AnyShapeStyle(Color(.secondarySystemGroupedBackground))))
        .accessibilityElement(children: .combine)
    }

    private var toolsMenu: some View {
        Menu {
            Button { panel = .labs } label: { Label("Lab Values", systemImage: "flask") }
            Button { panel = .notes } label: { Label("Notes", systemImage: "note.text") }
            Button { panel = .calc } label: { Label("Calculator", systemImage: "plus.forwardslash.minus") }
            Button { panel = .settings } label: { Label("Settings", systemImage: "textformat.size") }
            Button { panel = .tutorial } label: { Label("How it works", systemImage: "questionmark.circle") }
            if !model.review {
                Divider()
                Button(role: .destructive) { askEnd = true } label: { Label("End Block", systemImage: "xmark.circle") }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.blue)
        }
        .accessibilityLabel("Tools")
    }

    static func clock(_ s: Int) -> String {
        let t = max(0, s)
        return String(format: "%02d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
    }

    // MARK: Item

    private func itemMeta(_ q: ShelfQuestion) -> some View {
        HStack(spacing: 6) {
            Text(model.label)
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)))
            if !q.topic.isEmpty {
                Text(q.topic).font(.system(.caption, design: .rounded)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(model.isTutor ? "Tutor" : "Timed")
                .font(.system(.caption2, design: .rounded).weight(.bold))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }

    private func choices(_ q: ShelfQuestion) -> some View {
        VStack(spacing: 10) {
            ForEach(q.choices, id: \.label) { c in
                ShelfChoiceRow(
                    choice: c,
                    selected: model.answer.selected == c.label,
                    struck: model.answer.struck.contains(c.label),
                    isKey: model.revealed && c.label == q.correct,
                    isWrong: model.revealed && model.answer.selected == c.label && c.label != q.correct,
                    percent: model.revealed && model.review ? model.pct(c.label) : nil,
                    locked: model.locked,
                    canStrike: !model.review,
                    fontScale: fontScale,
                    onSelect: { model.choose(c.label) },
                    onStrike: { model.toggleStrike(c.label) }
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answer choices")
    }

    private func explanation(_ q: ShelfQuestion) -> some View {
        let a = model.answer
        let verdict = a.selected == nil ? "Omitted" : a.selected == q.correct ? "Correct" : "Incorrect"
        let color: Color = a.selected == nil ? .secondary : a.selected == q.correct ? .green : .red
        let ordered = q.choices.filter { $0.label == q.correct } + q.choices.filter { $0.label != q.correct }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: a.selected == q.correct ? "checkmark.circle.fill" : a.selected == nil ? "minus.circle.fill" : "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verdict).font(.system(.title3, design: .rounded).weight(.bold)).foregroundStyle(color)
                    Text("Correct answer \(q.correct ?? "")")
                        .font(.system(.subheadline, design: .rounded)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack(spacing: 10) {
                if let s = model.stats[q.id], s.total > 0, let key = q.correct {
                    statChip("\(model.pct(key))%", "answered correctly")
                }
                statChip(Self.clock(a.time_sec), "time spent")
            }
            Text("Explanation")
                .font(.system(.headline, design: .rounded))
                .padding(.top, 4)
            ForEach(ordered, id: \.label) { c in
                let key = c.label == q.correct
                VStack(alignment: .leading, spacing: 4) {
                    Text("(\(c.label)) \(c.text)\(key ? " — correct" : "")")
                        .font(.system(size: 15 * fontScale, weight: .semibold))
                    if let e = c.explanation, !e.isEmpty {
                        Text(e).font(.system(size: 15 * fontScale)).foregroundStyle(.primary.opacity(0.85))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(key ? Color.green.opacity(0.10) : Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(key ? Color.green.opacity(0.35) : .clear, lineWidth: 1)
                )
            }
            if let obj = q.objective, !obj.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Educational objective", systemImage: "graduationcap.fill")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(.purple)
                    Text(obj).font(.system(size: 15 * fontScale))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.purple.opacity(0.08)))
            }
            Text("Topic: \(q.topic) · \(model.label)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 6)
    }

    private func statChip(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(.subheadline, design: .rounded).weight(.bold)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 10) {
            arrow("chevron.left", enabled: model.idx > 0) { model.go(model.idx - 1) }
                .accessibilityLabel("Previous item")
            GatePrimaryButton(title: model.proceedTitle, busyTitle: model.isTutor && !model.revealed ? "Checking…" : "Saving…",
                              isBusy: model.busy, isEnabled: model.proceedEnabled) {
                Task {
                    switch await model.proceed() {
                    case .stay: break
                    case .askEnd: askEnd = true
                    case .exitReview: onClose()
                    }
                }
            }
            arrow("chevron.right", enabled: !model.isLast) { model.go(model.idx + 1) }
                .accessibilityLabel("Next item")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.08), radius: 8, y: -2)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func arrow(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .frame(width: 52, height: 56)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    // MARK: Panels

    @ViewBuilder
    private func panelContent(_ p: Panel) -> some View {
        Group {
            switch p {
            case .list:
                ShelfItemGrid(model: model) { i in model.go(i); panel = nil }
                    .navigationTitle("Items")
            case .labs:
                ShelfLabValuesView().navigationTitle("Lab Values")
            case .notes:
                ShelfNotesView(model: model).navigationTitle("Notes · Item \(model.idx + 1)")
            case .calc:
                ShelfCalculatorView().navigationTitle("Calculator")
            case .settings:
                Form {
                    Section("Text size") {
                        Picker("Text size", selection: $fontScale) {
                            ForEach([0.9, 1, 1.15, 1.3], id: \.self) { Text("\(Int(($0 * 100).rounded()))%").tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    Section { Toggle("Hide block timer", isOn: $hideTimer) }
                }
                .navigationTitle("Settings")
            case .tutorial:
                ShelfTutorialView(isTutor: model.isTutor).navigationTitle("How it works")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { panel = nil } }
        }
    }
}

// MARK: - Choice row

struct ShelfChoiceRow: View {
    let choice: ShelfChoice
    let selected: Bool
    let struck: Bool
    let isKey: Bool
    let isWrong: Bool
    let percent: Int?
    let locked: Bool
    let canStrike: Bool
    let fontScale: Double
    let onSelect: () -> Void
    let onStrike: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: { UISelectionFeedbackGenerator().selectionChanged(); onSelect() }) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(badgeFill)
                            .frame(width: 30, height: 30)
                        if isKey {
                            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        } else if isWrong {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        } else {
                            Text(choice.label)
                                .font(.system(.subheadline, design: .rounded).weight(.bold))
                                .foregroundStyle(selected ? .white : .secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.text)
                            .font(.system(size: 16 * fontScale))
                            .strikethrough(struck)
                            .foregroundStyle(struck ? .secondary : .primary)
                            .multilineTextAlignment(.leading)
                        if let percent {
                            Text("\(percent)% chose this").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locked)

            if canStrike {
                Button(action: onStrike) {
                    Text("ab")
                        .font(.system(.footnote, design: .rounded).weight(struck ? .bold : .regular))
                        .strikethrough()
                        .foregroundStyle(struck ? Color.blue : Color.secondary)
                        .frame(width: 32, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(struck ? "Restore choice \(choice.label)" : "Strike out choice \(choice.label)")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(rowFill))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(borderColor, lineWidth: selected || isKey || isWrong ? 2 : 1)
        )
        .contextMenu {
            if canStrike {
                Button(action: onStrike) { Label(struck ? "Restore" : "Strike out", systemImage: "strikethrough") }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityLabel("\(choice.label). \(choice.text)\(struck ? ", struck out" : "")\(isKey ? ", correct answer" : "")\(isWrong ? ", your answer" : "")")
        .accessibilityAction(named: struck ? "Restore" : "Strike out") { if canStrike { onStrike() } }
    }

    private var badgeFill: AnyShapeStyle {
        if isKey { return AnyShapeStyle(Color.green) }
        if isWrong { return AnyShapeStyle(Color.red) }
        if selected { return AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)) }
        return AnyShapeStyle(Color(.tertiarySystemFill))
    }

    private var rowFill: Color {
        if isKey { return Color.green.opacity(0.10) }
        if isWrong { return Color.red.opacity(0.08) }
        return Color(.secondarySystemGroupedBackground)
    }

    private var borderColor: Color {
        if isKey { return .green.opacity(0.6) }
        if isWrong { return .red.opacity(0.5) }
        if selected { return .purple.opacity(0.7) }
        return Color(.separator).opacity(0.5)
    }
}

// MARK: - Item grid (question status)

struct ShelfItemGrid: View {
    let model: ShelfSessionModel
    let onPick: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 14) {
                ForEach(Array(model.questions.enumerated()), id: \.element.id) { i, q in
                    let a = model.answers[q.id]
                    let showKey = model.review || (model.isTutor && q.correct != nil)
                    Button { onPick(i) } label: {
                        ZStack(alignment: .topTrailing) {
                            Text("\(i + 1)")
                                .font(.system(.headline, design: .rounded))
                                .monospacedDigit()
                                .frame(width: 52, height: 52)
                                .foregroundStyle(i == model.idx ? .white : .primary)
                                .background(Circle().fill(fill(i: i, q: q, a: a, showKey: showKey)))
                                .overlay(Circle().stroke(stroke(q: q, a: a, showKey: showKey), lineWidth: 2))
                            if a?.marked == true {
                                Image(systemName: "flag.fill").font(.caption2).foregroundStyle(.red)
                                    .padding(3).background(Circle().fill(Color(.systemBackground)))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(i: i, q: q, a: a, showKey: showKey))
                }
            }
            .padding(20)
            HStack(spacing: 16) {
                legend(Color.purple.opacity(0.18), "Answered")
                legend(Color(.tertiarySystemFill), "Unanswered")
                if model.review || model.isTutor {
                    legend(Color.green.opacity(0.25), "Correct")
                    legend(Color.red.opacity(0.2), "Incorrect")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom, 20)
        }
    }

    private func fill(i: Int, q: ShelfQuestion, a: ShelfAnswer?, showKey: Bool) -> AnyShapeStyle {
        if i == model.idx { return AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)) }
        if showKey, let sel = a?.selected { return AnyShapeStyle(sel == q.correct ? Color.green.opacity(0.25) : Color.red.opacity(0.2)) }
        if a?.selected != nil { return AnyShapeStyle(Color.purple.opacity(0.18)) }
        return AnyShapeStyle(Color(.tertiarySystemFill))
    }

    private func stroke(q: ShelfQuestion, a: ShelfAnswer?, showKey: Bool) -> Color {
        guard showKey, let sel = a?.selected else { return .clear }
        return sel == q.correct ? .green : .red
    }

    private func label(i: Int, q: ShelfQuestion, a: ShelfAnswer?, showKey: Bool) -> String {
        var s = "Item \(i + 1)"
        if let sel = a?.selected {
            s += showKey ? (sel == q.correct ? ", correct" : ", incorrect") : ", answered"
        } else { s += ", unanswered" }
        if a?.marked == true { s += ", marked" }
        return s
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 10, height: 10); Text(t) }
    }
}

// MARK: - Notes

struct ShelfNotesView: View {
    let model: ShelfSessionModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.review ? "Notes saved with this block." : "Saved with this block, on this item.")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: Binding(get: { model.answer.note }, set: { model.setNote(String($0.prefix(4000))) }))
                .focused($focused)
                .disabled(model.review)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
        .padding(16)
        .onAppear { if !model.review { focused = true } }
        .onDisappear { model.saveNote() }
    }
}

// MARK: - Tutorial

struct ShelfTutorialView: View {
    let isTutor: Bool
    var body: some View {
        List {
            row("hand.tap", "Answer", "Tap a choice.")
            row("strikethrough", "Strike out", "Tap ab next to a choice, or touch and hold it.")
            row("flag", "Mark", "Flag an item to come back to it. Marked items show a flag in the item list.")
            row("square.grid.3x3", "Move", "Use the arrows, or jump from the item list.")
            row(isTutor ? "book" : "timer", isTutor ? "Tutor mode" : "Timed mode",
                isTutor ? "Submit each answer to see the explanation." : "About 90 seconds per item; answers and explanations appear when you end the block.")
            row("pause", "Suspend", "Saves your place. Resume here or on getrounds.app. End Block scores it and opens review.")
        }
    }
    private func row(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(.purple).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.subheadline, design: .rounded).weight(.bold))
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Lab values

struct ShelfLabValuesView: View {
    @State private var tab = 0
    @State private var query = ""

    var body: some View {
        List {
            Section {
                Picker("Table", selection: $tab) {
                    ForEach(ShelfCatalog.labValues.indices, id: \.self) { Text(ShelfCatalog.labValues[$0].tab).tag($0) }
                }
                .pickerStyle(.menu)
            }
            ForEach(groups, id: \.title) { g in
                Section(g.title) {
                    ForEach(g.rows, id: \.name) { r in
                        HStack(alignment: .firstTextBaseline) {
                            Text(r.name).font(.subheadline)
                            Spacer(minLength: 12)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(r.range).font(.subheadline.weight(.semibold)).multilineTextAlignment(.trailing)
                                if let si = r.si { Text(si).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
    }

    private var groups: [ShelfCatalog.LabGroup] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return ShelfCatalog.labValues[tab].groups.compactMap { g in
            let rows = q.isEmpty ? g.rows : g.rows.filter { $0.name.lowercased().contains(q) }
            return rows.isEmpty ? nil : ShelfCatalog.LabGroup(title: g.title, rows: rows)
        }
    }
}

// MARK: - Calculator

struct ShelfCalculatorView: View {
    @State private var expr = ""
    @State private var out = "0"
    private let keys = ["7", "8", "9", "/", "4", "5", "6", "*", "1", "2", "3", "-", "0", ".", "(", "+", ")", "⌫", "C", "="]

    var body: some View {
        VStack(spacing: 12) {
            VStack(alignment: .trailing, spacing: 4) {
                Text(expr.isEmpty ? " " : expr).font(.system(.subheadline, design: .monospaced)).foregroundStyle(.secondary)
                Text(out).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(keys, id: \.self) { k in
                    Button { press(k) } label: {
                        Text(k == "*" ? "×" : k == "/" ? "÷" : k)
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundStyle(k == "=" ? .white : .primary)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(k == "=" ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground))))
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            Spacer()
        }
        .padding(16)
    }

    private func press(_ k: String) {
        switch k {
        case "C": expr = ""; out = "0"
        case "⌫": if !expr.isEmpty { expr.removeLast() }
        case "=":
            var parser = ArithmeticParser(expr)
            if let v = parser.parse(), v.isFinite {
                out = String(format: "%g", (v * 1e8).rounded() / 1e8)
            } else { out = "Error" }
        default: if expr.count < 40 { expr += k }
        }
    }
}

/// + − × ÷ and parentheses over decimals. Nothing else is evaluated.
struct ArithmeticParser {
    private let chars: [Character]
    private var i = 0
    init(_ s: String) { chars = Array(s.filter { !$0.isWhitespace }) }

    mutating func parse() -> Double? {
        guard !chars.isEmpty, let v = expression(), i == chars.count else { return nil }
        return v
    }
    private mutating func expression() -> Double? {
        guard var v = term() else { return nil }
        while i < chars.count, chars[i] == "+" || chars[i] == "-" {
            let op = chars[i]; i += 1
            guard let r = term() else { return nil }
            v = op == "+" ? v + r : v - r
        }
        return v
    }
    private mutating func term() -> Double? {
        guard var v = factor() else { return nil }
        while i < chars.count, chars[i] == "*" || chars[i] == "/" {
            let op = chars[i]; i += 1
            guard let r = factor() else { return nil }
            v = op == "*" ? v * r : v / r
        }
        return v
    }
    private mutating func factor() -> Double? {
        guard i < chars.count else { return nil }
        if chars[i] == "-" { i += 1; return factor().map { -$0 } }
        if chars[i] == "+" { i += 1; return factor() }
        if chars[i] == "(" {
            i += 1
            guard let v = expression(), i < chars.count, chars[i] == ")" else { return nil }
            i += 1
            return v
        }
        var s = ""
        while i < chars.count, chars[i].isNumber || chars[i] == "." { s.append(chars[i]); i += 1 }
        return Double(s)
    }
}
