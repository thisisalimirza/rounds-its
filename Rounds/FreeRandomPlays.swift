//
//  FreeRandomPlays.swift
//  Rounds
//
//  Free players get a few random cases a day (Random Case button, the
//  "Play Random Case" prompt, swiping up to the next case), shared across all
//  three. Pro is unlimited. Nothing on screen counts them down: many players
//  are abroad, where Pro is a lot of money, so this is a quiet allowance, not
//  a meter. Past the allowance the paywall shows, as before.
//

import Foundation

enum FreeRandomPlays {
    static let perDay = 5

    private static let dayKey = "freeRandomPlays.day"
    private static let countKey = "freeRandomPlays.count"

    /// Random cases this free player has started today (local day).
    static var usedToday: Int {
        let d = UserDefaults.standard
        return d.string(forKey: dayKey) == LocalDay.key() ? d.integer(forKey: countKey) : 0
    }

    static func canPlay(isPro: Bool) -> Bool {
        isPro || usedToday < perDay
    }

    /// Counts one random case. Call when one starts; Pro plays aren't counted.
    static func recordPlay(isPro: Bool) {
        guard !isPro else { return }
        let d = UserDefaults.standard
        let used = usedToday
        d.set(LocalDay.key(), forKey: dayKey)
        d.set(used + 1, forKey: countKey)
    }
}
