//
//  CaseProgress.swift
//  Rounds
//
//  A started case keeps its progress. Leaving one mid-play and opening it
//  again picks up with the same clues showing and the same guesses spent.
//
//  Why this exists: GameView used to build a brand-new GameSession in its
//  @State every time a case opened, and never saved it. Backing out threw the
//  play away, so a player could reveal every clue, leave, reopen the case
//  (the daily included) and solve it "on the first clue" for a full score.
//  Nothing reached the server either way: record_case_play only hears about
//  finished cases, so the abandoned try left no trace and the clean replay
//  was recorded, and scored on the leaderboard, as the only play.
//
//  Rules:
//  - A scored play (daily, random, browse, Past Dailies, Rx, assignments) is
//    saved to SwiftData from its first clue or guess, and saved again after
//    every change, so quitting the app or a crash keeps it too.
//  - Leaving is not a loss: the case waits, as Connections and the
//    differential wait on the web (game_plays `in_progress`). Nothing is
//    recorded until the case is finished, exactly once, as before.
//  - Practice replays and Training Ground reviews score nothing, so they stay
//    unsaved and never touch a scored play.
//  - GameSession is in the iCloud schema, so a case started on the iPhone
//    resumes on the iPad. When two devices each started it, the one further
//    along wins and the other is dropped: the honest copy, not the kind one.
//  - Finished plays are only kept until the next launch. CaseHistoryEntry is
//    the record of a finished case; this is only the case in progress.
//

import Foundation
import SwiftData

enum CaseProgress {

    /// The unfinished play of `caseID` saved on this device (or synced to it),
    /// or nil when there is none. Extra copies of the same case are deleted.
    static func unfinished(caseID: UUID, in context: ModelContext) -> GameSession? {
        let playing = GameState.playing.rawValue
        let descriptor = FetchDescriptor<GameSession>(
            predicate: #Predicate { $0.caseID == caseID && $0.gameStateRaw == playing }
        )
        guard let saved = try? context.fetch(descriptor), !saved.isEmpty else { return nil }

        let ordered = saved.sorted(by: isFurtherAlong)
        if ordered.count > 1 {
            for twin in ordered.dropFirst() { context.delete(twin) }
            try? context.save()
        }
        return ordered.first
    }

    /// The play to show when `caseID` opens: the saved one when the player
    /// already started it, otherwise a fresh one that is saved on first use.
    static func session(for caseID: UUID, in context: ModelContext) -> GameSession {
        unfinished(caseID: caseID, in: context) ?? GameSession(caseID: caseID)
    }

    /// Whether a play has anything worth keeping: a clue past the free one,
    /// or a guess. An untouched case is not saved, so opening and closing a
    /// case leaves no row behind.
    static func hasProgress(_ session: GameSession) -> Bool {
        session.hintsRevealed > 1 || !session.guesses.isEmpty || session.gameState != .playing
    }

    /// Saves the play after a clue or a guess: inserted the first time it has
    /// progress, written through at once so a force-quit can't lose it.
    static func save(_ session: GameSession, in context: ModelContext) {
        guard hasProgress(session) else { return }
        if session.modelContext == nil {
            context.insert(session)
        }
        session.timestamp = Date()
        try? context.save()
    }

    /// Deletes finished plays. Run at launch, before any screen holds one:
    /// a finished case lives on as its CaseHistoryEntry.
    static func pruneFinished(in context: ModelContext) {
        let playing = GameState.playing.rawValue
        let descriptor = FetchDescriptor<GameSession>(
            predicate: #Predicate { $0.gameStateRaw != playing }
        )
        guard let finished = try? context.fetch(descriptor), !finished.isEmpty else { return }
        for session in finished { context.delete(session) }
        try? context.save()
    }

    /// The copy further along: more guesses spent, then more clues showing,
    /// then the most recently saved.
    private static func isFurtherAlong(_ a: GameSession, _ b: GameSession) -> Bool {
        if a.guesses.count != b.guesses.count { return a.guesses.count > b.guesses.count }
        if a.hintsRevealed != b.hintsRevealed { return a.hintsRevealed > b.hintsRevealed }
        return a.timestamp > b.timestamp
    }
}
