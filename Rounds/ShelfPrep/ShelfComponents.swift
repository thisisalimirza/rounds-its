//
//  ShelfComponents.swift
//  Rounds
//
//  Pieces shared by the Shelf Prep and Step 1 Prep landing pages.
//

import SwiftUI
import UIKit

struct ShelfRing: View {
    let percent: Int
    let text: String
    var size: CGFloat = 46

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: size / 9)
            Circle()
                .trim(from: 0, to: CGFloat(percent) / 100)
                .stroke(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: size / 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(text).font(.system(size: size * 0.24, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                .minimumScaleFactor(0.7).lineLimit(1).padding(.horizontal, 2)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ShelfAreaCard: View {
    let ring: String
    let title: String
    let progress: ShelfProgress
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: { UISelectionFeedbackGenerator().selectionChanged(); action() }) {
            HStack(spacing: 10) {
                ShelfRing(percent: progress.usedPercent, text: ring)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("\(progress.used)/\(progress.total) used")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(progress.attempts > 0 ? "\(progress.correctPercent)% correct" : "Not started")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(Color.clear), lineWidth: 2.5)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("\(title), \(progress.used) of \(progress.total) used\(progress.attempts > 0 ? ", \(progress.correctPercent) percent correct" : "")")
    }
}

struct ShelfChip: View {
    let title: String
    var icon: String? = nil
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .foregroundStyle(on ? .white : .primary)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Capsule().fill(on ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(Color(.tertiarySystemFill))))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ShelfCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }
}

/// Mode, filters and size: the same three controls on both landing pages.
struct ShelfBlockOptions: View {
    @Binding var mode: String
    @Binding var filters: ShelfFilters
    @Binding var count: Int
    let progress: ShelfProgress
    let cap: Int
    var showMode = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if showMode { modePicker }
            filtersAndSize
        }
    }

    private var modePicker: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("Mode").font(.system(.subheadline, design: .rounded).weight(.bold))
                HStack(spacing: 8) {
                    ShelfChip(title: "Tutor", icon: "book", on: mode == "tutor") { mode = "tutor" }
                    ShelfChip(title: "Timed", icon: "timer", on: mode == "timed") { mode = "timed" }
                }
                Text(mode == "tutor" ? "See the answer and explanation after each item." : "\(ShelfCatalog.secondsPerItem) seconds per item, answers revealed at the end.")
                    .font(.caption).foregroundStyle(.secondary)
            }
    }

    private var filtersAndSize: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Questions from").font(.system(.subheadline, design: .rounded).weight(.bold))
                HStack(spacing: 8) {
                    ShelfChip(title: "Unused \(progress.total - progress.used)", on: filters.unused) { filters.unused.toggle() }
                    ShelfChip(title: "Incorrect \(progress.incorrect)", on: filters.incorrect) { filters.incorrect.toggle() }
                    ShelfChip(title: "Marked \(progress.marked)", on: filters.marked) { filters.marked.toggle() }
                }
                Text("None selected draws from all \(progress.total).").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Number of questions").font(.system(.subheadline, design: .rounded).weight(.bold))
                    Spacer()
                    Text("\(min(count, cap))").font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                }
                if cap > 1 {
                    Slider(value: Binding(get: { Double(min(count, cap)) }, set: { count = Int($0.rounded()) }),
                           in: 1...Double(cap), step: 1)
                        .tint(.purple)
                        .accessibilityValue("\(min(count, cap)) questions")
                }
                Label(mode == "timed"
                      ? "\(Int((Double(min(count, cap) * ShelfCatalog.secondsPerItem) / 60).rounded(.up))) minute block · up to \(cap) available"
                      : "Untimed, the clock counts up · up to \(cap) available",
                      systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ShelfErrorBanner: View {
    let text: String
    let upgrade: Bool
    let onUpgrade: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Color(red: 0.70, green: 0.24, blue: 0.24))
            if upgrade {
                Button("See Rounds Pro", action: onUpgrade)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.red.opacity(0.08)))
    }
}

struct ShelfPastBlockRow: View {
    let title: String
    let block: ShelfBlockSummary

    var body: some View {
        let done = block.status == "completed"
        let size = block.question_ids.count
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(done ? Color.green.opacity(0.14) : Color.orange.opacity(0.16))
                    .frame(width: 44, height: 44)
                if done {
                    Text("\(ShelfRules.pct(block.correct_count ?? 0, size))%")
                        .font(.system(.caption, design: .rounded).weight(.bold)).foregroundStyle(.green)
                } else {
                    Image(systemName: "arrow.counterclockwise").font(.subheadline.weight(.bold)).foregroundStyle(.orange)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(title) · \(size) items").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail(done: done, size: size)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text(done ? "Review" : "Resume")
                .font(.system(.caption, design: .rounded).weight(.bold))
                .foregroundStyle(.purple)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func detail(done: Bool, size: Int) -> String {
        let date = (Shelf.date(block.created_at) ?? Date()).formatted(date: .abbreviated, time: .omitted)
        let mode = block.mode == "tutor" ? "Tutor" : "Timed"
        let state = done ? "\(block.correct_count ?? 0)/\(size) correct"
            : block.status == "suspended" ? "Suspended at item \(block.current_index + 1)" : "In progress, item \(block.current_index + 1)"
        return "\(date) · \(mode) · \(state)"
    }
}

struct ShelfStatHeader: View {
    let used: Int
    let total: Int
    let attempts: Int
    let correct: Int

    var body: some View {
        HStack(spacing: 12) {
            stat("Questions used", "\(used)", "/\(total)")
            stat("Overall correct", attempts > 0 ? "\(ShelfRules.pct(correct, attempts))%" : "—", "")
        }
    }

    private func stat(_ k: String, _ v: String, _ suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(v).font(.system(.title2, design: .rounded).weight(.bold)).monospacedDigit()
                Text(suffix).font(.system(.subheadline, design: .rounded)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .accessibilityElement(children: .combine)
    }
}

/// Pinned bottom action with the material backdrop used across the app.
struct ShelfPinnedBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 8) { content }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 20, style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.08), radius: 8, y: -2)
                    .ignoresSafeArea(edges: .bottom)
            )
    }
}

// MARK: - Question Banks landing pieces

struct ShelfSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(.headline, design: .rounded)).accessibilityAddTraits(.isHeader)
    }
}

/// A compact clerkship / discipline picker tile: ring and name only.
/// The numbers behind it live on the progress screen.
struct ShelfAreaTile: View {
    let ring: String
    let title: String
    let progress: ShelfProgress
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: { UISelectionFeedbackGenerator().selectionChanged(); action() }) {
            HStack(spacing: 10) {
                ShelfRing(percent: progress.usedPercent, text: ring, size: 34)
                Text(title)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(selected ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(Color.clear), lineWidth: 2.5)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(title)
        .accessibilityValue("\(progress.used) of \(progress.total) used")
    }
}

/// "Continue where you left off": the newest unfinished block, if any.
struct ShelfResumeCard: View {
    let title: String
    let block: ShelfBlockSummary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Continue your block").font(.system(.headline, design: .rounded)).foregroundStyle(.primary)
                    Text("\(title) · item \(block.current_index + 1) of \(block.question_ids.count) · \(block.mode == "tutor" ? "Tutor" : "Timed")")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// The next block in one card: which area, tutor or timed, and a one-line
/// summary of the rest that opens the full options.
struct ShelfSetupCard: View {
    let title: String
    let blurb: String
    @Binding var mode: String
    let summary: String
    let freeNote: String?
    let error: (text: String, upgrade: Bool)?
    let upgrade: () -> Void
    let openOptions: () -> Void

    var body: some View {
        ShelfCard {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(.title3, design: .rounded).weight(.bold))
                Text(blurb).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Picker("Mode", selection: $mode) {
                Text("Tutor").tag("tutor")
                Text("Timed").tag("timed")
            }
            .pickerStyle(.segmented)
            Button(action: openOptions) {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(.purple)
                    Text(summary).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("Change").font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(.purple)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Block options: \(summary)")
            if let freeNote {
                Label(freeNote, systemImage: "graduationcap.fill").font(.caption).foregroundStyle(.secondary)
            }
            if let error { ShelfErrorBanner(text: error.text, upgrade: error.upgrade, onUpgrade: upgrade) }
        }
    }

    static func summary(n: Int, filters: ShelfFilters) -> String {
        var from: [String] = []
        if filters.unused { from.append("Unused") }
        if filters.incorrect { from.append("Incorrect") }
        if filters.marked { from.append("Marked") }
        return "\(n) question\(n == 1 ? "" : "s") · " + (from.isEmpty ? "All questions" : from.joined(separator: " + "))
    }
}

struct ShelfLinkLabel: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(.primary)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .contentShape(Rectangle())
    }

    static func progressLine(_ p: ShelfProgress, blocks: Int) -> String {
        var parts = ["\(p.used) of \(p.total) used"]
        if p.attempts > 0 { parts.append("\(p.correctPercent)% correct") }
        if blocks > 0 { parts.append("\(blocks) block\(blocks == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

struct ShelfLinkRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { ShelfLinkLabel(icon: icon, tint: tint, title: title, subtitle: subtitle) }
            .buttonStyle(PressableButtonStyle())
    }
}

/// A sheet with a title and Done, for options one tap deeper.
struct ShelfOptionsSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) { content }
                    .padding(20)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct ShelfPastBlocks: View {
    let blocks: [ShelfBlockSummary]
    let empty: String
    let open: (String) -> Void
    let title: (ShelfBlockSummary) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ShelfSectionTitle("Past blocks")
            ShelfCard {
                if blocks.isEmpty {
                    Text(empty).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { i, b in
                        Button { open(b.id) } label: { ShelfPastBlockRow(title: title(b), block: b) }
                            .buttonStyle(.plain)
                        if i < blocks.count - 1 { Divider() }
                    }
                }
            }
        }
    }
}
