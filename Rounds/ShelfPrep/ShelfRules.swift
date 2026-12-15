//
//  ShelfRules.swift
//  Rounds
//
//  The web's block rules, ported line for line:
//    history / progress   app/app/shelf-prep/page.tsx, app/app/step1/page.tsx
//    filters              actions.ts createBlock / createStep1Block
//    spreadAcrossTopics   lib/shelf/assemble.ts
//    weakSpots, pickDrill lib/shelf/mastery.ts
//  The server re-checks what matters (published, in scope, free plan, size).
//

import Foundation

struct ShelfItemState: Sendable {
    var answered: Bool
    var correct: Bool?
    var marked: Bool
}

struct ShelfProgress: Sendable {
    var total = 0
    var used = 0
    var incorrect = 0
    var marked = 0
    var attempts = 0
    var correct = 0
    var blocks = 0

    var usedPercent: Int { ShelfRules.pct(used, total) }
    var correctPercent: Int { ShelfRules.pct(correct, attempts) }
}

struct ShelfFilters: Sendable, Equatable {
    var unused = true
    var incorrect = false
    var marked = false
    var any: Bool { unused || incorrect || marked }
}

struct ShelfWeakTopic: Sendable { let topic: String; let pct: Int }
struct ShelfDrillState: Sendable {
    var ready = false
    var needed = 15
    var weakest: [ShelfWeakTopic] = []
}

enum ShelfRules {
    static func pct(_ n: Int, _ d: Int) -> Int { d > 0 ? Int((Double(n) / Double(d) * 100).rounded()) : 0 }

    /// Latest state per question: answered once = answered; correct from the
    /// latest answered row; marked from the latest row.
    static func latest(_ rows: [ShelfHistoryRow]) -> [String: ShelfItemState] {
        var out: [String: ShelfItemState] = [:]
        for r in rows {
            let prev = out[r.question_id]
            out[r.question_id] = ShelfItemState(
                answered: (prev?.answered ?? false) || r.selected != nil,
                correct: r.selected != nil ? (r.is_correct ?? false) : prev?.correct,
                marked: r.marked
            )
        }
        return out
    }

    /// Shelf landing: per clerkship totals, used/incorrect/marked, attempts and blocks.
    static func shelfProgress(bank: [ShelfBankItem], history: [ShelfHistoryRow], blocks: [ShelfBlockSummary]) -> [String: ShelfProgress] {
        var progress: [String: ShelfProgress] = [:]
        for q in bank where q.clerkship != "step1" { progress[q.clerkship, default: ShelfProgress()].total += 1 }
        var clerkshipOf: [String: String] = [:]
        for r in history { clerkshipOf[r.question_id] = r.clerkship }
        for (id, v) in latest(history) {
            guard let ck = clerkshipOf[id], progress[ck] != nil else { continue }
            if v.answered { progress[ck]!.used += 1 }
            if v.correct == false { progress[ck]!.incorrect += 1 }
            if v.marked { progress[ck]!.marked += 1 }
        }
        for r in history where r.selected != nil && r.is_correct != nil {
            guard progress[r.clerkship] != nil else { continue }
            progress[r.clerkship]!.attempts += 1
            if r.is_correct == true { progress[r.clerkship]!.correct += 1 }
        }
        for b in blocks where progress[b.clerkship] != nil { progress[b.clerkship]!.blocks += 1 }
        return progress
    }

    /// Step 1 landing: per discipline, plus how many items each system has.
    static func step1Progress(bank: [ShelfBankItem], history: [ShelfHistoryRow]) -> (byDiscipline: [String: ShelfProgress], bySystem: [String: Int]) {
        var byDiscipline: [String: ShelfProgress] = [:]
        var bySystem: [String: Int] = [:]
        var disc: [String: String] = [:]
        for q in bank {
            disc[q.id] = q.discipline
            byDiscipline[q.discipline, default: ShelfProgress()].total += 1
            bySystem[q.system, default: 0] += 1
        }
        for a in history where a.selected != nil && a.is_correct != nil {
            guard let d = disc[a.question_id], byDiscipline[d] != nil else { continue }
            byDiscipline[d]!.attempts += 1
            if a.is_correct == true { byDiscipline[d]!.correct += 1 }
        }
        for (id, v) in latest(history) {
            guard let d = disc[id], byDiscipline[d] != nil else { continue }
            if v.answered { byDiscipline[d]!.used += 1 }
            if v.correct == false { byDiscipline[d]!.incorrect += 1 }
            if v.marked { byDiscipline[d]!.marked += 1 }
        }
        return (byDiscipline, bySystem)
    }

    /// Upper bound of the filter union, for the size slider (the exact filter runs at start).
    static func available(_ p: ShelfProgress, _ f: ShelfFilters) -> Int {
        guard f.any else { return p.total }
        return min(p.total, (f.unused ? p.total - p.used : 0) + (f.incorrect ? p.incorrect : 0) + (f.marked ? p.marked : 0))
    }

    static func eligible(_ pool: [ShelfBankItem], seen: [String: ShelfItemState], filters f: ShelfFilters) -> [ShelfBankItem] {
        guard f.any else { return pool }
        return pool.filter { q in
            let h = seen[q.id]
            return (f.unused && !(h?.answered ?? false)) || (f.incorrect && h?.correct == false) || (f.marked && (h?.marked ?? false))
        }
    }

    // MARK: Assembly (lib/shelf/assemble.ts)

    /// Each pick goes to the topic furthest below its blueprint share, with a
    /// little jitter so blocks differ, never the same topic twice in a row
    /// while another is left.
    static func spreadAcrossTopics(clerkship: String, pool: [ShelfBankItem], count: Int) -> [ShelfBankItem] {
        let bp = ShelfCatalog.blueprint[clerkship] ?? [:]
        func weight(_ t: String) -> Double { bp[t] ?? 1 }
        var groups: [String: [ShelfBankItem]] = [:]
        var order: [String] = []
        for q in pool.shuffled() {
            if groups[q.topic] == nil { order.append(q.topic) }
            groups[q.topic, default: []].append(q)
        }
        var taken: [String: Int] = [:]
        var out: [ShelfBankItem] = []
        var last = ""
        while out.count < count {
            var best: String?
            var bestScore = Double.infinity
            for topic in order {
                guard let items = groups[topic], !items.isEmpty else { continue }
                let score = (Double(taken[topic] ?? 0) + 0.5 + Double.random(in: 0..<1) * 0.5) / weight(topic) + (topic == last ? 1000 : 0)
                if score < bestScore { bestScore = score; best = topic }
            }
            guard let t = best else { break }
            out.append(groups[t]!.removeFirst())
            taken[t, default: 0] += 1
            last = t
        }
        return out
    }

    // MARK: Mastery and drills (lib/shelf/mastery.ts)

    static let halfLifeDays = 30.0
    static let priorN = 2.0
    static let priorValue = 0.6
    static let minAnswers = 15
    static let minTopicAnswers = 2
    static let drillWeakShare = 0.7

    struct TopicMastery { let topic: String; let mastery: Double; let n: Int; let lastSeen: Double }

    private static func value(_ a: ShelfHistoryRow) -> Double {
        guard a.is_correct == true else { return 0 }
        let t = a.time_sec ?? 0
        return t > 150 ? 0.7 : t > 90 ? 0.85 : 1
    }

    private static func time(_ a: ShelfHistoryRow, default fallback: Double) -> Double {
        (Shelf.date(a.answered_at) ?? Shelf.date(a.created_at))?.timeIntervalSince1970 ?? fallback
    }

    static func topicMastery(_ answers: [ShelfHistoryRow], clerkship: String, now: Date = Date()) -> [TopicMastery] {
        let nowT = now.timeIntervalSince1970
        var acc: [String: (w: Double, v: Double, n: Int, last: Double)] = [:]
        var order: [String] = []
        for a in answers {
            guard a.clerkship == clerkship, a.selected != nil, a.is_correct != nil else { continue }
            let t = time(a, default: nowT)
            let w = pow(0.5, max(0, nowT - t) / 86_400 / halfLifeDays)
            if acc[a.topic] == nil { order.append(a.topic) }
            var e = acc[a.topic] ?? (0, 0, 0, 0)
            e.w += w; e.v += w * value(a); e.n += 1; e.last = max(e.last, t)
            acc[a.topic] = e
        }
        return order.map { topic in
            let e = acc[topic]!
            return TopicMastery(topic: topic, mastery: (e.v + priorN * priorValue) / (e.w + priorN), n: e.n, lastSeen: e.last)
        }.sorted { $0.mastery < $1.mastery }
    }

    static func weakSpots(_ answers: [ShelfHistoryRow], clerkship: String) -> (ready: Bool, answered: Int, needed: Int, weakest: [TopicMastery]) {
        let all = topicMastery(answers, clerkship: clerkship)
        let answered = all.reduce(0) { $0 + $1.n }
        let eligible = all.filter { $0.n >= minTopicAnswers && !$0.topic.isEmpty }
        let ready = answered >= minAnswers && eligible.count >= 2
        let weak = Array(eligible.filter { $0.mastery < 0.8 }.prefix(3))
        let weakest = ready ? (weak.isEmpty ? Array(eligible.prefix(1)) : weak) : []
        return (ready, answered, max(0, minAnswers - answered), weakest)
    }

    static func drillState(_ answers: [ShelfHistoryRow], clerkship: String) -> ShelfDrillState {
        let w = weakSpots(answers, clerkship: clerkship)
        return ShelfDrillState(ready: w.ready, needed: w.needed,
                               weakest: w.weakest.prefix(2).map { ShelfWeakTopic(topic: $0.topic, pct: Int(($0.mastery * 100).rounded())) })
    }

    /// About 70% from the weakest topics (unseen or missed first), the rest
    /// spaced review of earlier items, oldest and missed first.
    static func pickDrill(pool: [ShelfBankItem], answers: [ShelfHistoryRow], clerkship: String, count: Int) -> [ShelfBankItem] {
        let weakest = weakSpots(answers, clerkship: clerkship).weakest
        let weak = Set(weakest.map(\.topic))
        var last: [String: (t: Double, correct: Bool)] = [:]
        for a in answers where a.selected != nil {
            let t = time(a, default: 0)
            if let prev = last[a.question_id], t < prev.t { continue }
            last[a.question_id] = (t, a.is_correct == true)
        }
        func rankWeak(_ q: ShelfBankItem) -> Double {
            let base: Double = last[q.id].map { $0.correct ? 2 : 1 } ?? 0
            return base + Double.random(in: 0..<0.01)
        }
        let weakPool = pool.filter { weak.contains($0.topic) }.map { ($0, rankWeak($0)) }.sorted { $0.1 < $1.1 }.map(\.0)
        let nWeak = min(weakPool.count, Int((Double(count) * drillWeakShare).rounded()))
        var picked: [ShelfBankItem] = []
        var used = Set<String>()
        var byTopic: [String: [ShelfBankItem]] = [:]
        for q in weakPool { byTopic[q.topic, default: []].append(q) }
        var order = weakest.map(\.topic).filter { byTopic[$0] != nil }
        var i = 0
        while picked.count < nWeak && !order.isEmpty {
            let topic = order[i % order.count]
            if var l = byTopic[topic], !l.isEmpty {
                let q = l.removeFirst()
                byTopic[topic] = l
                picked.append(q); used.insert(q.id)
            }
            if byTopic[topic]?.isEmpty ?? true {
                order.remove(at: i % order.count)
                i -= 1
            }
            i += 1
        }
        let review = pool.filter { !used.contains($0.id) && last[$0.id] != nil }.sorted { a, b in
            let x = last[a.id]!, y = last[b.id]!
            if x.correct != y.correct { return !x.correct }
            return x.t < y.t
        }
        for q in review where picked.count < count { picked.append(q); used.insert(q.id) }
        for q in pool where picked.count < count && !used.contains(q.id) { picked.append(q); used.insert(q.id) }
        return picked.shuffled()
    }
}
