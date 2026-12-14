//
//  ShelfPrepHomeView.swift
//  Rounds
//
//  "Question Banks", opened from one card on the Practice tab: Shelf Prep and
//  Step 1 Prep behind a switch, as the web has /app/shelf-prep and /app/step1
//  (ShelfLanding.tsx, Step1Landing.tsx). Free accounts get one sample block
//  (up to 10 items) per clerkship or Step 1 discipline; Rounds Pro is
//  unlimited. The server decides who is free, as on the web.
//
//  Layout rule: a short summary first, details one tap deeper. The landing
//  shows what to practice next; stats, drills and past blocks live on the
//  progress screen.
//

import SwiftUI
import UIKit
import Observation

enum ShelfStartOutcome {
    case started(String)
    case failed(String, upgrade: Bool)
}

enum QuestionBankPage: Hashable { case shelfProgress, step1Progress }

// MARK: - Hub

struct ShelfPrepHomeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var exam: ShelfExam
    @State private var route: ShelfBlockRoute?
    @State private var showPaywall = false
    @State private var shelf = ShelfLandingModel()
    @State private var step1 = Step1LandingModel()

    init(exam: ShelfExam = .shelf) { _exam = State(initialValue: exam) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Picker("Exam", selection: $exam) {
                        Text("Shelf").tag(ShelfExam.shelf)
                        Text("Step 1").tag(ShelfExam.step1)
                    }
                    .pickerStyle(.segmented)
                    #if DEBUG
                    if Shelf.usesSampleData {
                        Label("Sample questions. Nothing is saved.", systemImage: "testtube.2")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    #endif
                    switch exam {
                    case .shelf: ShelfLandingView(model: shelf, open: openBlock, upgrade: { showPaywall = true })
                    case .step1: Step1LandingView(model: step1, open: openBlock, upgrade: { showPaywall = true })
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Question Banks")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical) }
                        .accessibilityLabel("Close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                switch exam {
                case .shelf: ShelfStartBar(model: shelf, open: openBlock, upgrade: { showPaywall = true })
                case .step1: Step1StartBar(model: step1, open: openBlock, upgrade: { showPaywall = true })
                }
            }
            .refreshable { await refresh() }
            .navigationDestination(for: QuestionBankPage.self) { page in
                switch page {
                case .shelfProgress: ShelfProgressScreen(model: shelf, open: openBlock, upgrade: { showPaywall = true })
                case .step1Progress: Step1ProgressScreen(model: step1, open: openBlock)
                }
            }
        }
        .task { await refresh() }
        .onChange(of: exam) { _, _ in Task { await refresh() } }
        .fullScreenCover(item: $route) { r in
            ShelfBlockScreen(blockID: r.id) {
                route = nil
                Task { await refresh() }
            }
        }
        .sheet(isPresented: $showPaywall, onDismiss: { Task { await refresh() } }) {
            RoundsPaywallView()
        }
    }

    private func openBlock(_ id: String) { route = ShelfBlockRoute(id: id) }

    private func refresh() async {
        switch exam {
        case .shelf: await shelf.refresh()
        case .step1: await step1.refresh()
        }
    }
}

// MARK: - Shelf Prep

@Observable
@MainActor
final class ShelfLandingModel {
    var loaded = false
    var loadError: String?
    var bank: [ShelfBankItem] = []
    var locked = false
    var history: [ShelfHistoryRow] = []
    var blocks: [ShelfBlockSummary] = []
    var drillsOn = false
    var progress: [String: ShelfProgress] = [:]

    var selected = "im"
    var mode = "tutor"
    var filters = ShelfFilters()
    var count = 10
    var pending = false
    var error: (text: String, upgrade: Bool)?

    private var backend: ShelfBackend { Shelf.backend }

    func refresh() async {
        do {
            async let b = backend.bank(.shelf)
            async let h = backend.history(.shelf)
            async let bl = backend.blocks(.shelf)
            async let d = backend.drillsEnabled()
            let (bank, history, blocks, drills) = try await (b, h, bl, d)
            if !bank.ok { loadError = bank.error ?? "Couldn't load Shelf Prep."; return }
            self.bank = bank.items ?? []
            self.locked = bank.locked ?? false
            self.history = history
            self.blocks = blocks
            self.drillsOn = drills
            self.progress = ShelfRules.shelfProgress(bank: self.bank, history: history, blocks: blocks)
            loadError = nil
            loaded = true
        } catch {
            if !loaded { loadError = "Check your connection and pull to refresh." }
        }
    }

    var current: ShelfProgress { progress[selected] ?? ShelfProgress() }
    var totals: ShelfProgress {
        progress.values.reduce(into: ShelfProgress()) { a, v in a.used += v.used; a.total += v.total; a.attempts += v.attempts; a.correct += v.correct }
    }
    var freeUsed: Bool { locked && current.blocks > 0 }
    var cap: Int { max(1, min(locked ? ShelfCatalog.freeBlockSize : ShelfCatalog.maxBlock, max(1, ShelfRules.available(current, filters)))) }
    var n: Int { min(count, cap) }
    var drillN: Int { min(count, locked ? ShelfCatalog.freeBlockSize : ShelfCatalog.maxBlock, max(1, current.total)) }
    var drill: ShelfDrillState { ShelfRules.drillState(history, clerkship: selected) }

    func setDrills(_ on: Bool) async {
        error = nil
        pending = true
        defer { pending = false }
        do { drillsOn = try await backend.setDrillsEnabled(on) } catch { self.error = ("Could not save that. Try again.", false) }
    }

    /// createBlock: pick the items with the web's rules, then ask the server.
    func start(kind: String) async -> ShelfStartOutcome? {
        error = nil
        guard let ck = ShelfCatalog.clerkship(selected) else { return fail("Pick a clerkship.") }
        var size = max(1, min(ShelfCatalog.maxBlock, kind == "drill" ? drillN : n))
        if locked { size = min(size, ShelfCatalog.freeBlockSize) }
        let pool = bank.filter { $0.clerkship == ck.key }
        let picked: [ShelfBankItem]
        if kind == "drill" {
            guard drillsOn else { return fail("Turn on weak-spot drills first.") }
            let answers = history.filter { $0.clerkship == ck.key && $0.selected != nil }
            let ws = ShelfRules.weakSpots(answers, clerkship: ck.key)
            guard ws.ready else {
                return fail("Answer \(ws.needed > 0 ? "\(ws.needed)" : "a few") more \(ck.label) questions across a couple of topics to unlock a drill.")
            }
            picked = ShelfRules.pickDrill(pool: pool, answers: answers, clerkship: ck.key, count: size)
        } else {
            let eligible = ShelfRules.eligible(pool, seen: ShelfRules.latest(history), filters: filters)
            guard !eligible.isEmpty else { return fail("No questions match those filters yet.") }
            picked = ShelfRules.spreadAcrossTopics(clerkship: ck.key, pool: eligible, count: size)
        }
        guard !picked.isEmpty else { return fail("No questions available yet.") }
        pending = true
        defer { pending = false }
        return await ShelfStarter.create(exam: .shelf, clerkship: ck.key, scope: ShelfScope(), mode: mode, kind: kind,
                                         ids: picked.map(\.id)) { [weak self] text, upgrade in self?.error = (text, upgrade) }
    }

    private func fail(_ text: String) -> ShelfStartOutcome {
        error = (text, false)
        return .failed(text, upgrade: false)
    }
}

enum ShelfStarter {
    /// The block id is made here, so a retry after a dropped connection
    /// returns the same block instead of starting a second one.
    @MainActor
    static func create(exam: ShelfExam, clerkship: String, scope: ShelfScope, mode: String, kind: String, ids: [String],
                       onError: (String, Bool) -> Void) async -> ShelfStartOutcome {
        let blockID = UUID()
        for attempt in 0..<2 {
            do {
                let res = try await Shelf.backend.createBlock(id: blockID, exam: exam, clerkship: clerkship, scope: scope,
                                                              mode: mode, kind: kind, questionIDs: ids)
                if res.ok, let id = res.id { return .started(id) }
                let text = res.error ?? "Could not start the block. Try again."
                onError(text, res.upgrade ?? false)
                return .failed(text, upgrade: res.upgrade ?? false)
            } catch {
                if attempt == 1 { break }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
        let text = "Could not start the block. Check your connection and try again."
        onError(text, false)
        return .failed(text, upgrade: false)
    }
}

struct ShelfLandingView: View {
    @Bindable var model: ShelfLandingModel
    let open: (String) -> Void
    let upgrade: () -> Void
    @State private var showOptions = false
    @State private var showDrill = false

    var body: some View {
        if !model.loaded {
            loadingOrError
        } else {
            VStack(alignment: .leading, spacing: 20) {
                if let b = model.blocks.first(where: { $0.status != "completed" }) {
                    ShelfResumeCard(title: (ShelfCatalog.clerkship(b.clerkship)?.label ?? b.clerkship) + (b.kind == "drill" ? " drill" : ""),
                                    block: b) { open(b.id) }
                }

                VStack(alignment: .leading, spacing: 10) {
                    ShelfSectionTitle("Clerkship")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(ShelfCatalog.clerkships) { c in
                            ShelfAreaTile(ring: c.short, title: c.label, progress: model.progress[c.key] ?? ShelfProgress(),
                                          selected: model.selected == c.key) {
                                model.selected = c.key
                                model.error = nil
                            }
                        }
                    }
                }

                ShelfSetupCard(title: ShelfCatalog.clerkship(model.selected)?.label ?? "",
                               blurb: ShelfCatalog.clerkship(model.selected)?.blurb ?? "",
                               mode: $model.mode,
                               summary: ShelfSetupCard.summary(n: model.n, filters: model.filters),
                               freeNote: model.locked ? "Free: one \(ShelfCatalog.freeBlockSize)-question block per clerkship" : nil,
                               error: model.error, upgrade: upgrade) { showOptions = true }

                // Drills appear once the player has answered enough to have weak spots.
                if model.drill.ready {
                    ShelfLinkRow(icon: "scope", tint: .red, title: "Drill your weak spots",
                                 subtitle: model.drill.weakest.map(\.topic).joined(separator: ", ")) { showDrill = true }
                }

                if model.totals.attempts > 0 || !model.blocks.isEmpty {
                    NavigationLink(value: QuestionBankPage.shelfProgress) {
                        ShelfLinkLabel(icon: "chart.bar.fill", tint: .blue, title: "Your progress",
                                       subtitle: ShelfLinkLabel.progressLine(model.totals, blocks: model.blocks.count))
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .sheet(isPresented: $showOptions) {
                ShelfOptionsSheet(title: "Block options") {
                    ShelfBlockOptions(mode: $model.mode, filters: $model.filters, count: $model.count,
                                      progress: model.current, cap: model.cap, showMode: false)
                }
            }
            .sheet(isPresented: $showDrill) {
                ShelfOptionsSheet(title: "Weak-spot drills") {
                    ShelfDrillPanel(model: model, open: { id in showDrill = false; open(id) },
                                    upgrade: { showDrill = false; upgrade() })
                }
            }
        }
    }

    @ViewBuilder
    private var loadingOrError: some View {
        if let e = model.loadError {
            ContentUnavailableView("Couldn't load Shelf Prep", systemImage: "wifi.exclamationmark", description: Text(e))
                .padding(.top, 40)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        }
    }
}

/// The web's drill card: opt in, see the weakest topics, start a drill.
struct ShelfDrillPanel: View {
    let model: ShelfLandingModel
    let open: (String) -> Void
    let upgrade: () -> Void

    var body: some View {
        let ds = model.drill
        let label = ShelfCatalog.clerkship(model.selected)?.label ?? ""
        VStack(alignment: .leading, spacing: 14) {
            if !model.drillsOn {
                Text("Blocks built from the topics you miss most, with spaced review of earlier questions mixed in.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Turn on drills") { Task { await model.setDrills(true) } }
                    .buttonStyle(.borderedProminent).tint(.purple).disabled(model.pending)
            } else if ds.ready {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(label) weak spots").font(.caption).foregroundStyle(.secondary)
                    Text("Weakest: \(ds.weakest.map(\.topic).joined(separator: ", "))").font(.system(.headline, design: .rounded))
                    Text(ds.weakest.map { "\($0.topic) \($0.pct)%" }.joined(separator: " · ") + " · about 70% weak topics, 30% spaced review")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.freeUsed {
                    Button { upgrade() } label: { Label("Unlock drills", systemImage: "lock.fill") }
                        .buttonStyle(.borderedProminent).tint(.purple)
                } else {
                    Button {
                        Task { if case let .started(id)? = await model.start(kind: "drill") { open(id) } }
                    } label: { Label("Drill \(model.drillN) questions", systemImage: "scope") }
                        .buttonStyle(.borderedProminent).tint(.purple).disabled(model.pending)
                }
                Button("Turn off drills") { Task { await model.setDrills(false) } }
                    .font(.caption).foregroundStyle(.secondary).disabled(model.pending)
            } else {
                Text("Answer \(ds.needed > 0 ? "\(ds.needed) more" : "a few more") \(label) questions across a couple of topics and we'll point you at the ones to drill.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Turn off drills") { Task { await model.setDrills(false) } }
                    .font(.caption).foregroundStyle(.secondary).disabled(model.pending)
            }
            if let e = model.error { ShelfErrorBanner(text: e.text, upgrade: e.upgrade, onUpgrade: upgrade) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One tap deeper: totals, every clerkship's numbers, drills and past blocks.
struct ShelfProgressScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: ShelfLandingModel
    let open: (String) -> Void
    let upgrade: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ShelfStatHeader(used: model.totals.used, total: model.totals.total, attempts: model.totals.attempts, correct: model.totals.correct)
                VStack(alignment: .leading, spacing: 10) {
                    ShelfSectionTitle("By clerkship")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(ShelfCatalog.clerkships) { c in
                            ShelfAreaCard(ring: c.short, title: c.label, progress: model.progress[c.key] ?? ShelfProgress(),
                                          selected: model.selected == c.key) {
                                model.selected = c.key
                                model.error = nil
                                dismiss()
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    ShelfSectionTitle("Weak-spot drills")
                    ShelfCard { ShelfDrillPanel(model: model, open: open, upgrade: upgrade) }
                }
                ShelfPastBlocks(blocks: model.blocks, empty: "Your blocks will show up here, ready to review.", open: open) { b in
                    (ShelfCatalog.clerkship(b.clerkship)?.label ?? b.clerkship) + (b.kind == "drill" ? " drill" : "")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Shelf progress")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
    }
}

struct ShelfStartBar: View {
    let model: ShelfLandingModel
    let open: (String) -> Void
    let upgrade: () -> Void

    var body: some View {
        if model.loaded {
            ShelfPinnedBar {
                if model.freeUsed {
                    GatePrimaryButton(title: "Unlock unlimited blocks", busyTitle: "", isBusy: false, isEnabled: true, action: upgrade)
                } else {
                    GatePrimaryButton(title: "Start \(model.n)-question block", busyTitle: "Building block…",
                                      isBusy: model.pending, isEnabled: model.current.total > 0) {
                        Task { if case let .started(id)? = await model.start(kind: "standard") { open(id) } }
                    }
                }
            }
        }
    }
}

// MARK: - Step 1 Prep

@Observable
@MainActor
final class Step1LandingModel {
    var loaded = false
    var loadError: String?
    var bank: [ShelfBankItem] = []
    var locked = false
    var history: [ShelfHistoryRow] = []
    var blocks: [ShelfBlockSummary] = []
    var resources: [String] = []
    var byDiscipline: [String: ShelfProgress] = [:]
    var bySystem: [String: Int] = [:]

    var discipline = "micro"
    var system = ""
    var mode = "tutor"
    var filters = ShelfFilters()
    var count = 10
    var pending = false
    var error: (text: String, upgrade: Bool)?

    private var backend: ShelfBackend { Shelf.backend }

    func refresh() async {
        do {
            async let b = backend.bank(.step1)
            async let h = backend.history(.step1)
            async let bl = backend.blocks(.step1)
            async let r = backend.step1Resources()
            let (bank, history, blocks, resources) = try await (b, h, bl, r)
            if !bank.ok { loadError = bank.error ?? "Couldn't load Step 1 Prep."; return }
            self.bank = bank.items ?? []
            self.locked = bank.locked ?? false
            self.history = history
            self.blocks = blocks
            self.resources = resources
            (byDiscipline, bySystem) = ShelfRules.step1Progress(bank: self.bank, history: history)
            loadError = nil
            loaded = true
        } catch {
            if !loaded { loadError = "Check your connection and pull to refresh." }
        }
    }

    var current: ShelfProgress { byDiscipline[discipline] ?? ShelfProgress() }
    var totals: ShelfProgress {
        byDiscipline.values.reduce(into: ShelfProgress()) { a, v in a.used += v.used; a.total += v.total; a.attempts += v.attempts; a.correct += v.correct }
    }
    /// Disciplines whose free block is used ('' = mixed).
    var usedFree: Set<String> { Set(blocks.map { $0.scope?.discipline ?? "" }) }
    var freeUsed: Bool { locked && usedFree.contains(discipline) }
    var cap: Int { max(1, min(locked ? ShelfCatalog.freeBlockSize : ShelfCatalog.maxBlock, max(1, ShelfRules.available(current, filters)))) }
    var n: Int { min(count, cap) }
    var nextResource: ShelfCatalog.Resource? { ShelfCatalog.step1Resources.first { !resources.contains($0.key) } }

    func toggleResource(_ key: String) async {
        let next = resources.contains(key) ? resources.filter { $0 != key } : resources + [key]
        let before = resources
        resources = next
        do { resources = try await backend.saveStep1Resources(next) } catch { resources = before; self.error = ("Could not save. Try again.", false) }
    }

    /// createStep1Block: filters over the player's Step 1 history, then a shuffle.
    func start() async -> ShelfStartOutcome? {
        error = nil
        let d = ShelfCatalog.step1Discipline(discipline)
        let s = system.isEmpty ? nil : ShelfCatalog.step1System(system)
        if !discipline.isEmpty && d == nil { return fail("Pick a discipline.") }
        if !system.isEmpty && s == nil { return fail("Pick a system.") }
        var size = max(1, min(ShelfCatalog.maxBlock, n))
        if locked { size = min(size, ShelfCatalog.freeBlockSize) }
        let pool = bank.filter { (discipline.isEmpty || $0.discipline == discipline) && (system.isEmpty || $0.system == system) }
        let eligible = ShelfRules.eligible(pool, seen: ShelfRules.latest(history), filters: filters)
        guard !eligible.isEmpty else { return fail("No questions match those filters yet.") }
        let picked = Array(eligible.shuffled().prefix(size))
        pending = true
        defer { pending = false }
        return await ShelfStarter.create(exam: .step1, clerkship: "step1", scope: ShelfScope(discipline: d?.key ?? "", system: s?.key ?? ""),
                                         mode: mode, kind: "standard", ids: picked.map(\.id)) { [weak self] text, upgrade in self?.error = (text, upgrade) }
    }

    private func fail(_ text: String) -> ShelfStartOutcome {
        error = (text, false)
        return .failed(text, upgrade: false)
    }
}

struct Step1LandingView: View {
    @Bindable var model: Step1LandingModel
    let open: (String) -> Void
    let upgrade: () -> Void
    @State private var showGuide = false
    @State private var showOptions = false

    var body: some View {
        if !model.loaded {
            if let e = model.loadError {
                ContentUnavailableView("Couldn't load Step 1 Prep", systemImage: "wifi.exclamationmark", description: Text(e)).padding(.top, 40)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
            }
        } else {
            VStack(alignment: .leading, spacing: 20) {
                if let b = model.blocks.first(where: { $0.status != "completed" }) {
                    ShelfResumeCard(title: Step1LandingModel.title(b), block: b) { open(b.id) }
                }

                ShelfLinkRow(icon: "sparkles", tint: .purple, title: "How to prep for Step 1",
                             subtitle: model.nextResource.map { "Next: finish \($0.label)" } ?? "Foundation resources done") { showGuide = true }

                VStack(alignment: .leading, spacing: 10) {
                    ShelfSectionTitle("Discipline")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(ShelfCatalog.step1Featured, id: \.self) { key in
                            if let d = ShelfCatalog.step1Discipline(key) {
                                ShelfAreaTile(ring: ShelfCatalog.step1Ring[key] ?? String(d.short.prefix(2)), title: d.short,
                                              progress: model.byDiscipline[key] ?? ShelfProgress(), selected: model.discipline == key) {
                                    model.discipline = key
                                    model.error = nil
                                }
                            }
                        }
                    }
                }

                let d = ShelfCatalog.step1Discipline(model.discipline)
                ShelfSetupCard(title: d?.label ?? "",
                               blurb: d.map { d in d.range.map { "\(d.blurb) \($0.lowerBound)–\($0.upperBound)% of the exam." } ?? d.blurb } ?? "",
                               mode: $model.mode,
                               summary: (model.system.isEmpty ? "All systems" : ShelfCatalog.step1System(model.system)?.short ?? "")
                                   + " · " + ShelfSetupCard.summary(n: model.n, filters: model.filters),
                               freeNote: model.locked ? "Free: one \(ShelfCatalog.freeBlockSize)-question block per discipline" : nil,
                               error: model.error, upgrade: upgrade) { showOptions = true }

                if model.totals.attempts > 0 || !model.blocks.isEmpty {
                    NavigationLink(value: QuestionBankPage.step1Progress) {
                        ShelfLinkLabel(icon: "chart.bar.fill", tint: .blue, title: "Your progress",
                                       subtitle: ShelfLinkLabel.progressLine(model.totals, blocks: model.blocks.count))
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .sheet(isPresented: $showGuide) { Step1GuideSheet(model: model) }
            .sheet(isPresented: $showOptions) {
                ShelfOptionsSheet(title: "Block options") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("System").font(.system(.subheadline, design: .rounded).weight(.bold))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ShelfChip(title: "All systems", on: model.system.isEmpty) { model.system = "" }
                                ForEach(ShelfCatalog.step1Systems.filter { (model.bySystem[$0.key] ?? 0) > 0 }) { s in
                                    ShelfChip(title: s.short, on: model.system == s.key) { model.system = s.key }
                                        .accessibilityLabel(s.label)
                                }
                            }
                        }
                    }
                    ShelfBlockOptions(mode: $model.mode, filters: $model.filters, count: $model.count,
                                      progress: model.current, cap: model.cap, showMode: false)
                }
            }
        }
    }
}

extension Step1LandingModel {
    static func title(_ b: ShelfBlockSummary) -> String {
        (ShelfCatalog.step1Discipline(b.scope?.discipline ?? "")?.label ?? "Mixed")
            + ((b.scope?.system ?? "").isEmpty ? "" : " · " + (ShelfCatalog.step1System(b.scope?.system ?? "")?.short ?? ""))
    }
}

/// One tap deeper: totals, every discipline's numbers and past blocks.
struct Step1ProgressScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: Step1LandingModel
    let open: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ShelfStatHeader(used: model.totals.used, total: model.totals.total, attempts: model.totals.attempts, correct: model.totals.correct)
                VStack(alignment: .leading, spacing: 10) {
                    ShelfSectionTitle("By discipline")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(ShelfCatalog.step1Featured, id: \.self) { key in
                            if let d = ShelfCatalog.step1Discipline(key) {
                                ShelfAreaCard(ring: ShelfCatalog.step1Ring[key] ?? String(d.short.prefix(2)), title: d.short,
                                              progress: model.byDiscipline[key] ?? ShelfProgress(), selected: model.discipline == key) {
                                    model.discipline = key
                                    model.error = nil
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                ShelfPastBlocks(blocks: model.blocks, empty: "Your Step 1 blocks will show up here, ready to review.", open: open) {
                    Step1LandingModel.title($0)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Step 1 progress")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
    }
}


/// The Step 1 guide's resource checklist (same `step1_guide_progress` row as
/// the web), with the full article on getrounds.app.
struct Step1GuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let model: Step1LandingModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Finish a foundation resource first, then start that discipline's questions. Tick what you've finished; it's saved to your account, on the web too.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section("Foundation resources") {
                    ForEach(ShelfCatalog.step1Resources) { r in
                        Button { Task { await model.toggleResource(r.key) } } label: {
                            HStack(spacing: 12) {
                                Image(systemName: model.resources.contains(r.key) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(model.resources.contains(r.key) ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.label).font(.system(.body, design: .rounded).weight(.semibold)).foregroundStyle(.primary)
                                    Text(r.note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityAddTraits(model.resources.contains(r.key) ? .isSelected : [])
                    }
                }
                Section {
                    Button {
                        if let url = URL(string: "https://getrounds.app/step1-guide") { openURL(url) }
                    } label: {
                        Label("Read the full Step 1 guide", systemImage: "safari")
                    }
                }
            }
            .navigationTitle("How to prep for Step 1")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct Step1StartBar: View {
    let model: Step1LandingModel
    let open: (String) -> Void
    let upgrade: () -> Void

    var body: some View {
        if model.loaded {
            ShelfPinnedBar {
                if model.freeUsed {
                    GatePrimaryButton(title: "Unlock unlimited blocks", busyTitle: "", isBusy: false, isEnabled: true, action: upgrade)
                } else {
                    GatePrimaryButton(title: model.current.total > 0 ? "Start \(model.n)-question block" : "Questions in review",
                                      busyTitle: "Building block…", isBusy: model.pending, isEnabled: model.current.total > 0) {
                        Task { if case let .started(id)? = await model.start() { open(id) } }
                    }
                }
            }
        }
    }
}
