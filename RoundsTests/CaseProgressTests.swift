//
//  CaseProgressTests.swift
//  RoundsTests
//
//  Leaving a case mid-play must never hand the player a fresh start: the
//  "reveal the clues, back out, reopen and score 500" cheat.
//

import Foundation
import SwiftData
import Testing
@testable import Rounds

@MainActor
struct CaseProgressTests {

    private let caseID = MedicalCase.deterministicID(for: "Kawasaki disease")

    /// A store on disk, so a second container on the same file stands in for
    /// the app being relaunched.
    private func makeStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CaseProgressTests-\(UUID().uuidString).store")
    }

    private func makeContainer(url: URL? = nil) throws -> ModelContainer {
        let schema = Schema([GameSession.self])
        let config = url.map { ModelConfiguration(schema: schema, url: $0, cloudKitDatabase: .none) }
            ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// Opens the case the way GameView does, plays `actions`, and leaves.
    private func play(_ context: ModelContext, _ actions: (GameSession) -> Void) -> GameSession {
        let session = CaseProgress.session(for: caseID, in: context)
        actions(session)
        CaseProgress.save(session, in: context)
        return session
    }

    @Test func revealedCluesSurviveLeavingAndReopening() throws {
        let context = ModelContext(try makeContainer())
        _ = play(context) { s in
            s.revealNextHint()
            s.revealNextHint()
        }

        let reopened = CaseProgress.session(for: caseID, in: context)
        #expect(reopened.hintsRevealed == 3)
        #expect(reopened.guesses.isEmpty)
        #expect(reopened.gameState == .playing)
    }

    @Test func guessesSurviveAndTheScoreCountsThem() throws {
        let context = ModelContext(try makeContainer())
        _ = play(context) { s in
            s.revealNextHint()                                  // 2 clues
            s.makeGuess("Measles", isCorrect: false)            // 3 clues, 1 guess
        }

        let reopened = CaseProgress.session(for: caseID, in: context)
        #expect(reopened.hintsRevealed == 3)
        #expect(reopened.guesses == ["Measles"])

        reopened.makeGuess("Kawasaki disease", isCorrect: true)
        CaseProgress.save(reopened, in: context)
        // 500 − 2 guesses × 100 − 2 extra clues × 50, not the fresh-start 400.
        #expect(reopened.score == 200)
        #expect(reopened.hintsRevealedAtWin == 3)
    }

    @Test func progressSurvivesAnAppRelaunch() throws {
        let url = makeStoreURL()
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            let context = ModelContext(try makeContainer(url: url))
            _ = play(context) { s in
                s.revealNextHint()
                s.revealNextHint()
                s.revealNextHint()
                s.makeGuess("Scarlet fever", isCorrect: false)
            }
        }

        // A new container on the same file: the app after a relaunch.
        let relaunched = ModelContext(try makeContainer(url: url))
        CaseProgress.pruneFinished(in: relaunched)   // runs at launch
        let reopened = CaseProgress.session(for: caseID, in: relaunched)
        #expect(reopened.hintsRevealed == 5)
        #expect(reopened.guesses == ["Scarlet fever"])
        #expect(reopened.modelContext != nil)
    }

    @Test func anUntouchedCaseLeavesNothingBehind() throws {
        let context = ModelContext(try makeContainer())
        let opened = play(context) { _ in }

        #expect(opened.modelContext == nil)
        #expect(CaseProgress.unfinished(caseID: caseID, in: context) == nil)
        #expect(try context.fetchCount(FetchDescriptor<GameSession>()) == 0)
    }

    @Test func aFinishedCaseIsNotResumed() throws {
        let context = ModelContext(try makeContainer())
        _ = play(context) { s in
            s.makeGuess("Kawasaki disease", isCorrect: true)
        }

        #expect(CaseProgress.unfinished(caseID: caseID, in: context) == nil)
        let next = CaseProgress.session(for: caseID, in: context)
        #expect(next.hintsRevealed == 1)
        #expect(next.guesses.isEmpty)
    }

    @Test func launchPruneDropsFinishedPlaysAndKeepsOpenOnes() throws {
        let context = ModelContext(try makeContainer())
        _ = play(context) { s in s.makeGuess("Kawasaki disease", isCorrect: true) }

        let otherCase = MedicalCase.deterministicID(for: "Measles")
        let open = GameSession(caseID: otherCase)
        open.revealNextHint()
        CaseProgress.save(open, in: context)

        CaseProgress.pruneFinished(in: context)

        let left = try context.fetch(FetchDescriptor<GameSession>())
        #expect(left.count == 1)
        #expect(left.first?.caseID == otherCase)
    }

    @Test func twoDevicesCopiesCollapseToTheOneFurtherAlong() throws {
        let context = ModelContext(try makeContainer())

        // iCloud delivers the iPad's copy next to the iPhone's.
        let phone = GameSession(caseID: caseID)
        phone.revealNextHint()
        CaseProgress.save(phone, in: context)

        let pad = GameSession(caseID: caseID)
        pad.makeGuess("Measles", isCorrect: false)
        pad.revealNextHint()
        CaseProgress.save(pad, in: context)

        let resumed = CaseProgress.unfinished(caseID: caseID, in: context)
        #expect(resumed?.guesses == ["Measles"])
        #expect(resumed?.hintsRevealed == 3)
        #expect(try context.fetchCount(FetchDescriptor<GameSession>()) == 1)
    }

    @Test func anotherCasesProgressDoesNotLeakIn() throws {
        let context = ModelContext(try makeContainer())
        let other = GameSession(caseID: MedicalCase.deterministicID(for: "Measles"))
        other.revealNextHint()
        other.revealNextHint()
        CaseProgress.save(other, in: context)

        let opened = CaseProgress.session(for: caseID, in: context)
        #expect(opened.hintsRevealed == 1)
        #expect(opened.modelContext == nil)
    }
}
