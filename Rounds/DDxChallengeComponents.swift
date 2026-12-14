//
//  DDxChallengeComponents.swift
//  Rounds
//
//  The building blocks of the Differential Challenge screens: card style,
//  icon tiles, selectable diagnosis rows, result groups and the verdict
//  card. Styled to match Rapid Fire. No game rules live here; they are all
//  in DDxChallengeGame.swift.
//

import SwiftUI

// MARK: - Style

/// Differential Challenge's identity: the teal-to-green tile from Game Modes.
enum DDxChallengeStyle {
    static let tint = Color.teal
    static let gradient = LinearGradient(colors: [.teal, .green], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.40)
    static let symbol = "list.bullet.rectangle.portrait.fill"
}

private struct DDxChallengeCardModifier: ViewModifier {
    var padding: CGFloat
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
    }
}

extension View {
    /// The frosted rounded card used throughout Differential Challenge.
    func ddxChallengeCard(padding: CGFloat = 16) -> some View {
        modifier(DDxChallengeCardModifier(padding: padding))
    }
}

/// A small caps section label ("FINDINGS", "SCORING").
struct DDxChallengeSectionLabel: View {
    let text: String
    var tint: Color = .secondary

    init(_ text: String, tint: Color = .secondary) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(.caption, design: .rounded).weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(tint)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A rounded square holding an SF Symbol in a soft tint.
struct DDxChallengeIconTile: View {
    let symbol: String
    let tint: Color
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(tint.opacity(0.15))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(tint))
            .accessibilityHidden(true)
    }
}

/// The app-icon-style gradient tile.
struct DDxChallengeGradientTile: View {
    let symbol: String
    var colors: [Color] = [.teal, .green]
    var size: CGFloat = 64

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .shadow(color: (colors.last ?? .green).opacity(0.3), radius: size * 0.18, y: size * 0.09)
            .accessibilityHidden(true)
    }
}

/// Red "CAN'T MISS" pill.
struct DDxChallengeCantMissTag: View {
    var body: some View {
        Text("CAN’T MISS")
            .font(.system(.caption2, design: .rounded).weight(.bold))
            .tracking(0.4)
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(DDxChallengeStyle.coral))
            .accessibilityLabel("Can't miss")
    }
}

/// A compact number-over-label tile.
struct DDxChallengeStatTile: View {
    let value: String
    let label: String
    var tint: Color = .primary

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.06), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Case

/// One of the patient's findings.
struct DDxChallengeFindingRow: View {
    let text: String
    @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 8

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Circle()
                .fill(DDxChallengeStyle.gradient)
                .frame(width: dot, height: dot)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + dot * 0.6 }
                .accessibilityHidden(true)
            Text(text)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(DDxChallengeStyle.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(DDxChallengeStyle.tint.opacity(0.12), lineWidth: 1))
    }
}

// MARK: - Picking

/// A diagnosis the player can add to or remove from their differential.
struct DDxChallengeOptionRow: View {
    let name: String
    let picked: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var check: CGFloat = 26

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 16, style: .continuous) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .strokeBorder(Color.primary.opacity(picked ? 0 : 0.22), lineWidth: 1.5)
                    if picked {
                        Circle().fill(DDxChallengeStyle.gradient)
                            .transition(.scale.combined(with: .opacity))
                        Image(systemName: "checkmark")
                            .font(.system(size: check * 0.48, weight: .heavy))
                            .foregroundStyle(.white)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: check, height: check)
                .accessibilityHidden(true)

                Text(name)
                    .font(.system(.body, design: .rounded).weight(picked ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(DDxChallengeStyle.tint.opacity(picked ? 0.12 : 0))
                }
            }
            .overlay(
                shape.stroke(picked ? AnyShapeStyle(DDxChallengeStyle.gradient) : AnyShapeStyle(Color.primary.opacity(0.06)),
                             lineWidth: picked ? 1.5 : 1)
            )
            .contentShape(shape)
        }
        .buttonStyle(PressableButtonStyle())
        .animation(.spring(duration: 0.25), value: picked)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityHint(picked ? "Removes it from your differential" : "Adds it to your differential")
    }
}

// MARK: - Results

/// How the round went overall.
enum DDxChallengeTier: Equatable {
    case perfect, safe, unsafe

    init(_ r: DDxChallengeGame.Result) {
        if !r.safe { self = .unsafe }
        else if r.over.isEmpty && r.missed.isEmpty { self = .perfect }
        else { self = .safe }
    }

    var title: String {
        switch self {
        case .perfect: return "Perfect differential"
        case .safe: return "Safe differential"
        case .unsafe: return "Missed a can’t-miss"
        }
    }

    var subtitle: String {
        switch self {
        case .perfect: return "Everything that belongs, nothing extra."
        case .safe: return "You caught every can’t-miss diagnosis."
        case .unsafe: return "Always rule out the dangerous causes first."
        }
    }

    var symbol: String {
        switch self {
        case .perfect: return "target"
        case .safe: return "checkmark.shield.fill"
        case .unsafe: return "exclamationmark.triangle.fill"
        }
    }

    var colors: [Color] {
        switch self {
        case .perfect: return [.teal, .green]
        case .safe: return [.green, .mint]
        case .unsafe: return [DDxChallengeStyle.coral, .orange]
        }
    }

    var tint: Color {
        switch self {
        case .perfect: return .teal
        case .safe: return .green
        case .unsafe: return DDxChallengeStyle.coral
        }
    }
}

/// Where one diagnosis landed after submitting.
enum DDxChallengeOutcome: CaseIterable {
    case cantMissMissed, missed, correct, extra, leftOff

    init(_ id: String, result r: DDxChallengeGame.Result) {
        if r.missedCantMiss.contains(id) { self = .cantMissMissed }
        else if r.missed.contains(id) { self = .missed }
        else if r.correct.contains(id) { self = .correct }
        else if r.over.contains(id) { self = .extra }
        else { self = .leftOff }
    }

    var title: String {
        switch self {
        case .cantMissMissed: return "Can’t-miss you left off"
        case .missed: return "Missed"
        case .correct: return "Correct"
        case .extra: return "Extra picks"
        case .leftOff: return "Correctly left off"
        }
    }

    var explainer: String {
        switch self {
        case .cantMissMissed: return "Dangerous causes these findings call for. Missing one scores the case 0."
        case .missed: return "These belonged on your differential too."
        case .correct: return "On your differential, and they belonged there."
        case .extra: return "These don’t fit the findings. Each costs 3 points."
        case .leftOff: return "Didn’t belong, and you didn’t pick them."
        }
    }

    var symbol: String {
        switch self {
        case .cantMissMissed: return "exclamationmark.triangle.fill"
        case .missed: return "xmark.circle.fill"
        case .correct: return "checkmark.circle.fill"
        case .extra: return "minus.circle.fill"
        case .leftOff: return "circle.dashed"
        }
    }

    var tint: Color {
        switch self {
        case .cantMissMissed: return DDxChallengeStyle.coral
        case .missed: return .orange
        case .correct: return .green
        case .extra: return .indigo
        case .leftOff: return .secondary
        }
    }

    /// Spoken status for VoiceOver.
    var spoken: String {
        switch self {
        case .cantMissMissed: return "Missed, can't miss"
        case .missed: return "Missed"
        case .correct: return "Correct"
        case .extra: return "Extra pick"
        case .leftOff: return "Correctly left off"
        }
    }

    /// The points this diagnosis moved, shown when the round counted.
    var points: String? {
        switch self {
        case .correct: return "+10"
        case .extra: return "−3"
        default: return nil
        }
    }
}

/// One diagnosis in the results, with its teaching note.
struct DDxChallengeResultRow: View {
    let diagnosis: DDxDiagnosis
    let outcome: DDxChallengeOutcome
    let showPoints: Bool
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 22

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: outcome.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(outcome.tint)
                .frame(width: iconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(diagnosis.name)
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .foregroundStyle(outcome == .leftOff ? Color.secondary : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if diagnosis.isCantMiss { DDxChallengeCantMissTag() }
                }
                if let note = diagnosis.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 4)

            if showPoints, let points = outcome.points {
                Text(points)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundStyle(outcome.tint)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityValue(outcome.spoken)
    }
}

/// A titled group of results (correct, missed, extra...).
struct DDxChallengeResultGroup: View {
    let outcome: DDxChallengeOutcome
    let items: [DDxDiagnosis]
    let showPoints: Bool
    var collapsible = false

    @State private var open = false

    private var isOpen: Bool { !collapsible || open }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, dx in
                        DDxChallengeResultRow(diagnosis: dx, outcome: outcome, showPoints: showPoints)
                        if i < items.count - 1 { Divider().padding(.leading, 34) }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .ddxChallengeCard()
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(outcome == .leftOff ? Color.clear : outcome.tint.opacity(0.3), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var header: some View {
        if collapsible {
            Button {
                withAnimation(.spring(duration: 0.3)) { open.toggle() }
            } label: {
                headerContent(chevron: true).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Hides these diagnoses" : "Shows these diagnoses")
        } else {
            headerContent(chevron: false)
        }
    }

    private func headerContent(chevron: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: outcome.symbol)
                    .foregroundStyle(outcome.tint)
                    .accessibilityHidden(true)
                Text(outcome.title)
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(.primary)
                Text("\(items.count)")
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(outcome.tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(outcome.tint.opacity(0.14)))
                Spacer(minLength: 4)
                if chevron {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .accessibilityHidden(true)
                }
            }
            if isOpen {
                Text(outcome.explainer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The verdict at the top of a scored round: tier, points and a breakdown.
struct DDxChallengeVerdictCard: View {
    let result: DDxChallengeGame.Result
    let expectedCount: Int
    let total: Int

    private var tier: DDxChallengeTier { DDxChallengeTier(result) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                DDxChallengeGradientTile(symbol: tier.symbol, colors: tier.colors, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tier.title)
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .foregroundStyle(.primary)
                    Text(tier.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("+\(result.roundScore)")
                        .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                        .foregroundStyle(result.roundScore > 0 ? AnyShapeStyle(DDxChallengeStyle.gradient) : AnyShapeStyle(Color.secondary))
                        .monospacedDigit()
                    Text("this case")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(result.roundScore) points this case")
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(total.formatted())
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .monospacedDigit()
                    Text("total points")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(total) total points")
            }

            Text(breakdown)
                .font(.system(.footnote, design: .rounded))
                .foregroundStyle(result.safe ? Color.secondary : DDxChallengeStyle.coral)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                DDxChallengeStatTile(value: "\(result.correct.count)/\(expectedCount)", label: "Correct", tint: .green)
                DDxChallengeStatTile(value: "\(result.missed.count)", label: "Missed",
                                     tint: result.missedCantMiss.isEmpty ? (result.missed.isEmpty ? .primary : .orange) : DDxChallengeStyle.coral)
                DDxChallengeStatTile(value: "\(result.over.count)", label: "Extra", tint: result.over.isEmpty ? .primary : .indigo)
            }
        }
        .ddxChallengeCard(padding: 20)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(tier.tint.opacity(0.4), lineWidth: 1.5)
        )
    }

    /// The arithmetic behind the round score, in words.
    private var breakdown: String {
        let c = result.correct.count, o = result.over.count
        if !result.safe {
            let n = result.missedCantMiss.count
            return "You left off \(n) can’t-miss \(n == 1 ? "diagnosis" : "diagnoses"), so this case scores 0."
        }
        var line = "\(c) correct × 10"
        if o > 0 { line += " − \(o) extra × 3" }
        let raw = c * 10 - o * 3
        line += " = \(result.roundScore)"
        if raw < 0 { line += " (never below 0)" }
        return line
    }
}
