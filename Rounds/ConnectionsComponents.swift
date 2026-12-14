//
//  ConnectionsComponents.swift
//  Rounds
//
//  Building blocks for the Case Connections screens: the 4×4 tile grid,
//  tiles, solved-concept bars, mistake dots and the specialty cards. Drawing
//  only; the rules live in ConnectionsGame.swift.
//

import SwiftUI
import UIKit

// MARK: - Shared style

/// The mode's identity gradient, the same blue → purple as its Game Modes card.
let connectionsGradient = LinearGradient(colors: [.blue, .purple],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)

private struct ConnectionsCardModifier: ViewModifier {
    var padding: CGFloat = 16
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
    /// The frosted card used across the Connections screens.
    func connectionsCard(padding: CGFloat = 16) -> some View {
        modifier(ConnectionsCardModifier(padding: padding))
    }
}

/// A rounded square holding an SF Symbol, like the Game Modes cards.
struct ConnectionsIconTile: View {
    let symbol: String
    let tint: Color
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 40

    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(tint.opacity(0.15))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(tint))
            .accessibilityHidden(true)
    }
}

/// The app-icon-style gradient tile with the 2×2 grid glyph.
struct ConnectionsHeroTile: View {
    var symbol = "square.grid.2x2.fill"
    var colors: [Color] = [.blue, .purple]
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
            .shadow(color: (colors.last ?? .purple).opacity(0.3), radius: 12, y: 6)
            .accessibilityHidden(true)
    }
}

/// A small uppercase section label.
struct ConnectionsEyebrow: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text.uppercased())
            .font(.system(.caption, design: .rounded).weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(tint)
    }
}

// MARK: - Specialty look

/// Display name, symbol and tint for a specialty key (the lowercase names
/// the content uses, e.g. "internal medicine", "obgyn").
struct ConnectionsSpecialtyStyle {
    let name: String
    let symbol: String
    let tint: Color

    init(_ key: String) {
        switch key.lowercased() {
        case "emergency medicine":
            name = "Emergency Medicine"; symbol = "waveform.path.ecg"; tint = .red
        case "family medicine":
            name = "Family Medicine"; symbol = "house.fill"; tint = .green
        case "internal medicine":
            name = "Internal Medicine"; symbol = "stethoscope"; tint = .blue
        case "neurology":
            name = "Neurology"; symbol = "brain.head.profile"; tint = .purple
        case "obgyn", "ob/gyn", "ob-gyn":
            name = "OB/GYN"; symbol = "figure.and.child.holdinghands"; tint = .pink
        case "pediatrics":
            name = "Pediatrics"; symbol = "teddybear.fill"; tint = .orange
        case "psychiatry":
            name = "Psychiatry"; symbol = "brain"; tint = .indigo
        case "surgery":
            name = "Surgery"; symbol = "bandage.fill"; tint = .teal
        default:
            name = key.capitalized; symbol = "square.grid.2x2.fill"; tint = .blue
        }
    }
}

/// A selectable specialty card for the Ready screen.
struct ConnectionsSpecialtyCard: View {
    let specialty: String
    let conceptCount: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let style = ConnectionsSpecialtyStyle(specialty)
        Button(action: action) {
            HStack(spacing: 12) {
                ConnectionsIconTile(symbol: style.symbol, tint: isSelected ? .white : style.tint)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(isSelected ? AnyShapeStyle(connectionsGradient) : AnyShapeStyle(Color.clear))
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.name)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(conceptCount) concepts")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isSelected ? AnyShapeStyle(Color.purple.opacity(0.10)) : AnyShapeStyle(.ultraThinMaterial))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(isSelected ? AnyShapeStyle(connectionsGradient) : AnyShapeStyle(Color.primary.opacity(0.07)),
                                  lineWidth: isSelected ? 2 : 1)
            )
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.purple)
                        .padding(8)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .animation(.spring(duration: 0.28), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(style.name), \(conceptCount) concepts")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Grid

/// A fixed-column grid. Unlike LazyVGrid, tiles glide to their new spots when
/// the board shuffles or a solved row leaves.
struct ConnectionsGridLayout: Layout {
    var columns: Int = 4
    var spacing: CGFloat = 8
    var rowHeight: CGFloat = 76

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let rows = (subviews.count + columns - 1) / max(columns, 1)
        let height = rows == 0 ? 0 : CGFloat(rows) * rowHeight + CGFloat(rows - 1) * spacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cols = max(columns, 1)
        let colWidth = max(0, (bounds.width - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        for (i, sub) in subviews.enumerated() {
            let row = i / cols, col = i % cols
            sub.place(
                at: CGPoint(x: bounds.minX + CGFloat(col) * (colWidth + spacing),
                            y: bounds.minY + CGFloat(row) * (rowHeight + spacing)),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: colWidth, height: rowHeight)
            )
        }
    }
}

// MARK: - Tile

/// Presses in under the finger, a touch deeper than PressableButtonStyle.
struct ConnectionsTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct ConnectionsTile: View {
    let text: String
    let isSelected: Bool
    /// Seconds to wait before this tile hops on submit (tiles hop in turn).
    let hopDelay: Double
    let hopTrigger: Int
    let shakeTrigger: Int
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    /// SwiftUI breaks a word that's wider than the tile ("Carba-mazepine")
    /// before it shrinks the text. So measure instead: ViewThatFits takes the
    /// first size whose longest word fits on one line. The full label has no
    /// ideal width of its own, so only that word decides.
    private var longestWord: String {
        text.components(separatedBy: " ").max(by: { $0.count < $1.count }) ?? text
    }

    private func label(_ font: Font, measured: Bool) -> some View {
        ZStack {
            if measured {
                Text(longestWord).font(font).fixedSize().hidden()
            }
            Text(text)
                .font(font)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .minimumScaleFactor(measured ? 1 : 0.6)
                .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity)
        }
    }

    var body: some View {
        let hop: CGFloat = isSelected ? -12 : 0
        let shake: CGFloat = isSelected ? 9 : 0
        let delay = max(hopDelay, 0.001)

        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                label(.system(.footnote, design: .rounded).weight(.bold), measured: true)
                label(.system(.caption, design: .rounded).weight(.bold), measured: true)
                label(.system(.caption2, design: .rounded).weight(.bold), measured: true)
                label(.system(size: 9, weight: .bold, design: .rounded), measured: false)
            }
                .padding(.horizontal, 5)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isSelected
                              ? AnyShapeStyle(connectionsGradient)
                              : AnyShapeStyle(Color(.secondarySystemGroupedBackground).opacity(scheme == .dark ? 0.9 : 0.92)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isSelected ? 0 : 0.07), lineWidth: 1)
                )
                .shadow(color: isSelected ? Color.purple.opacity(0.35) : Color.black.opacity(scheme == .dark ? 0.25 : 0.06),
                        radius: isSelected ? 8 : 3, y: isSelected ? 4 : 2)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(ConnectionsTileButtonStyle())
        .scaleEffect(isSelected ? 0.95 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.62), value: isSelected)
        // Submit: the four picks hop one after another.
        .keyframeAnimator(initialValue: CGFloat(0), trigger: hopTrigger) { content, y in
            content.offset(y: y)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(0, duration: delay)
                CubicKeyframe(hop, duration: 0.12)
                SpringKeyframe(0, duration: 0.24, spring: .bouncy)
            }
        }
        // Wrong guess: the picks shake.
        .keyframeAnimator(initialValue: CGFloat(0), trigger: shakeTrigger) { content, x in
            content.offset(x: x)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(shake, duration: 0.06)
                LinearKeyframe(-shake, duration: 0.08)
                LinearKeyframe(shake * 0.7, duration: 0.08)
                LinearKeyframe(-shake * 0.45, duration: 0.07)
                SpringKeyframe(0, duration: 0.18)
            }
        }
        .accessibilityLabel(text)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Concept bar

/// A solved (or revealed) group: its colour, the concept and its four terms.
struct ConnectionsConceptBar: View {
    enum Badge { case none, found, missed }

    let concept: String
    let elements: [String]
    let color: Color
    var badge: Badge = .none

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                switch badge {
                case .found:
                    Image(systemName: "checkmark.circle.fill").accessibilityLabel("Found")
                case .missed:
                    Image(systemName: "eye.fill").accessibilityLabel("Revealed")
                case .none:
                    EmptyView()
                }
                Text(concept)
                    .font(.system(.subheadline, design: .rounded).weight(.heavy))
                    .multilineTextAlignment(.center)
            }
            Text(elements.joined(separator: " · "))
                .font(.system(.caption, design: .rounded).weight(.medium))
                .multilineTextAlignment(.center)
                .opacity(0.8)
        }
        .foregroundStyle(Color.black.opacity(0.82))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 64)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(color)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(0.18), Color.black.opacity(0.06)],
                                             startPoint: .top, endPoint: .bottom))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: color.opacity(0.4), radius: 8, y: 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Mistake dots

/// One dot per mistake left; spent dots hollow out.
struct ConnectionsMistakeDots: View {
    let remaining: Int
    let total: Int
    @ScaledMetric(relativeTo: .caption) private var dot: CGFloat = 11

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { i in
                let alive = i < remaining
                Circle()
                    .fill(alive ? AnyShapeStyle(connectionsGradient) : AnyShapeStyle(Color.primary.opacity(0.12)))
                    .frame(width: dot, height: dot)
                    .scaleEffect(alive ? 1 : 0.7)
                    .animation(.spring(response: 0.35, dampingFraction: 0.5), value: alive)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(remaining) of \(total) mistakes left")
    }
}

// MARK: - Toast

/// A floating pill for "One away…" and friends.
struct ConnectionsToast: Equatable {
    let text: String
    let symbol: String
    let tint: Color
}

struct ConnectionsToastView: View {
    let toast: ConnectionsToast

    var body: some View {
        Label(toast.text, systemImage: toast.symbol)
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .foregroundStyle(toast.tint)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(toast.tint.opacity(0.25), lineWidth: 1))
            .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
            .accessibilityAddTraits(.isStaticText)
    }
}

// MARK: - Stat tile

struct ConnectionsStatTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.06), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Secondary button

/// The frosted companion to GatePrimaryButton.
struct ConnectionsSecondaryButton: View {
    let title: String
    var symbol: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(.headline, design: .rounded).weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .foregroundStyle(.primary)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }
}
