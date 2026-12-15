//
//  WebParityPreview.swift
//  Rounds
//
//  DEBUG only. `-parityPreview <screen>` opens one of the web-parity screens
//  in a dismissible sheet, filled with sample case history kept in memory.
//  Nothing is saved to the phone's store, synced, or sent: design screenshots
//  without playing real cases against production.
//
//    history      Case History (tap Daily for the filter and Past Dailies row)
//    detail       a missed past case with a sample debrief
//    scripts      Illness Scripts, A–Z with played / missed badges
//    search       Illness Scripts searching `-parityQuery` (default "jaundice")
//    pastDailies  the past-daily calendar
//    report       Report a problem (sending is a dry run in the simulator)
//    leaderboard  a made-up leaderboard; pick a case with `-leaderboardSample`
//                 (see LeaderboardSample.swift). No real players' names.
//

#if DEBUG
import SwiftUI
import SwiftData

struct WebParityPreview: View {
    static var screen: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-parityPreview"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    static var requested: Bool { screen != nil }

    @State private var container: ModelContainer?
    @State private var sample: [CaseHistoryEntry] = []

    var body: some View {
        Group {
            if let container {
                content.modelContainer(container)
            } else {
                ProgressView()
            }
        }
        .task {
            if IllnessLibraryStore.shared.catalog.isEmpty { await IllnessLibraryStore.shared.refreshCatalog() }
            build()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch Self.screen ?? "" {
        case "detail":
            if let missed = sample.first(where: { !$0.wasCorrect }) {
                CaseHistoryDetailView(entry: missed, latestPlay: missed, debriefPreview: .sample)
            }
        case "scripts":
            IllnessScriptsView()
        case "search":
            IllnessScriptsView(initialQuery: UserDefaults.standard.string(forKey: "parityQuery") ?? "jaundice")
        case "pastDailies":
            PastDailyPickerView()
        case "report":
            if let first = sample.first {
                ReportCaseSheet(caseID: first.caseID, caseTitle: first.diagnosis)
            }
        case "leaderboard":
            LeaderboardSamplePreview(sample: LeaderboardSample.fromLaunchArguments ?? .joined)
        default:
            CaseHistoryView()
        }
    }

    /// Six plays of cases that have an illness script, so the badges show:
    /// alternating solved and missed, two of them dailies, over the last week.
    private func build() {
        guard let made = try? ModelContainer(
            for: CaseHistoryEntry.self, MissedItem.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ) else { return }

        let scripted = Set(IllnessLibraryStore.shared.catalog.map { IllnessScriptStatus.key($0.condition) })
        let cases = CaseStore.shared.cases
        let picks = Array(cases.filter { scripted.contains(IllnessScriptStatus.key($0.diagnosis)) }.prefix(6))
        let chosen = picks.isEmpty ? Array(cases.prefix(6)) : picks

        var made_: [CaseHistoryEntry] = []
        for (i, c) in chosen.enumerated() {
            let won = i % 2 == 0
            let entry = CaseHistoryEntry(
                caseID: c.id, diagnosis: c.diagnosis, category: c.category, difficulty: c.difficulty,
                wasCorrect: won, guessCount: won ? 2 : 5, score: won ? 350 : 0, hintsUsed: won ? 2 : 5,
                guesses: won ? ["Cholangitis", c.diagnosis] : ["Cholangitis", "Hepatitis A", "Gallstones", "Pancreatitis", "Cholecystitis"],
                wasDailyCase: i < 2
            )
            entry.playedAt = Calendar.current.date(byAdding: .day, value: -i, to: Date()) ?? Date()
            made.mainContext.insert(entry)
            made_.append(entry)
        }
        sample = made_
        container = made
    }
}
#endif
