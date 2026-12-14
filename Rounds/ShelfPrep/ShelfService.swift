//
//  ShelfService.swift
//  Rounds
//
//  Server calls for Shelf Prep and Step 1 Prep. The web runs these as
//  Next.js server actions (rounds-web app/app/shelf-prep/actions.ts,
//  app/app/step1/actions.ts); the phone calls the same rules as Postgres
//  functions (supabase/migrations/20261214233946_shelf_client_rpcs.sql, live):
//
//    shelf_bank            published item ids/labels + the free-plan lock
//    shelf_create_block    start a block (free-plan check, idempotent id)
//    shelf_block_load      a block with the web's reveal rule
//    shelf_save_item       save one item through shelf_block_mutate
//    shelf_block_finish    suspend or end through shelf_block_mutate
//
//  The player's own rows (shelf_answers, shelf_blocks, shelf_prefs,
//  step1_guide_progress) are read and written the way the web's pages do:
//  directly, under the owner-only row policies.
//

import Foundation
import Supabase

// MARK: - Shapes (field names match the server's JSON)

nonisolated struct ShelfBankItem: Codable, Hashable, Sendable {
    let id: String
    let qid: Int
    let clerkship: String
    let topic: String
    let discipline: String
    let system: String
}

nonisolated struct ShelfBank: Codable, Sendable {
    var ok: Bool
    var locked: Bool?
    var items: [ShelfBankItem]?
    var error: String?
}

/// One of the player's own `shelf_answers` rows (history for filters, progress and drills).
nonisolated struct ShelfHistoryRow: Codable, Sendable {
    let question_id: String
    let clerkship: String
    let topic: String
    let selected: String?
    let is_correct: Bool?
    let marked: Bool
    let time_sec: Int?
    let answered_at: String?
    let created_at: String?
}

nonisolated struct ShelfScope: Codable, Hashable, Sendable {
    var discipline: String?
    var system: String?
}

/// One of the player's own `shelf_blocks` rows, for the past-blocks list.
nonisolated struct ShelfBlockSummary: Codable, Identifiable, Sendable {
    let id: String
    let clerkship: String
    let exam: String?
    let scope: ShelfScope?
    let mode: String
    let kind: String?
    let question_ids: [String]
    let status: String
    let correct_count: Int?
    let created_at: String
    let current_index: Int
}

nonisolated struct ShelfChoice: Codable, Hashable, Sendable {
    let label: String
    let text: String
    var explanation: String?
}

nonisolated struct ShelfQuestion: Codable, Identifiable, Sendable {
    let id: String
    let qid: Int
    let topic: String
    let stem: String
    var choices: [ShelfChoice]
    /// Present only once the item may be revealed (tutor after submitting, or a finished block).
    var correct: String?
    var objective: String?
}

nonisolated struct ShelfAnswer: Codable, Sendable {
    let question_id: String
    var position: Int
    var selected: String?
    var is_correct: Bool?
    var marked: Bool
    var struck: [String]
    var note: String
    var time_sec: Int
}

nonisolated struct ShelfChoiceStat: Codable, Sendable {
    let total: Int
    let byChoice: [String: Int]
}

nonisolated struct ShelfBlockInfo: Codable, Sendable {
    let id: String
    let exam: String?
    let clerkship: String
    let scope: ShelfScope?
    let mode: String
    let kind: String?
    let status: String
    let time_limit_sec: Int
    let elapsed_sec: Int
    let current_index: Int
    let correct_count: Int?
    let created_at: String
    let completed_at: String?
}

nonisolated struct ShelfLoad: Codable, Sendable {
    var ok: Bool
    var error: String?
    var block: ShelfBlockInfo?
    var questions: [ShelfQuestion]?
    var answers: [ShelfAnswer]?
    var stats: [String: ShelfChoiceStat]?
}

nonisolated struct ShelfReveal: Codable, Sendable {
    let correct: String
    let choices: [ShelfChoice]
    let objective: String
}

nonisolated struct ShelfSaveResult: Codable, Sendable {
    var ok: Bool
    var error: String?
    var reveal: ShelfReveal?
}

nonisolated struct ShelfFinishResult: Codable, Sendable {
    var ok: Bool
    var error: String?
    var status: String?
    var correct_count: Int?
}

nonisolated struct ShelfCreateResult: Codable, Sendable {
    var ok: Bool
    var id: String?
    var error: String?
    var upgrade: Bool?
    var size: Int?
}

enum ShelfServiceError: LocalizedError {
    case notSignedIn
    var errorDescription: String? { "Sign in first." }
}

// MARK: - Backend

@MainActor
protocol ShelfBackend: AnyObject {
    func bank(_ exam: ShelfExam) async throws -> ShelfBank
    func history(_ exam: ShelfExam) async throws -> [ShelfHistoryRow]
    func blocks(_ exam: ShelfExam) async throws -> [ShelfBlockSummary]
    func drillsEnabled() async throws -> Bool
    func setDrillsEnabled(_ on: Bool) async throws -> Bool
    func step1Resources() async throws -> [String]
    func saveStep1Resources(_ keys: [String]) async throws -> [String]
    func createBlock(id: UUID, exam: ShelfExam, clerkship: String, scope: ShelfScope, mode: String, kind: String, questionIDs: [String]) async throws -> ShelfCreateResult
    func load(_ blockID: String) async throws -> ShelfLoad
    func save(blockID: String, item: [String: AnyJSON], index: Int, elapsed: Int, submit: Bool) async throws -> ShelfSaveResult
    func finish(blockID: String, action: String, index: Int, elapsed: Int) async throws -> ShelfFinishResult
}

enum Shelf {
    /// Server switch `enable_shelf_prep` (both apps). DEBUG builds always show it.
    static var isEnabled: Bool {
        #if DEBUG
        return true
        #else
        return ServerConfig.shared.bool("enable_shelf_prep", default: false)
        #endif
    }

    /// DEBUG only: `-shelfSample` runs the whole feature on in-memory sample
    /// questions, so screenshots never read or write a real block. The same
    /// switch can be set as a default (`defaults write <bundle> shelfSample -bool YES`)
    /// for tools that launch the app without arguments.
    static var usesSampleData: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-shelfSample")
            || UserDefaults.standard.bool(forKey: "shelfSample")
        #else
        return false
        #endif
    }

    static var backend: ShelfBackend {
        #if DEBUG
        if usesSampleData { return SampleShelfBackend.shared }
        #endif
        return LiveShelfBackend.shared
    }

    /// Postgres timestamps ("2026-12-14T15:32:00.123456+00:00") to Date.
    static func date(_ s: String?) -> Date? {
        guard var s, !s.isEmpty else { return nil }
        if let dot = s.firstIndex(of: "."),
           let end = s[dot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
            s.removeSubrange(dot..<end)
        }
        if s.count >= 19, s[s.index(s.startIndex, offsetBy: 10)] == " " {
            s.replaceSubrange(s.index(s.startIndex, offsetBy: 10)...s.index(s.startIndex, offsetBy: 10), with: "T")
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

// MARK: - Live (Supabase)

@MainActor
final class LiveShelfBackend: ShelfBackend {
    static let shared = LiveShelfBackend()
    private var client: SupabaseClient { AccountManager.shared.supabase }

    private func uid() throws -> String {
        guard let id = AccountManager.shared.userID ?? client.auth.currentSession?.user.id.uuidString.lowercased() else {
            throw ShelfServiceError.notSignedIn
        }
        return id
    }

    func bank(_ exam: ShelfExam) async throws -> ShelfBank {
        try await client.rpc("shelf_bank", params: ["p_exam": AnyJSON.string(exam.rawValue)]).execute().value
    }

    func history(_ exam: ShelfExam) async throws -> [ShelfHistoryRow] {
        try await client.from("shelf_answers")
            .select("question_id, clerkship, topic, selected, is_correct, marked, time_sec, answered_at, created_at")
            .eq("user_id", value: try uid())
            .eq("exam", value: exam.rawValue)
            .order("created_at", ascending: true)
            .limit(20000)
            .execute()
            .value
    }

    func blocks(_ exam: ShelfExam) async throws -> [ShelfBlockSummary] {
        try await client.from("shelf_blocks")
            .select("id, clerkship, exam, scope, mode, kind, question_ids, status, correct_count, created_at, current_index")
            .eq("user_id", value: try uid())
            .eq("exam", value: exam.rawValue)
            .order("created_at", ascending: false)
            .limit(50)
            .execute()
            .value
    }

    private struct PrefRow: Codable { let drills_enabled: Bool }
    private struct PrefWrite: Encodable { let user_id: String; let drills_enabled: Bool; let updated_at: String }

    func drillsEnabled() async throws -> Bool {
        let rows: [PrefRow] = try await client.from("shelf_prefs")
            .select("drills_enabled").eq("user_id", value: try uid()).limit(1).execute().value
        return rows.first?.drills_enabled ?? false
    }

    func setDrillsEnabled(_ on: Bool) async throws -> Bool {
        try await client.from("shelf_prefs")
            .upsert(PrefWrite(user_id: try uid(), drills_enabled: on, updated_at: ISO8601DateFormatter().string(from: Date())),
                    onConflict: "user_id")
            .execute()
        return on
    }

    private struct ResourceRow: Codable { let resources: [String] }
    private struct ResourceWrite: Encodable { let user_id: String; let resources: [String]; let updated_at: String }

    func step1Resources() async throws -> [String] {
        let rows: [ResourceRow] = try await client.from("step1_guide_progress")
            .select("resources").eq("user_id", value: try uid()).limit(1).execute().value
        return rows.first?.resources ?? []
    }

    func saveStep1Resources(_ keys: [String]) async throws -> [String] {
        let allowed = Set(ShelfCatalog.step1Resources.map(\.key))
        var clean: [String] = []
        for k in keys where allowed.contains(k) && !clean.contains(k) { clean.append(k) }
        try await client.from("step1_guide_progress")
            .upsert(ResourceWrite(user_id: try uid(), resources: clean, updated_at: ISO8601DateFormatter().string(from: Date())),
                    onConflict: "user_id")
            .execute()
        return clean
    }

    func createBlock(id: UUID, exam: ShelfExam, clerkship: String, scope: ShelfScope, mode: String, kind: String, questionIDs: [String]) async throws -> ShelfCreateResult {
        try await client.rpc("shelf_create_block", params: [
            "p_block_id": AnyJSON.string(id.uuidString.lowercased()),
            "p_exam": .string(exam.rawValue),
            "p_clerkship": .string(clerkship),
            "p_scope": .object(["discipline": .string(scope.discipline ?? ""), "system": .string(scope.system ?? "")]),
            "p_mode": .string(mode),
            "p_kind": .string(kind),
            "p_question_ids": .array(questionIDs.map { AnyJSON.string($0) }),
        ]).execute().value
    }

    func load(_ blockID: String) async throws -> ShelfLoad {
        try await client.rpc("shelf_block_load", params: ["p_block_id": AnyJSON.string(blockID)]).execute().value
    }

    func save(blockID: String, item: [String: AnyJSON], index: Int, elapsed: Int, submit: Bool) async throws -> ShelfSaveResult {
        try await client.rpc("shelf_save_item", params: [
            "p_block_id": AnyJSON.string(blockID),
            "p_item": .object(item),
            "p_index": .integer(index),
            "p_elapsed": .integer(elapsed),
            "p_submit": .bool(submit),
        ]).execute().value
    }

    func finish(blockID: String, action: String, index: Int, elapsed: Int) async throws -> ShelfFinishResult {
        try await client.rpc("shelf_block_finish", params: [
            "p_block_id": AnyJSON.string(blockID),
            "p_action": .string(action),
            "p_index": .integer(index),
            "p_elapsed": .integer(elapsed),
        ]).execute().value
    }
}
