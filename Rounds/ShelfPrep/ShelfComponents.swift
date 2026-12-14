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

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 5)
            Circle()
                .trim(from: 0, to: CGFloat(percent) / 100)
                .stroke(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(text).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
        }
        .frame(width: 46, height: 46)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Mode").font(.system(.subheadline, design: .rounded).weight(.bold))
                HStack(spacing: 8) {
                    ShelfChip(title: "Tutor", icon: "book", on: mode == "tutor") { mode = "tutor" }
                    ShelfChip(title: "Timed", icon: "timer", on: mode == "timed") { mode = "timed" }
                }
                Text(mode == "tutor" ? "See the answer and explanation after each item." : "\(ShelfCatalog.secondsPerItem) seconds per item, answers revealed at the end.")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
