//
//  RoadmapTimeline.swift
//  Rounds
//
//  The "What's coming" timeline on the More tab: what has shipped (by
//  release), a "Now" marker, then what is next. The list is content, not
//  code:
//
//    1. `app_config.roadmap_timeline` (jsonb), when the row exists and
//       decodes. `ServerConfig` already reads and caches every app_config
//       row, so the owner can edit the roadmap without an App Store update.
//    2. `Content/roadmap.json`, bundled, otherwise.
//
//  Both have the same shape (`RoadmapDocument`). A server copy with a newer
//  `schema` than this build understands is ignored in favour of the bundle.
//

import SwiftUI
import UIKit

// MARK: - Content

struct RoadmapDocument: Codable, Equatable {
    var schema: Int
    /// `YYYY-MM-DD`. A change shows the "Updated" badge on the More tab again.
    var updated: String
    /// Label beside the "Now" marker, like "Dec 2026".
    var now: String?
    var shipped: [RoadmapRelease]
    var next: [RoadmapUpcoming]

    var shippedCount: Int { shipped.reduce(0) { $0 + $1.items.count } }
    var keptPromises: Int { shipped.reduce(0) { $0 + $1.items.filter(\.wasOnRoadmap).count } }
}

struct RoadmapRelease: Codable, Equatable, Identifiable {
    /// "1.6", or "Web" for a web-only release.
    var release: String
    var date: String
    /// "iphone" or "web".
    var platform: String
    var items: [RoadmapItem]

    var id: String { "\(release)·\(date)" }
    var isWeb: Bool { platform == "web" }
}

struct RoadmapItem: Codable, Equatable {
    var title: String
    var detail: String
    var symbol: String
    /// It was listed on an earlier version of this roadmap.
    var fromRoadmap: Bool?

    var wasOnRoadmap: Bool { fromRoadmap ?? false }
}

struct RoadmapUpcoming: Codable, Equatable {
    var title: String
    var detail: String
    var symbol: String
    /// "building" or "exploring". Never a date.
    var status: String
    var fromRoadmap: Bool?

    var isBuilding: Bool { status == "building" }
    var wasOnRoadmap: Bool { fromRoadmap ?? false }
}

enum RoadmapContent {
    /// The app_config key that overrides the bundled list.
    static let configKey = "roadmap_timeline"
    static let supportedSchema = 1
    /// The `updated` value the player last opened. Drives the card's badge.
    static let seenKey = "roadmap.seenUpdated"

    enum Source: String { case server, bundled }

    @MainActor
    static func current() -> (document: RoadmapDocument, source: Source) {
        if let server = fromServer() { return (server, .server) }
        return (bundled, .bundled)
    }

    @MainActor
    private static func fromServer() -> RoadmapDocument? {
        guard let value = ServerConfig.shared.values[configKey],
              let data = try? JSONEncoder().encode(value),
              let doc = try? JSONDecoder().decode(RoadmapDocument.self, from: data),
              doc.schema <= supportedSchema,
              !doc.shipped.isEmpty
        else { return nil }
        return doc
    }

    static var bundled: RoadmapDocument {
        if let url = Bundle.main.url(forResource: "roadmap", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let doc = try? JSONDecoder().decode(RoadmapDocument.self, from: data) {
            return doc
        }
        return RoadmapDocument(schema: 1, updated: "", now: nil, shipped: [], next: [])
    }

    /// Server text can name a symbol this iOS doesn't have; never show a blank.
    static func symbol(_ name: String) -> String {
        UIImage(systemName: name) != nil ? name : "sparkles"
    }
}

// MARK: - Timeline

/// The vertical timeline. Shipped releases check off in order while the
/// line draws down to "Now", then the upcoming items fade in under a dashed
/// line. With Reduce Motion everything is simply there.
struct RoadmapTimelineView: View {
    let document: RoadmapDocument
    var onSuggestIdea: () -> Void = {}
    /// Called as each row lights up, so a parent scroll view can keep the
    /// drawing line on screen: (row id, where to put it, how long to take).
    var follow: ((_ id: String, _ anchor: UnitPoint, _ duration: Double) -> Void)? = nil

    /// The scroll id of a row, for `ScrollViewProxy.scrollTo`.
    static func scrollID(_ rowID: String) -> String { "roadmap-\(rowID)" }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Rows with an index below `step` are revealed.
    @State private var step = 0
    @State private var expanded: Set<String> = []

    private enum Row: Identifiable {
        case release(RoadmapRelease)
        case now
        case upcoming(Int, RoadmapUpcoming)
        case idea

        var id: String {
            switch self {
            case .release(let r): return "r-\(r.id)"
            case .now: return "now"
            case .upcoming(let i, _): return "u-\(i)"
            case .idea: return "idea"
            }
        }
    }

    private var rows: [Row] {
        document.shipped.map(Row.release)
            + [.now]
            + document.next.enumerated().map { Row.upcoming($0.offset, $0.element) }
            + [.idea]
    }

    private var nowIndex: Int { document.shipped.count }

    /// Seconds from row `i` appearing to row `i + 1` appearing. The line
    /// segment below row `i` draws over this time, so the next node lights
    /// as the line reaches it.
    private func gap(after i: Int) -> Double {
        if i < nowIndex - 1 { return 0.30 }
        if i == nowIndex - 1 { return 0.40 }
        if i == nowIndex { return 0.45 }
        return 0.13
    }

    /// Items counted so far: the stats strip ticks up with the timeline.
    private var shippedSoFar: Int {
        document.shipped.prefix(min(step, nowIndex)).reduce(0) { $0 + $1.items.count }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            stats
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    rowView(row, index: index)
                        .id(Self.scrollID(row.id))
                }
            }
        }
        .task { await reveal() }
    }

    private func reveal() async {
        guard step == 0 else { return }
        if reduceMotion {
            step = rows.count
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        let all = rows
        for i in 0..<all.count {
            guard !Task.isCancelled else { return }
            step = i + 1
            // Follow the line down the shipped releases, then park "Now"
            // near the top so the upcoming items fade in below it.
            if i < nowIndex {
                follow?(all[i].id, UnitPoint(x: 0.5, y: 0.8), gap(after: i))
            } else if i == nowIndex {
                follow?(all[i].id, UnitPoint(x: 0.5, y: 0.22), 0.7)
            }
            try? await Task.sleep(for: .seconds(gap(after: i)))
        }
    }

    // MARK: Stats

    private var stats: some View {
        HStack(spacing: 10) {
            stat(value: reduceMotion ? document.shippedCount : shippedSoFar, label: "shipped", color: .green)
            stat(value: document.keptPromises, label: "from our last roadmap", color: .blue)
            stat(value: document.next.count, label: "up next", color: .purple)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func stat(value: Int, label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .contentTransition(.numericText(value: Double(value)))
                .animation(.snappy, value: value)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    @ViewBuilder
    private func rowView(_ row: Row, index: Int) -> some View {
        let revealed = step > index
        let isLast = index == rows.count - 1
        let content: AnyView = {
            switch row {
            case .release(let r): return AnyView(releaseContent(r, revealed: revealed))
            case .now: return AnyView(nowContent)
            case .upcoming(_, let u): return AnyView(upcomingContent(u))
            case .idea: return AnyView(ideaContent)
            }
        }()

        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Rail.width + 12)
            .padding(.bottom, isLast ? 0 : 22)
            .background(alignment: .topLeading) {
                Rail(
                    node: node(for: row, revealed: revealed),
                    lineDrawn: revealed && !isLast,
                    future: index >= nowIndex,
                    showsLine: !isLast,
                    drawDuration: reduceMotion ? 0 : gap(after: index) * 0.95
                )
            }
            .opacity(revealed ? 1 : (index > nowIndex ? 0 : 0.35))
            .offset(y: revealed || reduceMotion ? 0 : 8)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: revealed)
    }

    private func node(for row: Row, revealed: Bool) -> Rail.Node {
        switch row {
        case .release: return .check(filled: revealed)
        case .now: return .now(live: revealed && !reduceMotion)
        case .upcoming(_, let u): return .status(building: u.isBuilding)
        case .idea: return .idea
        }
    }

    // MARK: Release

    private func releaseContent(_ r: RoadmapRelease, revealed: Bool) -> some View {
        let isOpen = expanded.contains(r.id)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) {
                    if isOpen { expanded.remove(r.id) } else { expanded.insert(r.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(r.isWeb ? "Web" : "Rounds \(r.release)")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    Text(r.date)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Label(r.isWeb ? "Web" : "iPhone", systemImage: r.isWeb ? "globe" : "iphone")
                        .labelStyle(.iconOnly)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(r.isWeb ? "Web" : "Rounds \(r.release)"), \(r.date), shipped, \(r.items.count) features")
            .accessibilityHint(isOpen ? "Hides the details" : "Shows the details")

            if isOpen {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(r.items.enumerated()), id: \.offset) { _, item in
                        shippedDetail(item)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(Array(r.items.enumerated()), id: \.offset) { i, item in
                        chip(item)
                            .opacity(revealed ? 1 : 0)
                            .scaleEffect(revealed || reduceMotion ? 1 : 0.85, anchor: .leading)
                            .animation(
                                reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8).delay(Double(i) * 0.04),
                                value: revealed
                            )
                    }
                }
            }
        }
    }

    private func chip(_ item: RoadmapItem) -> some View {
        HStack(spacing: 5) {
            Image(systemName: RoadmapContent.symbol(item.symbol))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.green)
            Text(item.title)
                .font(.system(size: 13, weight: .medium))
            if item.wasOnRoadmap {
                Image(systemName: "map.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.blue)
                    .accessibilityLabel("was on our roadmap")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.green.opacity(0.10)))
        .accessibilityElement(children: .combine)
    }

    private func shippedDetail(_ item: RoadmapItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: RoadmapContent.symbol(item.symbol))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.green)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.subheadline.weight(.semibold))
                Text(item.detail).font(.footnote).foregroundStyle(.secondary)
                if item.wasOnRoadmap {
                    Label("Was on our roadmap", systemImage: "map.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                        .padding(.top, 2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Now

    private var nowContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Now")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                if let now = document.now {
                    Text(now).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text("Everything above is live. Below is what we're working on, with no dates until we're sure.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Upcoming

    private func upcomingContent(_ u: RoadmapUpcoming) -> some View {
        let tint: Color = u.isBuilding ? .orange : .purple
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: RoadmapContent.symbol(u.symbol))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.12)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(u.title)
                        .font(.system(size: 15, weight: .semibold))
                    Text(u.isBuilding ? "Building" : "Exploring")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tint.opacity(0.12)))
                }
                Text(u.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if u.wasOnRoadmap {
                    Label("Still on our list", systemImage: "map")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                        .padding(.top, 1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Idea

    private var ideaContent: some View {
        Button(action: onSuggestIdea) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your idea here")
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 4) {
                    Text("Suggest a feature and vote on others")
                    Image(systemName: "arrow.right")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.blue)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rail

/// The node and the line segment below it, drawn behind one row. The
/// segment runs from the node's centre to the row's bottom, where the next
/// row's node sits, so segments join into one line.
private struct Rail: View {
    enum Node: Equatable {
        case check(filled: Bool)
        case now(live: Bool)
        case status(building: Bool)
        case idea
    }

    static let width: CGFloat = 30
    private static let node: CGFloat = 26

    let node: Node
    let lineDrawn: Bool
    let future: Bool
    let showsLine: Bool
    let drawDuration: Double

    @State private var pulse = false

    var body: some View {
        ZStack(alignment: .top) {
            if showsLine { line }
            nodeView
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }

    private var line: some View {
        ZStack(alignment: .top) {
            // The track, faint, so the whole path is visible before it draws.
            track(color: Color(.systemGray5))
            track(color: future ? Color.purple.opacity(0.55) : Color.green)
                .scaleEffect(x: 1, y: lineDrawn ? 1 : 0, anchor: .top)
                .animation(drawDuration == 0 ? nil : .linear(duration: drawDuration), value: lineDrawn)
        }
        .padding(.top, Self.node / 2)
    }

    @ViewBuilder
    private func track(color: Color) -> some View {
        if future {
            DashedLine()
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 5]))
                .frame(width: 2)
        } else {
            Capsule().fill(color).frame(width: 2.5)
        }
    }

    @ViewBuilder
    private var nodeView: some View {
        switch node {
        case .check(let filled):
            ZStack {
                Circle().fill(Color(.systemBackground))
                Circle().stroke(Color(.systemGray4), lineWidth: 2)
                Circle()
                    .fill(Color.green)
                    .scaleEffect(filled ? 1 : 0.01)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.white)
                    .scaleEffect(filled ? 1 : 0.2)
                    .opacity(filled ? 1 : 0)
            }
            .frame(width: Self.node, height: Self.node)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: filled)

        case .now(let live):
            ZStack {
                Circle()
                    .stroke(Color.purple.opacity(0.35), lineWidth: 2)
                    .scaleEffect(pulse ? 1.45 : 1)
                    .opacity(pulse ? 0 : 1)
                Circle().fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().fill(.white).frame(width: 8, height: 8)
            }
            .frame(width: Self.node, height: Self.node)
            .onChange(of: live, initial: true) { _, isLive in
                guard isLive else { return }
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true }
            }

        case .status(let building):
            ZStack {
                Circle().fill(Color(.systemBackground))
                Circle().stroke((building ? Color.orange : Color.purple).opacity(0.7),
                                style: StrokeStyle(lineWidth: 2, dash: building ? [] : [3, 3]))
                Image(systemName: building ? "hammer.fill" : "magnifyingglass")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(building ? Color.orange : Color.purple)
            }
            .frame(width: Self.node, height: Self.node)

        case .idea:
            ZStack {
                Circle().fill(Color(.systemBackground))
                Circle().stroke(Color.blue.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.blue)
            }
            .frame(width: Self.node, height: Self.node)
        }
    }
}

private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return p
    }
}

#Preview("Timeline") {
    ScrollView {
        RoadmapTimelineView(document: RoadmapContent.bundled)
            .padding(20)
    }
}
