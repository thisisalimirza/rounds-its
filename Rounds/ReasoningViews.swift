//
//  ReasoningViews.swift
//  Rounds
//
//  The phone's Reasoning Fingerprint and Rounds Rx screens, with the same
//  words, states and numbers as the web (components/app/FingerprintCard.tsx,
//  app/app/play/rx/RxView.tsx, components/game/RxCards.tsx), drawn in the
//  app's newer style (lavender wash, frosted cards, blue → purple).
//
//  Entry point: `ReasoningHubSection`, made to sit inside the Training Ground
//  hub. Telemetry has no UI.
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

// MARK: - Training Ground section

/// "Your reasoning": the one place these features show on the phone. Built to
/// drop into the Training Ground hub (or any NavigationStack): one compact
/// card with a one-line read of your style and today's Rx; the full
/// fingerprint and the Rx page are one tap deeper (pushed, not sheets).
///
/// Shows nothing when both switches are off, while the first load runs, if it
/// fails, or when the player has no plays yet.
struct ReasoningHubSection: View {
    @State private var store = ReasoningStore.shared

    var body: some View {
        // A container that always exists, so `.task` runs (and loads) even
        // while there's nothing to show; empty, it takes no height.
        VStack(spacing: 0) {
            if ReasoningStore.fingerprintEnabled || ReasoningStore.rxEnabled,
               let fp = store.fingerprint, fp.cases > 0 {
                // Title inside the card, like the hub's other cards ("Up next").
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your reasoning")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .padding(.bottom, 8)
                    if fp.unlocked {
                        unlockedRows(fp)
                    } else {
                        row(icon: "touchid", colors: [.blue, .purple],
                            title: "Your reasoning style",
                            subtitle: lockedLine(fp), chevron: false)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .task { await store.refresh() }
    }

    @ViewBuilder
    private func unlockedRows(_ fp: Fingerprint) -> some View {
        let showFingerprint = ReasoningStore.fingerprintEnabled
        let rxPlan = ReasoningStore.rxEnabled ? store.rx?.plan : nil
        if showFingerprint {
            NavigationLink { FingerprintContent() } label: {
                row(icon: "touchid", colors: [.blue, .purple],
                    title: fp.archetype.map { "\($0.emoji) \($0.name)" } ?? "Your reasoning style",
                    subtitle: insightLine(fp))
            }
            .buttonStyle(.plain)
        }
        if showFingerprint && rxPlan != nil { Divider().padding(.leading, 44) }
        if let rx = store.rx, let plan = rxPlan {
            NavigationLink { RxContent() } label: {
                row(icon: "pills.fill", colors: [.purple, .pink],
                    title: "Today's Rx: \(plan.name)",
                    subtitle: rx.done >= RoundsRx.size
                        ? "Done for today · \(rx.met) of \(RoundsRx.size) goals hit"
                        : "\(rx.done) of \(RoundsRx.size) played")
            }
            .buttonStyle(.plain)
        }
    }

    /// The one-line read: what to work on, else the archetype's tagline.
    private func insightLine(_ fp: Fingerprint) -> String {
        if let g = fp.growth { return "Habit to train: \(g.label.lowercased())" }
        return fp.archetype?.tagline ?? "From \(fp.cases.formatted()) cases"
    }

    private func lockedLine(_ fp: Fingerprint) -> String {
        let left = max(0, fp.unlockAt - fp.cases)
        return "\(left) more \(plural(left, "case", "cases")) to reveal it"
    }

    private func row(icon: String, colors: [Color], title: String, subtitle: String,
                     chevron: Bool = true) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.headline, design: .rounded)).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if chevron {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

#if DEBUG
/// Screenshot stand-in for the hub until Training Ground lands:
/// a grouped page with the section, inside a NavigationStack.
struct ReasoningHubPreview: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .frame(height: 140)
                        .overlay(Text("Training Ground: due today").foregroundStyle(.secondary))
                    ReasoningHubSection()
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Training Ground")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
}
#endif

// MARK: - Fingerprint screen

struct FingerprintScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FingerprintContent()
                .toolbar { CloseToolbarItem { dismiss() } }
        }
    }
}

/// The fingerprint page body, usable inside any NavigationStack (its own
/// sheet, or pushed from the Training Ground section).
struct FingerprintContent: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = ReasoningStore.shared
    @State private var showingRx = false

    var body: some View {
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
            .navigationTitle("Your habits")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showingRx) { RxContent() }
            .task { await store.refresh() }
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
                    Text("Your reasoning style")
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

            VStack(alignment: .leading, spacing: 0) {
                Text("How you play, worked out from your own cases. A longer bar means a stronger habit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                ForEach(Array(fp.traits.enumerated()), id: \.element.id) { index, trait in
                    TraitRow(trait: trait)
                    if index < fp.traits.count - 1 { Divider() }
                }
            }
            .connectionsCard(padding: 16)

            if let g = fp.growth { HabitToTrainCard(trait: g) { showingRx = true } }
        }
    }
}

/// "We spotted this habit; training it helps; want it in your daily
/// training?" Daily Rx practice is opt-in: the set joins Training Ground's
/// Today only after the player taps "Train this habit".
struct HabitToTrainCard: View {
    let trait: Trait
    let open: () -> Void
    @State private var store = ReasoningStore.shared
    @State private var saving = false
    @State private var failed = false
    @State private var confirmStop = false

    var body: some View {
        let plan = RoundsRx.plan(trait.key)
        let training = store.isTraining
        VStack(alignment: .leading, spacing: 10) {
            Label("The habit to train", systemImage: "sparkles")
                .font(.system(.caption, design: .rounded).weight(.bold))
                .textCase(.uppercase)
                .foregroundStyle(.orange)
            Text(trait.label)
                .font(.system(.title3, design: .rounded).weight(.bold))
            Text("We spotted this from how you play. \(trait.how) Training it will sharpen your clinical reasoning.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if ReasoningStore.rxEnabled {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: training ? "checkmark.circle.fill" : "calendar.badge.plus")
                        .foregroundStyle(training ? .green : .purple)
                        .accessibilityHidden(true)
                    Text(training
                         ? "In your daily training. 3 practice cases a day are in **Today**. Each has one goal: \(Self.lowerFirst(plan.goal))"
                         : "Want to train it? We'll add 3 practice cases a day to **Today** in your Training Ground. Each has one goal: \(Self.lowerFirst(plan.goal))")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.systemBackground).opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .animation(.snappy, value: training)

                HStack(spacing: 14) {
                    Button {
                        if training { open() } else { optIn() }
                    } label: {
                        HStack(spacing: 6) {
                            if saving { ProgressView().tint(Color(.systemBackground)) }
                            Text(training ? (store.rxLeftToday == 0 ? "See today's practice" : "Start today's practice")
                                          : "Train this habit")
                        }
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Capsule().fill(Color.primary))
                        .foregroundStyle(Color(.systemBackground))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(saving)
                    if training {
                        Button("Stop") { confirmStop = true }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if failed {
                    Text("Couldn't save that. Check your connection and try again.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .confirmationDialog("Stop daily practice?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop daily practice", role: .destructive) { Task { await save(false) } }
        } message: {
            Text("The 3 practice cases leave Today. You can start again any time.")
        }
    }

    private func optIn() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await save(true) }
    }

    private func save(_ on: Bool) async {
        saving = true
        failed = false
        failed = !(await store.setTraining(on))
        saving = false
    }

    private static func lowerFirst(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.lowercased() + s.dropFirst()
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
                if locked {
                    Text("\(min(trait.sample, trait.needs))/\(trait.needs)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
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
            if locked {
                Text(trait.read)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(trait.read)
                    .font(.subheadline)
                Text(trait.how)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
                    Text("Trains your \((rx.fingerprint.growth?.label ?? plan.name).lowercased()), the habit with the most room to grow.")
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
                Text("\(min(use.comebacks, RoundsRx.freeComebacks))/\(RoundsRx.freeComebacks) goals hit")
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
                Text(met ? "Goal hit. That habit just got stronger." : "Goal missed this time.")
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
