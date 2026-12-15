//
//  PracticeTabView.swift
//  Rounds
//
//  The Practice tab. An "Up next" card picks one thing worth doing from the
//  player's own data (an unfinished question block, Training Ground reviews,
//  a script for a case they just missed), then the study tools with a live
//  number each, then the clinical reference tools.
//
//  Every number here comes from data the app already has: case history and
//  Training Ground (SwiftData + the review log), the cached illness-script
//  catalog, and the player's own question blocks through the same
//  `Shelf.backend.blocks` read the Question Banks screen makes.
//
//  Switches: Question Banks behind `enable_shelf_prep` (`Shelf.isEnabled`),
//  Training Ground behind `enable_training_ground` (`TrainingGround.isEnabled`).
//  Calculators, the Differential Builder and Illness Scripts have none.
//

import SwiftUI
import SwiftData

struct PracticeTabView: View {
    /// True while the Practice page is the visible tab, so the block read
    /// waits until the player actually looks.
    let isActive: Bool
    /// True while the Question Banks screen is open over the home screen; when
    /// it closes the block snapshot reloads, so a finished block drops off.
    var questionBanksOpen = false
    /// Differential Builder: out of free uses and not Pro.
    let differentialLocked: Bool
    /// Differential Builder: "2 free left" while a free player has some.
    let differentialFreeLeft: Int?
    let openCalculators: () -> Void
    let openDifferential: () -> Void
    let openIllnessScripts: () -> Void
    let openQuestionBanks: () -> Void
    let openTrainingGround: () -> Void

    @Query(sort: \CaseHistoryEntry.playedAt, order: .reverse) private var history: [CaseHistoryEntry]
    @State private var reasoning = ReasoningStore.shared
    @State private var blocks = PracticeBlockSnapshot.shared
    @State private var scripts = IllnessLibraryStore.shared
    @State private var openScript: PracticeScriptRoute?
    @State private var resumeBlock: PracticeBlockRoute?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let training = trainingStatus
        let categories = PracticeInsights.categoryAccuracy(history)
        let suggestion = PracticeInsights.suggest(
            block: Shelf.isEnabled ? blocks.unfinished : nil,
            reviewsDue: TrainingGround.isEnabled ? training.forToday : 0,
            history: history,
            categories: categories,
            questionBanksOn: Shelf.isEnabled,
            scriptCount: scripts.catalog.count
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                PracticeUpNextCard(suggestion: suggestion) { act(on: suggestion) }

                section("Study") { studyGrid(training, categories) }

                section("Clinical tools") {
                    VStack(spacing: 0) {
                        PracticeToolRow(
                            icon: "function",
                            title: "Clinical Calculators",
                            subtitle: "\(CalculatorLibrary.all.count) scores, PHQ-9 to CHA₂DS₂-VASc, with when-to-use guidance",
                            colors: [.blue, .purple],
                            action: openCalculators
                        )
                        Divider().padding(.leading, 70)
                        PracticeToolRow(
                            icon: "stethoscope",
                            title: "Differential Diagnosis Builder",
                            subtitle: "Type your findings, get a differential with evidence and next steps",
                            colors: [.teal, .green],
                            badge: differentialBadge,
                            action: openDifferential
                        )
                        Divider().padding(.leading, 70)
                        PracticeToolRow(
                            icon: "cross.case.fill",
                            title: "High-Yield Playbooks",
                            subtitle: "Step-by-step workups for common presentations",
                            colors: [.indigo, .blue],
                            badge: .soon,
                            action: nil
                        )
                    }
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.primary.opacity(0.06), lineWidth: 1))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .task(id: isActive) {
            guard isActive else { return }
            // Rx slots count toward "for today", as on the Progress card. Load
            // them once if nothing has yet; the Training Ground keeps them fresh.
            if TrainingGround.isEnabled, reasoning.state == .idle { await reasoning.refresh() }
            // First run: the script count comes from the catalog the library
            // screen loads; fetch it once if it isn't on disk yet.
            if scripts.catalog.isEmpty, !scripts.isRefreshingCatalog { await scripts.refreshCatalog() }
            await blocks.refresh()
        }
        .onChange(of: questionBanksOpen) { _, open in
            if !open { Task { await blocks.refresh(force: true) } }
        }
        .sheet(item: $openScript) { route in
            IllnessScriptSheet(condition: route.condition, reason: "review")
        }
        .fullScreenCover(item: $resumeBlock) { route in
            ShelfBlockScreen(blockID: route.id) {
                resumeBlock = nil
                Task { await blocks.refresh(force: true) }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Practice")
                .font(.system(.title2, design: .rounded).weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text("Master-clinician tools to use before anyone teaches you.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.system(.caption, design: .rounded).weight(.bold))
                .tracking(1.2)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private var differentialBadge: PracticeBadge? {
        if differentialLocked { return .pro }
        if let left = differentialFreeLeft { return .text("\(left) free left") }
        return nil
    }

    private enum StudyTool: Hashable { case questionBanks, training, scripts }

    /// Two columns (the home screen is a phone-width column on iPad too), one
    /// at accessibility text sizes. With an odd number of tools the first one
    /// runs full width, so no tile sits alone.
    @ViewBuilder
    private func studyGrid(_ training: TrainingStatus, _ categories: [PracticeInsights.CategoryScore]) -> some View {
        let tools: [StudyTool] = (Shelf.isEnabled ? [.questionBanks] : [])
            + (TrainingGround.isEnabled ? [.training] : []) + [.scripts]
        if typeSize.isAccessibilitySize {
            VStack(spacing: 12) {
                ForEach(tools, id: \.self) { tile($0, training, categories, wide: false) }
            }
        } else {
            let lead = tools.count.isMultiple(of: 2) ? nil : tools.first
            let rest = lead == nil ? tools : Array(tools.dropFirst())
            VStack(spacing: 12) {
                if let lead { tile(lead, training, categories, wide: true) }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top),
                                    GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(rest, id: \.self) { tile($0, training, categories, wide: false) }
                }
            }
        }
    }

    @ViewBuilder
    private func tile(_ tool: StudyTool, _ training: TrainingStatus, _ categories: [PracticeInsights.CategoryScore], wide: Bool) -> some View {
        switch tool {
        case .questionBanks: questionBankTile(wide: wide)
        case .training: trainingTile(training, wide: wide)
        case .scripts: scriptsTile(wide: wide, categories: categories)
        }
    }

    // MARK: Study tiles

    private func questionBankTile(wide: Bool) -> some View {
        let metric: (value: String?, label: String)
        var badge: PracticeBadge? = nil
        if let block = blocks.unfinished {
            metric = ("\(block.answered)/\(block.total)", "into your \(block.title) block")
            badge = .accent("Paused")
        } else if blocks.completedBlocks > 0 {
            metric = ("\(blocks.percentCorrect)%", "correct, last \(blocks.completedBlocks) \(blocks.completedBlocks == 1 ? "block" : "blocks")")
        } else {
            metric = (nil, "Shelf and Step 1 blocks, with an explanation for every choice")
        }
        return PracticeStudyTile(
            icon: "list.bullet.clipboard.fill",
            title: "Question Banks",
            metric: metric.value,
            metricLabel: metric.label,
            colors: [.blue, .purple],
            badge: badge,
            wide: wide,
            action: openQuestionBanks
        )
    }

    private func trainingTile(_ t: TrainingStatus, wide: Bool) -> some View {
        let metric: (String?, String)
        if t.forToday > 0 {
            metric = ("\(t.forToday)", t.forToday == 1 ? "review due today" : "reviews due today")
        } else if t.deckSize > 0 {
            metric = ("\(t.mastered)/\(t.deckSize)", "missed cases mastered")
        } else {
            metric = (nil, "Every case you miss comes back here, spaced so it sticks")
        }
        return PracticeStudyTile(
            icon: "dumbbell.fill",
            title: "Training Ground",
            metric: metric.0,
            metricLabel: metric.1,
            colors: [.indigo, .purple],
            badge: t.forToday > 0 ? .accent("Due") : (t.deckSize > 0 ? .done : nil),
            wide: wide,
            action: openTrainingGround
        )
    }

    private func scriptsTile(wide: Bool, categories: [PracticeInsights.CategoryScore]) -> some View {
        let missed = PracticeInsights.missedConditions(history)
        let metric: (String?, String)
        if let weakest = categories.first, categories.count > 1, weakest.percent < 80 {
            metric = ("\(weakest.percent)%", "correct in \(weakest.category), your weakest area")
        } else if missed > 0 {
            metric = ("\(missed)", missed == 1 ? "script for a case you missed" : "scripts for cases you missed")
        } else if scripts.catalog.count > 0 {
            metric = ("\(scripts.catalog.count)", "conditions, free to read")
        } else {
            metric = (nil, "Every condition in Rounds: presentation, workup, pathophys")
        }
        return PracticeStudyTile(
            icon: "books.vertical.fill",
            title: "Illness Scripts",
            metric: metric.0,
            metricLabel: metric.1,
            colors: [.blue, .indigo],
            badge: scripts.savedConditions.isEmpty ? nil : .text("\(scripts.savedConditions.count) saved"),
            wide: wide,
            action: openIllnessScripts
        )
    }

    // MARK: Data

    struct TrainingStatus {
        var forToday = 0
        var deckSize = 0
        var mastered = 0
    }

    /// The same numbers the Progress tab's Training Ground card shows.
    private var trainingStatus: TrainingStatus {
        guard TrainingGround.isEnabled else { return TrainingStatus() }
        let deck = TrainingGround.deck(history: history, library: TrainingGround.library())
        let summary = TrainingGroundScheduler.summarize(deck, startOfToday: TrainingGround.startOfToday)
        return TrainingStatus(forToday: summary.dueToday + reasoning.rxLeftToday,
                              deckSize: deck.count, mastered: summary.mastered)
    }

    private func act(on suggestion: PracticeSuggestion) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch suggestion {
        case .resume(let block): resumeBlock = PracticeBlockRoute(id: block.id)
        case .reviews: openTrainingGround()
        case .script(let condition, _, _): openScript = PracticeScriptRoute(condition: condition)
        case .startBlock: openQuestionBanks()
        case .browseScripts: openIllnessScripts()
        }
    }
}

// MARK: - Launch

extension HomeTab {
    /// The tab the home screen opens on. DEBUG builds take `-practiceTab`, so
    /// screenshots of this page need no taps.
    static var launchTab: HomeTab {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-practiceTab") { return .practice }
        #endif
        return .play
    }
}

// MARK: - Routes

struct PracticeScriptRoute: Identifiable { let condition: String; var id: String { condition } }
struct PracticeBlockRoute: Identifiable { let id: String }

// MARK: - Suggestion

enum PracticeSuggestion: Equatable {
    case resume(PracticeBlockSnapshot.Block)
    case reviews(Int)
    /// A condition from a recent miss, when it was missed, and the player's
    /// accuracy in its category (nil with too few plays to say).
    case script(condition: String, missedAt: Date, category: PracticeInsights.CategoryScore?)
    case startBlock
    case browseScripts(Int)
}

enum PracticeInsights {
    struct CategoryScore: Equatable {
        let category: String
        let played: Int
        let won: Int
        var percent: Int { played == 0 ? 0 : Int((Double(won) / Double(played) * 100).rounded()) }
    }

    /// Accuracy per case category, weakest first. Categories with fewer than
    /// three plays are left out: one loss is not a weak spot.
    static func categoryAccuracy(_ history: [CaseHistoryEntry]) -> [CategoryScore] {
        var played: [String: Int] = [:], won: [String: Int] = [:]
        for e in history where !e.category.isEmpty {
            played[e.category, default: 0] += 1
            if e.wasCorrect { won[e.category, default: 0] += 1 }
        }
        return played.compactMap { cat, n in n >= 3 ? CategoryScore(category: cat, played: n, won: won[cat] ?? 0) : nil }
            .sorted { $0.percent != $1.percent ? $0.percent < $1.percent : $0.played > $1.played }
    }

    /// Distinct diagnoses the player has missed and not won since.
    static func missedConditions(_ history: [CaseHistoryEntry]) -> Int {
        unresolvedMisses(history).count
    }

    /// Newest first. `history` is sorted newest first.
    static func unresolvedMisses(_ history: [CaseHistoryEntry]) -> [CaseHistoryEntry] {
        var seen = Set<UUID>(), out: [CaseHistoryEntry] = []
        for e in history where !seen.contains(e.caseID) {
            seen.insert(e.caseID)
            if !e.wasCorrect && !e.diagnosis.isEmpty { out.append(e) }
        }
        return out
    }

    /// One thing worth doing next, most unfinished first.
    static func suggest(block: PracticeBlockSnapshot.Block?, reviewsDue: Int, history: [CaseHistoryEntry],
                        categories: [CategoryScore], questionBanksOn: Bool, scriptCount: Int,
                        now: Date = Date()) -> PracticeSuggestion {
        if let block { return .resume(block) }
        if reviewsDue > 0 { return .reviews(reviewsDue) }
        if let miss = unresolvedMisses(history).first,
           now.timeIntervalSince(miss.playedAt) < 14 * 86_400 {
            return .script(condition: miss.diagnosis, missedAt: miss.playedAt,
                           category: categories.first { $0.category == miss.category })
        }
        return questionBanksOn ? .startBlock : .browseScripts(scriptCount)
    }
}

// MARK: - Question blocks (read only)

/// The player's newest unfinished question block and their recent accuracy,
/// from `Shelf.backend.blocks` (own rows, the Question Banks list). Read at
/// most every two minutes; nothing here writes.
@Observable
@MainActor
final class PracticeBlockSnapshot {
    static let shared = PracticeBlockSnapshot()

    struct Block: Equatable {
        let id: String
        let title: String
        /// Items answered so far (the block's current index).
        let answered: Int
        let total: Int
        let mode: String
        var progress: Double { total == 0 ? 0 : Double(answered) / Double(total) }
    }

    private(set) var unfinished: Block?
    private(set) var completedBlocks = 0
    private(set) var percentCorrect = 0
    private var lastLoad: Date?

    func refresh(force: Bool = false) async {
        guard Shelf.isEnabled else { return }
        if !force, let lastLoad, Date().timeIntervalSince(lastLoad) < 120 { return }
        lastLoad = Date()
        let backend = Shelf.backend
        let shelf = (try? await backend.blocks(.shelf)) ?? []
        let step1 = (try? await backend.blocks(.step1)) ?? []
        apply(shelf.map { ($0, Self.shelfTitle($0)) } + step1.map { ($0, Step1LandingModel.title($0)) })
    }

    private func apply(_ rows: [(ShelfBlockSummary, String)]) {
        let monthAgo = Date().addingTimeInterval(-30 * 86_400)
        let open = rows
            .filter { $0.0.status != "completed" && !$0.0.question_ids.isEmpty }
            .filter { (Shelf.date($0.0.created_at) ?? .distantPast) > monthAgo }
            .max { (Shelf.date($0.0.created_at) ?? .distantPast) < (Shelf.date($1.0.created_at) ?? .distantPast) }
        unfinished = open.map { b, title in
            Block(id: b.id, title: title, answered: min(b.current_index, b.question_ids.count),
                  total: b.question_ids.count, mode: b.mode)
        }
        let done = rows.map(\.0).filter { $0.status == "completed" }
        completedBlocks = done.count
        percentCorrect = ShelfRules.pct(done.reduce(0) { $0 + ($1.correct_count ?? 0) },
                                        done.reduce(0) { $0 + $1.question_ids.count })
    }

    private static func shelfTitle(_ b: ShelfBlockSummary) -> String {
        (ShelfCatalog.clerkship(b.clerkship)?.label ?? b.clerkship) + (b.kind == "drill" ? " drill" : "")
    }
}

// MARK: - Up next card

struct PracticeUpNextCard: View {
    let suggestion: PracticeSuggestion
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        let c = content
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text("UP NEXT")
                        .tracking(1.4)
                }
                .font(.system(.caption, design: .rounded).weight(.heavy))
                .foregroundStyle(.white.opacity(0.85))

                VStack(alignment: .leading, spacing: 6) {
                    Text(c.title)
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(c.detail)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let progress = c.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(PracticeBarStyle())
                        .accessibilityHidden(true)
                }

                HStack(spacing: 6) {
                    Text(c.cta)
                    Image(systemName: "arrow.right")
                }
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(c.colors.last ?? .purple)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.white, in: Capsule())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(alignment: .bottomTrailing) {
                Image(systemName: c.symbol)
                    .font(.system(size: 120, weight: .bold))
                    .foregroundStyle(.white.opacity(0.13))
                    .rotationEffect(.degrees(-12))
                    .offset(x: 18, y: 22)
                    .accessibilityHidden(true)
            }
            .background(
                LinearGradient(colors: c.colors,
                               startPoint: drift ? .topLeading : .leading,
                               endPoint: drift ? .bottomTrailing : .trailing)
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: (c.colors.last ?? .purple).opacity(0.3), radius: 12, y: 6)
        }
        .buttonStyle(PracticePressStyle(scale: 0.98))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Up next: \(c.title). \(c.detail)")
        .accessibilityHint(c.cta)
        .accessibilityAddTraits(.isButton)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 6).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    private struct Content {
        let title: String
        let detail: String
        let cta: String
        let symbol: String
        let colors: [Color]
        var progress: Double? = nil
    }

    private var content: Content {
        switch suggestion {
        case .resume(let b):
            let left = b.total - b.answered
            return Content(
                title: "Finish your \(b.title) block",
                detail: "\(b.answered) of \(b.total) answered, \(left) to go. \(b.mode == "timed" ? "Timed" : "Tutor") mode, right where you paused.",
                cta: "Resume block", symbol: "list.bullet.clipboard.fill",
                colors: [.blue, .purple], progress: b.progress)
        case .reviews(let n):
            return Content(
                title: n == 1 ? "1 review due today" : "\(n) reviews due today",
                detail: "Cases you missed come back just before they slip. A few minutes keeps them.",
                cta: "Start reviews", symbol: "dumbbell.fill",
                colors: [.indigo, .purple])
        case .script(let condition, let missedAt, let category):
            var detail = "You missed it \(missedAt.formatted(.relative(presentation: .named)))."
            if let category { detail += " \(category.category) is at \(category.percent)% for you." }
            detail += " The script turns the miss into a pattern."
            return Content(
                title: "Read up on \(condition)", detail: detail,
                cta: "Open the script", symbol: "books.vertical.fill",
                colors: [.teal, .blue])
        case .startBlock:
            return Content(
                title: "Try a question block",
                detail: "Shelf and Step 1 questions, tutor or timed, with an explanation for every choice.",
                cta: "Open Question Banks", symbol: "list.bullet.clipboard.fill",
                colors: [.blue, .purple])
        case .browseScripts(let count):
            return Content(
                title: "Explore the illness scripts",
                detail: count > 0 ? "\(count) conditions: presentation, workup, pathophys and pivots."
                                  : "Every condition in Rounds: presentation, workup, pathophys and pivots.",
                cta: "Browse scripts", symbol: "books.vertical.fill",
                colors: [.blue, .indigo])
        }
    }
}

/// Scales a card down while pressed. A button style, not a drag gesture, so
/// it never competes with the scroll view.
private struct PracticePressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

private struct PracticeBarStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white)
                    .frame(width: max(8, geo.size.width * (configuration.fractionCompleted ?? 0)))
            }
        }
        .frame(height: 6)
    }
}

// MARK: - Tiles and rows

enum PracticeBadge: Equatable {
    case pro, soon, done
    case text(String)
    case accent(String)
}

struct PracticeBadgeView: View {
    let badge: PracticeBadge

    var body: some View {
        switch badge {
        case .pro:
            Label("PRO", systemImage: "crown.fill")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(LinearGradient(colors: [.orange, .pink], startPoint: .leading, endPoint: .trailing)))
        case .soon:
            pill("SOON", fg: .secondary, bg: Color.secondary.opacity(0.15))
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
                .accessibilityLabel("All caught up")
        case .text(let s):
            pill(s, fg: .secondary, bg: Color.secondary.opacity(0.15))
        case .accent(let s):
            pill(s.uppercased(), fg: .white, bg: Color.orange)
        }
    }

    private func pill(_ s: String, fg: Color, bg: Color) -> some View {
        Text(s)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(fg)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(bg))
            .lineLimit(1)
    }
}

/// A study tool with one live number. `wide` lays it out in a row for a
/// full-width slot: icon and name on the left, the number on the right.
struct PracticeStudyTile: View {
    let icon: String
    let title: String
    /// The live number; nil shows the label alone, larger.
    let metric: String?
    let metricLabel: String
    let colors: [Color]
    var badge: PracticeBadge? = nil
    var wide = false
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Group {
                if wide { wideLayout } else { tallLayout }
            }
            .padding(16)
            .background(
                LinearGradient(colors: colors.map { $0.opacity(0.10) }, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PracticePressStyle(scale: 0.97))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, metric.map { "\($0) \(metricLabel)" } ?? metricLabel].joined(separator: ". "))
        .accessibilityAddTraits(.isButton)
    }

    private var iconView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 42, height: 42)
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    private var titleView: some View {
        Text(title)
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var metricView: some View {
        if let metric {
            Text(metric)
            .font(.system(.title, design: .rounded).weight(.bold))
            .foregroundStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    private var labelView: some View {
        Text(metricLabel)
            .font(metric == nil ? .subheadline : .caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var tallLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                iconView
                Spacer(minLength: 4)
                if let badge { PracticeBadgeView(badge: badge) }
            }
            titleView
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 2) {
                metricView
                labelView
            }
        }
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
    }

    private var wideLayout: some View {
        HStack(alignment: .center, spacing: 14) {
            iconView
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    titleView
                    if let badge { PracticeBadgeView(badge: badge) }
                }
                labelView
            }
            Spacer(minLength: 8)
            metricView
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A reference tool: icon, name, one line, and a badge or chevron.
struct PracticeToolRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let colors: [Color]
    var badge: PracticeBadge? = nil
    let action: (() -> Void)?

    var body: some View {
        Button {
            guard let action else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 42, height: 42)
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let badge {
                    PracticeBadgeView(badge: badge)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .opacity(action == nil ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint(action == nil ? "Coming soon" : "")
    }
}
