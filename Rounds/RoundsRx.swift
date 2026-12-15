//
//  RoundsRx.swift
//  Rounds
//
//  Rounds Rx: three fresh cases a day, prescribed for the Reasoning
//  Fingerprint trait with the most room to grow, each scored on one goal.
//
//  A port of rounds-web lib/rx.ts (plans, goals, the free-use rule, the
//  seeded pick) and lib/rx-server.ts (which cases make today's set). The set
//  is never stored: it is rebuilt from a seed (player + day + trait), so the
//  phone and the web hand the same player the same three cases all day. That
//  only holds while the seeded shuffle below stays bit-for-bit the web's.
//

import Foundation

nonisolated struct RxPlay: Sendable {
    let wasCorrect: Bool
    let hintsUsed: Int
    let guessCount: Int
}

nonisolated struct RxPlan: Sendable {
    let trait: TraitKey
    let name: String
    let emoji: String
    let pitch: String
    let goal: String
    /// Short version shown on the play screen.
    let chip: String
    let met: @Sendable (RxPlay) -> Bool
}

nonisolated enum RoundsRx {
    static let size = 3

    static func plan(_ trait: TraitKey) -> RxPlan {
        switch trait {
        case .patience:
            return RxPlan(trait: .patience, name: "The Slow Burn", emoji: "🕯️",
                          pitch: "You commit early. This set rewards waiting for the story to fill in.",
                          goal: "Read at least 3 clues, then crack it in 2 guesses or fewer.",
                          chip: "3+ clues, ≤2 guesses",
                          met: { $0.wasCorrect && $0.hintsUsed >= 3 && $0.guessCount <= 2 })
        case .gathering:
            return RxPlan(trait: .gathering, name: "The Full Workup", emoji: "🩺",
                          pitch: "You leave clues on the table. Open the whole chart before you call it.",
                          goal: "Reveal at least 4 clues and solve it.",
                          chip: "4+ clues, then solve",
                          met: { $0.wasCorrect && $0.hintsUsed >= 4 })
        case .instinct:
            return RxPlan(trait: .instinct, name: "Gut Check", emoji: "⚡",
                          pitch: "Your first guess misses more often than the rest of your game. These train you to land it early.",
                          goal: "Solve it on clue 1 or 2.",
                          chip: "Solve by clue 2",
                          met: { $0.wasCorrect && $0.hintsUsed <= 2 })
        case .recovery:
            return RxPlan(trait: .recovery, name: "The Comeback", emoji: "🔁",
                          pitch: "A miss tends to end your case. These train you to regroup and land it.",
                          goal: "Get to the right answer, however many tries it takes.",
                          chip: "Land the diagnosis",
                          met: { $0.wasCorrect })
        case .speed:
            return RxPlan(trait: .speed, name: "Stat Page", emoji: "⏱️",
                          pitch: "You get there, just slowly. Sharpen your first guess.",
                          goal: "Solve it on your first guess.",
                          chip: "First-guess solve",
                          met: { $0.wasCorrect && $0.guessCount == 1 })
        case .grit:
            return RxPlan(trait: .grit, name: "Night Float", emoji: "🌙",
                          pitch: "Tough cases slip away from you. Stay with each one to the end.",
                          goal: "Solve it without running out of guesses.",
                          chip: "See it through",
                          met: { $0.wasCorrect })
        }
    }

    /// What the hub card and the Rx page say. Kept here so the two stay identical.
    static let blurb = "Three fresh cases a day that train the habit holding you back most."

    static let steps: [(n: String, title: String, detail: String)] = [
        ("1", "Spot it", "We find the habit with the most room to grow."),
        ("2", "Play 3", "Fresh cases in your Today list, from topics you’ve missed when we can."),
        ("3", "Hit the goal", "Each case has one goal that trains the habit."),
    ]

    // MARK: Free use

    /// Free play is transparent, not a surprise paywall. A comeback is one
    /// finished Rx case whose goal was met. An Rx day is a day with any
    /// finished Rx case. (The web shows this meter; it doesn't block play.)
    static let freeComebacks = 3
    static let freeDays = 7
    static let freeLine = "Free until you hit 3 goals or use it on 7 days."
    static let freeDone = "Free Rx is used up. Pro keeps it going."

    struct FreeUse: Equatable, Sendable {
        let comebacks: Int
        let days: Int
        var usedUp: Bool { comebacks >= RoundsRx.freeComebacks || days >= RoundsRx.freeDays }
    }

    // MARK: Seeded pick

    /// The web's `seededPick`: FNV-1a over the seed's UTF-16 code units, then
    /// a murmur-style mixer driving a Fisher–Yates shuffle. All maths is
    /// 32-bit wrapping, exactly as `Math.imul` and `>>>` behave in JS.
    static func seededPick<T>(_ items: [T], seed: String, count n: Int) -> [T] {
        var h: UInt32 = 2_166_136_261
        for unit in seed.utf16 { h = (h ^ UInt32(unit)) &* 16_777_619 }
        func rand() -> Double {
            h = (h ^ (h >> 15)) &* 2_246_822_507
            h = (h ^ (h >> 13)) &* 3_266_489_909
            h ^= h >> 16
            return Double(h) / 4_294_967_296
        }
        var a = items
        if a.count > 1 {
            for i in stride(from: a.count - 1, to: 0, by: -1) {
                let j = Int((rand() * Double(i + 1)).rounded(.down))
                a.swapAt(i, j)
            }
        }
        return Array(a.prefix(n))
    }
}

// MARK: - Today's set

nonisolated struct RxSlot: Identifiable, Equatable, Sendable {
    struct Play: Equatable, Sendable {
        let wasCorrect: Bool
        let hintsUsed: Int
        let guessCount: Int
        let met: Bool
    }
    let caseID: String      // lower-case uuid
    let category: String
    let difficulty: Int
    /// Today's play of this case, if any.
    let play: Play?
    var id: String { caseID }
}

nonisolated struct RxSet: Equatable, Sendable {
    let fingerprint: Fingerprint
    let trait: TraitKey?
    let slots: [RxSlot]
    /// Weak Spots topics the set was drawn from (empty when it wasn't).
    let focus: [String]
    let done: Int
    let met: Int

    var plan: RxPlan? { trait.map(RoundsRx.plan) }

    /// One published case, as the web's Rx query reads it.
    struct CaseRow: Sendable {
        let id: String      // lower-case uuid
        let category: String
        let difficulty: Int
        let hintCount: Int
    }

    /// The web's `getMyRx`, given the same inputs. `dayStart` is the start of
    /// the player's local day; plays before it are "seen before".
    static func build(fingerprint fp: Fingerprint, history: [PlayedCase], weakTopics: [String],
                      cases: [CaseRow], userID: String, day: String, dayStart: Date) -> RxSet {
        guard fp.unlocked, let growth = fp.growth else {
            return RxSet(fingerprint: fp, trait: nil, slots: [], focus: [], done: 0, met: 0)
        }
        let plan = RoundsRx.plan(growth.key)
        func today(_ p: PlayedCase) -> Bool { p.playedAt >= dayStart }
        let seenBefore = Set(history.filter { !today($0) }.map { $0.caseID.lowercased() })
        let focus = Array(weakTopics.filter { !$0.isEmpty }.prefix(3))

        let all = cases.filter { $0.hintCount >= 4 && !seenBefore.contains($0.id.lowercased()) }
        let focused = all.filter { focus.contains($0.category) }
        let pool = (focused.count >= RoundsRx.size ? focused : all).sorted { $0.id < $1.id }
        let picked = RoundsRx.seededPick(pool, seed: "\(userID.lowercased()):\(day):\(plan.trait.rawValue)",
                                         count: RoundsRx.size)

        let slots = picked.map { c -> RxSlot in
            let p = history.first {
                $0.caseID.lowercased() == c.id.lowercased() && today($0) && $0.playMode != "rapid_fire"
            }
            return RxSlot(
                caseID: c.id, category: c.category, difficulty: c.difficulty,
                play: p.map { RxSlot.Play(wasCorrect: $0.wasCorrect, hintsUsed: $0.hintsUsed, guessCount: $0.guessCount,
                                          met: plan.met(RxPlay(wasCorrect: $0.wasCorrect, hintsUsed: $0.hintsUsed,
                                                               guessCount: $0.guessCount))) })
        }
        return RxSet(fingerprint: fp, trait: plan.trait, slots: slots,
                     focus: focused.count >= RoundsRx.size ? focus : [],
                     done: slots.filter { $0.play != nil }.count,
                     met: slots.filter { $0.play?.met == true }.count)
    }
}
