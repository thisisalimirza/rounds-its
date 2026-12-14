//
//  IllnessScriptBuildingView.swift
//  Rounds
//
//  What a player sees while a first-time illness script is put together.
//  These can take half a minute, and a lone spinner read as "stuck": players
//  closed the sheet thinking it had failed. This screen shows the script's own
//  sections filling in one by one, a progress bar that keeps moving but never
//  claims to be finished, and messages that change with the wait. It says
//  nothing about how the script is made.
//

import SwiftUI

struct IllnessScriptBuildingView: View {
    let condition: String

    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The real script's sections, in order, with the same icons and colours.
    private static let steps: [(title: String, icon: String, tint: Color)] = [
        ("Snapshot", "text.alignleft", .indigo),
        ("Predisposing factors", "person.2.fill", .blue),
        ("Pathophysiology", "waveform.path.ecg", .purple),
        ("Clinical presentation", "stethoscope", .teal),
        ("Diagnostics", "magnifyingglass", .orange),
        ("Management", "pills.fill", .green),
        ("Differential pivot points", "arrow.triangle.branch", .pink),
    ]
    private static let secondsPerStep = 4.0

    var body: some View {
        TimelineView(.periodic(from: start, by: 0.25)) { context in
            let t = max(0, context.date.timeIntervalSince(start))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(t)
                    checklist(t)
                    if t > 30 { closeNote.transition(.opacity) }
                }
                .padding(20)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: activeStep(t))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: message(t))
            }
        }
        .onAppear { start = Date() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preparing the illness script for \(condition). This can take up to a minute.")
    }

    // MARK: Header

    private func header(_ t: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preparing your script")
                .font(.system(.title3, design: .rounded).weight(.bold))
            Text(message(t))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .id(message(t))
                .transition(.opacity)
            ProgressBar(value: progress(t))
                .frame(height: 6)
                .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Changes with the wait, so a long one never looks frozen.
    private func message(_ t: TimeInterval) -> String {
        switch t {
        case ..<7: return "Pulling together the high-yield essentials for \(condition)."
        case ..<16: return "Working through the mechanism, the workup and the treatment."
        case ..<30: return "Detailed topics take a little longer. Nearly there."
        default: return "Still going: this one is a big topic. It's saved once it's ready, so it opens instantly next time."
        }
    }

    /// Eases toward 95% and slows as it goes; the real script replaces this
    /// screen as soon as it arrives.
    private func progress(_ t: TimeInterval) -> Double {
        0.06 + 0.89 * (1 - exp(-t / 16))
    }

    // MARK: Checklist

    private func activeStep(_ t: TimeInterval) -> Int {
        min(Int(t / Self.secondsPerStep), Self.steps.count - 1)
    }

    private func checklist(_ t: TimeInterval) -> some View {
        let active = activeStep(t)
        return VStack(spacing: 0) {
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                HStack(spacing: 12) {
                    Image(systemName: step.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(index <= active ? step.tint : Color.secondary.opacity(0.5))
                        .frame(width: 30, height: 30)
                        .background((index <= active ? step.tint : Color.secondary).opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text(step.title)
                        .font(.subheadline.weight(index == active ? .semibold : .regular))
                        .foregroundStyle(index <= active ? .primary : .secondary)
                    Spacer()
                    status(index: index, active: active, tint: step.tint)
                }
                .padding(.vertical, 9)
                if index < Self.steps.count - 1 {
                    Divider().padding(.leading, 42)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func status(index: Int, active: Int, tint: Color) -> some View {
        if index < active {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(tint)
                .transition(.scale.combined(with: .opacity))
        } else if index == active {
            ProgressView().controlSize(.small)
        } else {
            Circle()
                .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1.5)
                .frame(width: 18, height: 18)
        }
    }

    private var closeNote: some View {
        Label("You can close this. The script keeps building and will be waiting for you.",
              systemImage: "checkmark.shield")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

private struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, geo.size.width * value))
                    .animation(.linear(duration: 0.25), value: value)
            }
        }
    }
}

#Preview {
    NavigationStack {
        IllnessScriptBuildingView(condition: "Pancreatic Cancer")
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Pancreatic Cancer")
            .navigationBarTitleDisplayMode(.inline)
    }
}
