//
//  ShelfBlockScreen.swift
//  Rounds
//
//  The block page (rounds-web app/app/shelf-prep/[blockId]/page.tsx and
//  ShelfResults.tsx): loads one block, then shows the session, or the
//  results once it is finished, with "Review all items" going back into the
//  session read-only.
//

import SwiftUI
import UIKit

struct ShelfBlockRoute: Identifiable, Hashable {
    let id: String
}

struct ShelfBlockScreen: View {
    let blockID: String
    /// Called when the player leaves (Suspend, or Done from results).
    let onClose: () -> Void

    @State private var load: ShelfLoad?
    @State private var failed: String?
    @State private var reviewIndex: Int?
    @State private var sessionKey = UUID()

    var body: some View {
        Group {
            if let load, let block = load.block {
                if block.status == "completed" && reviewIndex == nil {
                    ShelfResultsView(load: load, onReview: { i in reviewIndex = i; sessionKey = UUID() }, onDone: onClose)
                } else {
                    ShelfSessionView(
                        model: ShelfSessionModel(load: load, startIndex: reviewIndex, backend: Shelf.backend),
                        onEnded: { Task { await fetch() } },
                        onClose: {
                            if block.status == "completed" { reviewIndex = nil } else { onClose() }
                        }
                    )
                    .id(sessionKey)
                }
            } else if let failed {
                VStack(spacing: 16) {
                    ContentUnavailableView("Couldn't open this block", systemImage: "wifi.exclamationmark", description: Text(failed))
                    Button("Try again") { Task { await fetch() } }.buttonStyle(.borderedProminent)
                    Button("Close", action: onClose)
                }
                .padding()
            } else {
                ProgressView("Opening block…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await fetch() }
    }

    private func fetch() async {
        failed = nil
        do {
            let res = try await Shelf.backend.load(blockID)
            if res.ok, res.block != nil {
                load = res
                reviewIndex = nil
                sessionKey = UUID()
            } else {
                failed = res.error ?? "Block not found."
            }
        } catch {
            failed = "Check your connection and try again."
        }
    }
}

// MARK: - Results

struct ShelfResultsView: View {
    let load: ShelfLoad
    let onReview: (Int) -> Void
    let onDone: () -> Void

    private var block: ShelfBlockInfo { load.block! }
    private var questions: [ShelfQuestion] { load.questions ?? [] }
    private var byQ: [String: ShelfAnswer] { Dictionary((load.answers ?? []).map { ($0.question_id, $0) }, uniquingKeysWith: { a, _ in a }) }
    private var label: String {
        ShelfCatalog.blockLabel(exam: block.exam ?? "shelf", clerkship: block.clerkship,
                                discipline: block.scope?.discipline ?? "", system: block.scope?.system ?? "")
    }

    var body: some View {
        let answers = byQ
        let correct = questions.filter { answers[$0.id]?.selected == $0.correct }.count
        let omitted = questions.filter { answers[$0.id]?.selected == nil }.count
        let score = ShelfRules.pct(correct, questions.count)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("\(label) · \(block.mode == "tutor" ? "Tutor" : "Timed") · \(dateText)")
                        .font(.subheadline).foregroundStyle(.secondary)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Score").font(.system(.subheadline, design: .rounded)).foregroundStyle(.white.opacity(0.85))
                            Text("\(score)%").font(.system(size: 44, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)))
                        VStack(spacing: 8) {
                            tile("Correct", "\(correct)/\(questions.count)")
                            tile("Omitted", "\(omitted)")
                            tile("Time", Self.minutes(block.elapsed_sec))
                        }
                        .frame(width: 130)
                    }

                    topicSection(answers)
                    itemsSection(answers)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Block results")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done", action: onDone) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    GatePrimaryButton(title: "Review all items", busyTitle: "", isBusy: false, isEnabled: !questions.isEmpty) { onReview(0) }
                    Button("New block", action: onDone)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                }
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
    }

    private var dateText: String {
        (Shelf.date(block.created_at) ?? Date()).formatted(date: .abbreviated, time: .omitted)
    }

    static func minutes(_ s: Int) -> String { "\(s / 60)m \(String(format: "%02d", s % 60))s" }

    private func tile(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.system(.headline, design: .rounded)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func topicSection(_ answers: [String: ShelfAnswer]) -> some View {
        var topics: [String: (n: Int, c: Int)] = [:]
        for q in questions {
            var t = topics[q.topic] ?? (0, 0)
            t.n += 1
            if answers[q.id]?.selected == q.correct { t.c += 1 }
            topics[q.topic] = t
        }
        let rows = topics.sorted { Double($0.value.c) / Double($0.value.n) < Double($1.value.c) / Double($1.value.n) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("By topic").font(.system(.headline, design: .rounded))
            ForEach(rows, id: \.key) { t, v in
                HStack(spacing: 10) {
                    Text(t).font(.subheadline).lineLimit(1).frame(width: 120, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(.tertiarySystemFill))
                            Capsule().fill(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * CGFloat(v.c) / CGFloat(max(1, v.n)))
                        }
                    }
                    .frame(height: 8)
                    Text("\(v.c)/\(v.n)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func itemsSection(_ answers: [String: ShelfAnswer]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Items").font(.system(.headline, design: .rounded)).padding(16)
            ForEach(Array(questions.enumerated()), id: \.element.id) { i, q in
                let a = answers[q.id]
                let ok = a?.selected == q.correct
                let s = load.stats?[q.id]
                let others: Int? = (s?.total ?? 0) > 0 ? ShelfRules.pct(s?.byChoice[q.correct ?? ""] ?? 0, s!.total) : nil
                Button { onReview(i) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: a?.selected == nil ? "minus.circle.fill" : ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(a?.selected == nil ? Color.secondary : ok ? Color.green : Color.red)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text("\(i + 1). \(q.topic)").font(.subheadline.weight(.semibold)).lineLimit(1)
                                if a?.marked == true { Image(systemName: "flag.fill").font(.caption2).foregroundStyle(.red) }
                            }
                            Text("You \(a?.selected ?? "—"), answer \(q.correct ?? "—")\(others.map { " · \($0)% correct" } ?? "") · \(a?.time_sec ?? 0)s")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if i < questions.count - 1 { Divider().padding(.leading, 52) }
            }
        }
        .padding(.bottom, 6)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }
}
