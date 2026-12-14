//
//  TrainingGroundReasoningSection.swift
//  Rounds
//
//  The Training Ground hub's "Your reasoning" slot, reserved for Rounds Rx and
//  the Reasoning Fingerprint (the telemetry / Rounds Rx port owns what goes
//  here). It sits between Weak spots and Study plan / Past cases.
//
//  Rules from the shared placement plan:
//  - One compact section: a short summary, details one tap deeper.
//  - Shows nothing at all when this player has no data for it (no empty cards).
//  - Fill in this file only; the hub layout doesn't need to change.
//

import SwiftUI

struct TrainingGroundReasoningSection: View {
    var body: some View {
        // Rounds Rx / Reasoning Fingerprint (ReasoningViews.swift). Hides
        // itself when this player has nothing to show.
        ReasoningHubSection()
    }
}
