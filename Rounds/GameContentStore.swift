//
//  GameContentStore.swift
//  Rounds
//
//  Server content for the side game modes, read through
//  `public.get_game_content(mode, day)`: the same published rows the web
//  plays from. Edits made in the web admin reach the iPhone at the next
//  launch, with no App Store update. The bundled copy in ConnectionsData is
//  the offline fallback and the first-launch seed.
//
//  DDx Challenge works the same way (`ddx_presentations`, plus the day's
//  scheduled puzzle from `game_puzzles`).
//
//  Results go back through `public.record_game_play`, into the same
//  `game_plays` table the web writes, so "one free puzzle a day" means one
//  across both apps, and the admin sees every play.
//

import Foundation
import Observation
import os
import Supabase

/// Thread-safe holder for the server's Connections groups, readable from the
/// nonisolated game engine.
nonisolated enum ConnectionsContent {
    private static let lock = OSAllocatedUnfairLock<[ConnectionGroup]?>(initialState: nil)
    static var serverGroups: [ConnectionGroup]? { lock.withLock { $0 } }
    static func set(_ groups: [ConnectionGroup]) { lock.withLock { $0 = groups } }
}

/// The server's DDx presentations, and today's scheduled puzzle if the admin
/// set one. Read by `DifferentialLibrary.all` and `DDxChallengeGame`.
enum DDxContent {
    static var server: [DDxPresentation]?
    /// `game_puzzles` row for today: a presentation and the findings to show.
    struct Scheduled: Equatable {
        let id: UUID
        let presentationID: String
        let findingIDs: [String]
    }
    static var scheduled: Scheduled?
}

@Observable
@MainActor
final class GameContentStore {
    static let shared = GameContentStore()

    /// Whether the player already finished a Connections puzzle today, on any
    /// app. Feeds the free-tier rule.
    private(set) var connectionsPlayedToday = false
    /// The admin's on/off switch for the mode (`game_mode_settings`).
    private(set) var connectionsEnabled = true

    private struct GroupDTO: Codable {
        let id: UUID
        let concept: String
        let elements: [String]
        let specialties: [String]
    }

    private struct ContentDTO: Decodable {
        let enabled: Bool?
        let items: [GroupDTO]
        let played_today: Bool?
    }

    /// Whether the player already finished a DDx case today, on any app.
    private(set) var ddxPlayedToday = false
    private(set) var ddxEnabled = true

    private struct FindingDTO: Codable { let id: String; let label: String }
    private struct DiagnosisDTO: Codable {
        let id: String
        let name: String
        let isCantMiss: Bool?
        let supports: [String]?
        let against: [String]?
        let note: String?
    }
    private struct PresentationDTO: Codable {
        let id: String
        let complaint: String
        let system: String
        let approach: String?
        let findings: [FindingDTO]
        let diagnoses: [DiagnosisDTO]
    }
    private struct PuzzleDTO: Decodable {
        struct Payload: Decodable {
            let presentationId: String?
            let findingIds: [String]?
        }
        let id: UUID
        let payload: Payload?
    }
    private struct DDxContentDTO: Decodable {
        let enabled: Bool?
        let items: [PresentationDTO]
        let puzzle: PuzzleDTO?
        let played_today: Bool?
    }

    private var ddxCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ddx_presentations.json")
    }

    private var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("connections_groups.json")
    }

    private init() {
        if let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode([GroupDTO].self, from: data) {
            apply(cached)
        }
        if let data = try? Data(contentsOf: ddxCacheURL),
           let cached = try? JSONDecoder().decode([PresentationDTO].self, from: data) {
            applyDDx(cached)
        }
    }

    // MARK: - DDx Challenge

    func refreshDDx() async {
        do {
            let content: DDxContentDTO = try await AccountManager.shared.supabase
                .rpc("get_game_content", params: [
                    "p_mode": AnyJSON.string("ddx"),
                    "p_day": AnyJSON.string(LocalDay.key()),
                ])
                .execute()
                .value
            ddxEnabled = content.enabled ?? true
            ddxPlayedToday = content.played_today ?? false
            if let puzzle = content.puzzle, let pid = puzzle.payload?.presentationId {
                DDxContent.scheduled = .init(id: puzzle.id, presentationID: pid,
                                             findingIDs: puzzle.payload?.findingIds ?? [])
            } else {
                DDxContent.scheduled = nil
            }
            guard !content.items.isEmpty else { return }
            applyDDx(content.items)
            if let data = try? JSONEncoder().encode(content.items) {
                try? data.write(to: ddxCacheURL, options: .atomic)
            }
        } catch {
            print("⚠️ ddx content refresh failed: \(error.localizedDescription)")
        }
    }

    private func applyDDx(_ items: [PresentationDTO]) {
        let extras = Dictionary(DifferentialLibrary.bundled.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let presentations: [DDxPresentation] = items.compactMap { row in
            let findingIDs = Set(row.findings.map(\.id))
            let diagnoses = row.diagnoses.map {
                DDxDiagnosis(id: $0.id, name: $0.name, isCantMiss: $0.isCantMiss ?? false,
                             supports: ($0.supports ?? []).filter(findingIDs.contains),
                             against: ($0.against ?? []).filter(findingIDs.contains),
                             note: $0.note)
            }
            guard !row.findings.isEmpty, !diagnoses.isEmpty else { return nil }
            let local = extras[row.id]
            return DDxPresentation(
                id: row.id, complaint: row.complaint, system: row.system,
                icon: local?.icon ?? "stethoscope",
                approach: row.approach ?? local?.approach ?? "",
                keyQuestions: local?.keyQuestions ?? [],
                findings: row.findings.map { DDxFinding(id: $0.id, label: $0.label) },
                diagnoses: diagnoses,
                keywords: local?.keywords ?? [])
        }
        guard !presentations.isEmpty else { return }
        DDxContent.server = presentations
    }

    /// Saves a scored DDx round into `game_plays`, in the shape the web
    /// writes (`details.round` / `details.result`), so the admin reads both
    /// apps' plays the same way.
    func recordDDx(_ round: DDxChallengeGame.Round, result: DDxChallengeGame.Result, playID: UUID) {
        ddxPlayedToday = true
        NewGameModes.shared.markPlayed(.differential)
        guard AccountManager.shared.isReady else { return }
        func strings(_ ids: some Sequence<String>) -> AnyJSON { .array(ids.sorted().map { AnyJSON.string($0) }) }
        let p = round.presentation
        let details: AnyJSON = .object([
            "round": .object([
                "presentationId": .string(p.id),
                "complaint": .string(p.complaint),
                "system": .string(p.system),
                "findingIds": .array(round.findingIDs.map { AnyJSON.string($0) }),
                "options": .array(round.options.map {
                    .object(["id": .string($0.id), "name": .string($0.name), "isCantMiss": .bool($0.isCantMiss)])
                }),
                "expected": strings(round.expected),
            ]),
            "findings": .array(round.findingIDs.map { AnyJSON.string(p.label(for: $0)) }),
            "result": .object([
                "correct": strings(result.correct),
                "missed": strings(result.missed),
                "over": strings(result.over),
                "missedCantMiss": strings(result.missedCantMiss),
                "roundScore": .integer(result.roundScore),
                "safe": .bool(result.safe),
            ]),
        ])
        let puzzle: AnyJSON = round.puzzleID.map { .string($0.uuidString) } ?? .null
        Task {
            do {
                try await AccountManager.shared.supabase
                    .rpc("record_game_play", params: [
                        "p_id": AnyJSON.string(playID.uuidString),
                        "p_mode": .string("ddx"),
                        "p_puzzle_id": puzzle,
                        "p_specialty": .string(p.system),
                        "p_title": .string(p.complaint),
                        "p_won": .bool(result.safe),
                        "p_score": .integer(result.roundScore),
                        "p_mistakes": .integer(result.over.count),
                        "p_duration_ms": .integer(0),
                        "p_played_on": .string(LocalDay.key()),
                        "p_details": details,
                        "p_platform": .string("ios"),
                    ])
                    .execute()
            } catch {
                print("⚠️ record_game_play (ddx) failed: \(error.localizedDescription)")
            }
        }
    }

    func refreshConnections() async {
        do {
            let content: ContentDTO = try await AccountManager.shared.supabase
                .rpc("get_game_content", params: [
                    "p_mode": AnyJSON.string("connections"),
                    "p_day": AnyJSON.string(LocalDay.key()),
                ])
                .execute()
                .value
            connectionsEnabled = content.enabled ?? true
            connectionsPlayedToday = content.played_today ?? false
            // Never replace a working library with an empty or broken one.
            guard content.items.count >= 16 else { return }
            apply(content.items)
            if let data = try? JSONEncoder().encode(content.items) {
                try? data.write(to: cacheURL, options: .atomic)
            }
        } catch {
            print("⚠️ connections content refresh failed: \(error.localizedDescription)")
        }
    }

    private func apply(_ items: [GroupDTO]) {
        let groups = items
            .filter { $0.elements.count == 4 && !$0.specialties.isEmpty }
            .map { ConnectionGroup(id: $0.id, specialties: $0.specialties.map { $0.lowercased() },
                                   concept: $0.concept, elements: $0.elements) }
        ConnectionsContent.set(groups)
    }

    // MARK: - Results

    /// Saves a finished puzzle. Fire-and-forget: a missed write costs one row
    /// of stats, never the player's game.
    func recordConnections(id: UUID, specialty: String, won: Bool, found: Int,
                           mistakes: Int, durationMs: Int, concepts: [String]) {
        connectionsPlayedToday = true
        NewGameModes.shared.markPlayed(.connections)
        guard AccountManager.shared.isReady else { return }
        let score = max(0, found * 25 - mistakes * 5) // same as the web's board score
        let details: AnyJSON = .object([
            "concepts": .array(concepts.map { AnyJSON.string($0) }),
            "found": .integer(found),
            "mistakes": .integer(mistakes),
        ])
        Task {
            do {
                try await AccountManager.shared.supabase
                    .rpc("record_game_play", params: [
                        "p_id": AnyJSON.string(id.uuidString),
                        "p_mode": .string("connections"),
                        "p_puzzle_id": .null,
                        "p_specialty": .string(specialty),
                        "p_title": .string(specialty.capitalized),
                        "p_won": .bool(won),
                        "p_score": .integer(score),
                        "p_mistakes": .integer(mistakes),
                        "p_duration_ms": .integer(durationMs),
                        "p_played_on": .string(LocalDay.key()),
                        "p_details": details,
                        "p_platform": .string("ios"),
                    ])
                    .execute()
            } catch {
                print("⚠️ record_game_play failed: \(error.localizedDescription)")
            }
        }
    }
}
