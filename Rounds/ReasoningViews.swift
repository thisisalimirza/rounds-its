//
//  ReasoningViews.swift
//  Rounds
//
//  The phone's Reasoning Fingerprint and Rounds Rx screens, with the same
//  words, states and numbers as the web (components/app/FingerprintCard.tsx,
//  app/app/play/rx/RxView.tsx, components/game/RxCards.tsx), drawn in the
//  app's newer style (lavender wash, frosted cards, blue → purple).
//
//  Entry point: `ReasoningProgressCard` on the Progress tab. It owns its own
//  sheets, so ContentView only places it.
//

import SwiftUI
import UIKit
import Supabase

// MARK: - Shared bits

private let reasoningGradient = LinearGradient(colors: [.blue, .purple],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)

private func traitColors(_ key: TraitKey) -> [Color] {
    switch key {
    case .patience: return [.blue, .purple]
    case .gathering: return [.purple, .pink]
    case .instinct: return [.pink, Color(red: 1, green: 0.42, blue: 0.4)]
    case .recovery: return [.orange, Color(red: 1, green: 0.42, blue: 0.4)]
    case .speed: return [.green, .blue]
    case .grit: return [Color(red: 1, green: 0.42, blue: 0.4), .orange]
    }
}

private func plural(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? one : many }

// MARK: - Progress tab card

/// Two rows on the Progress tab: your fingerprint, and today's Rx.
struct ReasoningProgressCard: View {
    @State private var store = ReasoningStore.shared
    @State private var sheet: ReasoningSheet?

    enum ReasoningSheet: String, Identifiable {
        case fingerprint, rx
        var id: String { rawValue }
    }

    var body: some View {
        if ReasoningStore.fingerprintEnabled || ReasoningStore.rxEnabled {
            VStack(spacing: 0) {
                if ReasoningStore.fingerprintEnabled {
                    row(icon: "touchid", colors: [.blue, .purple], title: "Reasoning fingerprint",
                        subtitle: fingerprintLine) { sheet = .fingerprint }
                }
                if ReasoningStore.fingerprintEnabled && ReasoningStore.rxEnabled {
                    Divider().padding(.leading, 60)
                }
                if ReasoningStore.rxEnabled {
                    row(icon: "pills.fill", colors: [.purple, .pink], title: "Rounds Rx",
                        subtitle: rxLine) { sheet = .rx }
                }
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.purple.opacity(0.15), lineWidth: 1))
            .task { await store.refresh() }
            .onAppear(perform: openFromLaunchArgument)
            .sheet(item: $sheet, onDismiss: { Task { await store.refresh(force: true) } }) { which in
                switch which {
                case .fingerprint: FingerprintScreen()
                case .rx: RxScreen()
                }
            }
        }
    }

    private var fingerprintLine: String {
        guard let fp = store.fingerprint else { return "How you crack a case" }
        if let a = fp.archetype { return "\(a.emoji) \(a.name)" }
        let left = max(0, fp.unlockAt - fp.cases)
        return "\(left) more \(plural(left, "case", "cases")) to reveal your style"
    }

    private var rxLine: String {
        guard let rx = store.rx else { return RoundsRx.blurb }
        if let plan = rx.plan { return "\(plan.emoji) \(plan.name) · \(rx.done) of \(RoundsRx.size) played" }
        return RoundsRx.blurb
    }

    private func row(icon: String, colors: [Color], title: String, subtitle: String,
                     action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 36, height: 36)
                    .overlay(Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(.white))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    #if DEBUG
    /// Once per launch, so closing the sheet doesn't reopen it.
    private static var openedFromLaunchArgument = false
    #endif

    /// DEBUG screenshots: `-openFingerprint` / `-openRx`.
    private func openFromLaunchArgument() {
        #if DEBUG
        guard !Self.openedFromLaunchArgument else { return }
        Self.openedFromLaunchArgument = true
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-openFingerprint") { sheet = .fingerprint }
        if args.contains("-openRx") { sheet = .rx }
        #endif
    }
}

// MARK: - Fingerprint screen

struct FingerprintScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = ReasoningStore.shared
    @State private var showingRx = false

    var body: some View {
        NavigationStack {
            ZStack {
                GateBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        switch store.state {
                        case .failed where store.fingerprint == nil:
                            ReasoningErrorCard { Task { await store.refresh(force: true) } }
                        default:
                            if let fp = store.fingerprint {
                                if fp.unlocked { unlockedCard(fp) } else { lockedCard(fp) }
                            } else {
                                ProgressView().padding(.top, 80)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .adaptiveContentWidth()
                }
            }
            .navigationTitle("Reasoning fingerprint")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseToolbarItem { dismiss() } }
            .navigationDestination(isPresented: $showingRx) { RxContent() }
            .task { await store.refresh() }
        }
    }

    private func lockedCard(_ fp: Fingerprint) -> some View {
        let left = max(0, fp.unlockAt - fp.cases)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.systemBackground))
                    .frame(width: 44, height: 44)
                    .overlay(Image(systemName: "lock.fill").foregroundStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    ConnectionsEyebrow(text: "Reasoning fingerprint")
                    Text("\(left) more \(plural(left, "case", "cases")) to reveal your style")
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                }
            }
            Text("Are you a Sharpshooter or a Detective? Your fingerprint shows how you crack a case.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ProgressView(value: Double(min(fp.cases, fp.unlockAt)), total: Double(fp.unlockAt))
                .tint(.purple)
            GatePrimaryButton(title: "Play a case", busyTitle: "", isBusy: false, isEnabled: true) { dismiss() }
                .padding(.top, 4)
        }
        .connectionsCard(padding: 18)
    }

    private func unlockedCard(_ fp: Fingerprint) -> some View {
        VStack(spacing: 16) {
            if let a = fp.archetype {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Reasoning fingerprint")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    HStack(spacing: 12) {
                        Text(a.emoji).font(.system(size: 44))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.name)
                                .font(.system(.title, design: .rounded).weight(.bold))
                            Text(a.tagline)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                    Text("From \(fp.cases.formatted()) cases. Shifts as you play.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(reasoningGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .purple.opacity(0.25), radius: 14, y: 6)
            }

            VStack(spacing: 0) {
                ForEach(Array(fp.traits.enumerated()), id: \.element.id) { index, trait in
                    TraitRow(trait: trait)
                    if index < fp.traits.count - 1 { Divider() }
                }
            }
            .connectionsCard(padding: 16)

            if let g = fp.growth {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "sparkles").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 8) {
                        (Text("Level up: \(g.label). ").fontWeight(.semibold) + Text(g.read))
                            .font(.subheadline)
                        if ReasoningStore.rxEnabled {
                            Button {
                                showingRx = true
                            } label: {
                                Text("Your Rx")
                                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(Capsule().fill(Color.primary))
                                    .foregroundStyle(Color(.systemBackground))
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }
}

private struct TraitRow: View {
    let trait: Trait

    var body: some View {
        let locked = trait.score == nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(trait.label)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(locked ? .secondary : .primary)
                Spacer()
                Text(locked ? "\(min(trait.sample, trait.needs))/\(trait.needs)" : "\(trait.score ?? 0)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.15))
                    if locked {
                        Capsule().fill(Color.gray.opacity(0.3))
                            .frame(width: geo.size.width * CGFloat(min(trait.sample, trait.needs)) / CGFloat(max(1, trait.needs)))
                    } else {
                        Capsule()
                            .fill(LinearGradient(colors: traitColors(trait.key), startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * CGFloat(max(4, trait.score ?? 0)) / 100)
                    }
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text(trait.read)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rx screen

struct RxScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RxContent()
                .toolbar { CloseToolbarItem { dismiss() } }
        }
    }
}

/// The Rx page body, usable inside any NavigationStack (the Rx sheet, or
/// pushed from the fingerprint).
struct RxContent: View {
    @State private var store = ReasoningStore.shared
    @State private var playing: RxCaseRoute?
    @State private var missingCase = false
    @State private var viewedKey: String?

    struct RxCaseRoute: Hashable, Identifiable {
        let caseID: UUID
        let trait: TraitKey
        var id: UUID { caseID }
    }

    var body: some View {
        ZStack {
            GateBackground()
            ScrollView {
                VStack(spacing: 16) {
                    if let rx = store.rx {
                        header(rx)
                        if let plan = rx.plan { prescription(rx, plan) ; slotList(rx, plan) } else { waiting(rx.fingerprint) }
                    } else if store.state == .failed {
                        ReasoningErrorCard { Task { await store.refresh(force: true) } }
                    } else {
                        ProgressView().padding(.top, 80)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .adaptiveContentWidth()
            }
        }
        .navigationTitle("Rounds Rx")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $playing) { route in
            if let medicalCase = Self.medicalCase(route.caseID) {
                GameView(medicalCase: medicalCase, caseContext: .category(medicalCase.category), rxTrait: route.trait)
            }
        }
        .alert("This case isn't on your phone yet", isPresented: $missingCase) {
            Button("OK") {}
        } message: {
            Text("Your case library is still updating. Try again in a moment.")
        }
        .task { await store.refresh() }
        .onChange(of: playing) { _, now in
            // Back from a case: today's set now shows the play.
            if now == nil { Task { await store.refresh(force: true) } }
        }
        .onChange(of: store.rx, initial: true) { _, rx in trackViewed(rx) }
    }

    private static func medicalCase(_ id: UUID) -> MedicalCase? {
        CaseStore.shared.cases.first { $0.id == id }
    }

    /// The web's `rx_viewed`, once per distinct state of today's set.
    private func trackViewed(_ rx: RxSet?) {
        guard let rx, let plan = rx.plan, let first = rx.slots.first,
              let firstID = UUID(uuidString: first.caseID) else { return }
        let key = "\(plan.trait.rawValue):\(rx.done):\(rx.met):\(rx.slots.map(\.caseID).joined())"
        guard key != viewedKey else { return }
        viewedKey = key
        PlayAttempt(caseID: firstID, mode: "rx").emit("rx_viewed", [
            "trait": .string(plan.trait.rawValue),
            "done": .integer(rx.done),
            "met": .integer(rx.met),
            "case_ids": .array(rx.slots.map { .string($0.caseID) }),
        ])
    }

    // MARK: Sections

    private func header(_ rx: RxSet) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RoundsRx.blurb)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            RxStepsView()
            if let use = store.allowance { RxFreeMeter(use: use) }
        }
        .connectionsCard(padding: 16)
    }

    private func waiting(_ fp: Fingerprint) -> some View {
        let left = max(0, fp.unlockAt - fp.cases)
        let line: String
        if !fp.unlocked && left > 0 {
            line = "Play \(left) more \(plural(left, "case", "cases")) and your first set is ready."
        } else if fp.unlocked {
            line = "Nothing to train right now. Rx shows up when a skill starts to slip."
        } else {
            line = "A few more clue-by-clue cases and your first set is ready."
        }
        return HStack(spacing: 12) {
            Text("🌱").font(.title)
            Text(line).font(.subheadline)
            Spacer(minLength: 0)
        }
        .connectionsCard(padding: 16)
    }

    private static let stars = ["Not yet", "One down", "Two down", "Full course 🏆"]

    private func prescription(_ rx: RxSet, _ plan: RxPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(plan.emoji).font(.system(size: 40))
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.name).font(.system(.title2, design: .rounded).weight(.bold))
                    Text("Aimed at \(rx.fingerprint.growth?.label ?? ""), the skill with the most room to grow.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            Text(plan.pitch).font(.subheadline).foregroundStyle(.white.opacity(0.92))
            (Text("The goal: ").fontWeight(.semibold) + Text(plan.goal))
                .font(.subheadline)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(rx.slots) { s in
                        Capsule()
                            .fill(.white.opacity(s.play?.met == true ? 1 : s.play != nil ? 0.45 : 0.2))
                            .frame(width: 30, height: 9)
                    }
                }
                .accessibilityLabel("\(rx.met) of \(RoundsRx.size) goals hit")
                Text("\(Self.stars[min(rx.met, 3)]) · \(rx.done)/\(RoundsRx.size) played")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(reasoningGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .purple.opacity(0.25), radius: 14, y: 6)
    }

    private func slotList(_ rx: RxSet, _ plan: RxPlan) -> some View {
        let next = rx.slots.first { $0.play == nil }
        return VStack(spacing: 12) {
            ForEach(Array(rx.slots.enumerated()), id: \.element.id) { index, slot in
                RxSlotRow(index: index, slot: slot, isNext: slot.id == next?.id) {
                    guard let id = UUID(uuidString: slot.caseID), Self.medicalCase(id) != nil else {
                        missingCase = true
                        return
                    }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    playing = RxCaseRoute(caseID: id, trait: plan.trait)
                }
            }
            if next == nil {
                VStack(spacing: 4) {
                    Text(rx.met == RoundsRx.size ? "🏆" : rx.met > 0 ? "💊" : "🌱").font(.largeTitle)
                    Text(rx.met == RoundsRx.size ? "Perfect course. Every goal hit."
                         : "Course done. \(rx.met) of \(RoundsRx.size) goals hit.")
                        .font(.system(.headline, design: .rounded))
                    Text("A new set of three tomorrow.").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .connectionsCard(padding: 18)
            }
            if !rx.focus.isEmpty {
                Text("From topics you’ve missed: \(rx.focus.joined(separator: ", ")).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
    }
}

private struct RxSlotRow: View {
    let index: Int
    let slot: RxSlot
    let isNext: Bool
    let onPlay: () -> Void

    var body: some View {
        let content = HStack(spacing: 14) {
            badge
            VStack(alignment: .leading, spacing: 3) {
                Text("Case \(index + 1) · \(slot.category.isEmpty ? "Mystery" : slot.category)")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if isNext {
                Text("Start")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Color.primary))
                    .foregroundStyle(Color(.systemBackground))
            }
        }
        .connectionsCard(padding: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(isNext ? Color.purple.opacity(0.4) : .clear, lineWidth: 1.5)
        )

        if slot.play == nil {
            Button(action: onPlay) { content }.buttonStyle(PressableButtonStyle())
        } else {
            content
        }
    }

    private var detail: String {
        if let p = slot.play {
            let what = p.met ? "Goal hit" : p.wasCorrect ? "Solved, goal missed" : "Missed"
            return "\(what) · \(p.hintsUsed) \(plural(p.hintsUsed, "clue", "clues")), \(p.guessCount) \(plural(p.guessCount, "guess", "guesses"))"
        }
        let d = min(5, max(0, slot.difficulty))
        return String(repeating: "●", count: d) + String(repeating: "○", count: 5 - d) + " difficulty"
    }

    @ViewBuilder private var badge: some View {
        let tint: Color = slot.play?.met == true ? .green : slot.play != nil ? Color(red: 1, green: 0.42, blue: 0.4) : .secondary
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(tint.opacity(slot.play == nil ? 0.12 : 0.15))
            .frame(width: 44, height: 44)
            .overlay {
                if slot.play?.met == true {
                    Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(tint)
                } else if slot.play != nil {
                    Image(systemName: "xmark").font(.body.weight(.bold)).foregroundStyle(tint)
                } else {
                    Text("#\(index + 1)").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Small shared pieces

struct RxStepsView: View {
    var body: some View {
        HStack(spacing: 8) {
            ForEach(RoundsRx.steps, id: \.n) { step in
                VStack(spacing: 2) {
                    Text(step.n).font(.caption2.weight(.semibold)).foregroundStyle(.purple)
                    Text(step.title).font(.caption.weight(.semibold))
                    Text(step.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.vertical, 10).padding(.horizontal, 6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("How Rounds Rx works")
    }
}

struct RxFreeMeter: View {
    let use: RoundsRx.FreeUse

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(min(use.comebacks, RoundsRx.freeComebacks))/\(RoundsRx.freeComebacks) comebacks")
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.purple.opacity(0.12)))
                    .foregroundStyle(.purple)
                Text("\(min(use.days, RoundsRx.freeDays))/\(RoundsRx.freeDays) days")
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            .font(.caption.weight(.semibold))
            Text(use.usedUp ? RoundsRx.freeDone : RoundsRx.freeLine)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// On the case screen while an Rx case is being played (web `RxBanner`).
struct RxBanner: View {
    let plan: RxPlan

    var body: some View {
        HStack(spacing: 12) {
            Text(plan.emoji).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Rounds Rx · \(plan.name)".uppercased())
                    .font(.system(.caption2, design: .rounded).weight(.semibold))
                    .tracking(0.5)
                    .foregroundStyle(.purple)
                Text(plan.goal).font(.subheadline)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// After an Rx case (web `RxResult`). "Next case" goes back to the set.
struct RxResultCard: View {
    let plan: RxPlan
    let met: Bool
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(met ? "💊" : "🌱").font(.largeTitle)
            VStack(alignment: .leading, spacing: 2) {
                Text(met ? "Goal hit. That’s a comeback." : "Goal missed this time.")
                    .font(.system(.headline, design: .rounded))
                Text(plan.chip).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(action: onNext) {
                HStack(spacing: 4) {
                    Text("Next case")
                    Image(systemName: "arrow.right")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Color.primary))
                .foregroundStyle(Color(.systemBackground))
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(14)
        .background((met ? Color.green : Color.gray).opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct ReasoningErrorCard: View {
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").font(.title).foregroundStyle(.secondary)
            Text("Couldn't load this right now.").font(.system(.headline, design: .rounded))
            Text("It's built from your plays on the server. Check your connection and try again.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try again", action: retry).buttonStyle(.borderedProminent).tint(.purple)
        }
        .frame(maxWidth: .infinity)
        .connectionsCard(padding: 20)
    }
}

private struct CloseToolbarItem: ToolbarContent {
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button(action: action) {
                Image(systemName: "xmark").font(.body.weight(.semibold))
            }
            .accessibilityLabel("Close")
        }
    }
}
