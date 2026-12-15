//
//  LeaderboardSample.swift
//  Rounds
//
//  DEBUG only. Made-up boards for design screenshots and SwiftUI previews,
//  so nobody has to open the live leaderboard (real players' names) to check
//  how it looks. While a sample is set, LeaderboardManager serves these rows
//  and never calls the server.
//
//  In the simulator: `-parityPreview leaderboard -leaderboardSample <scenario>`
//
//    joined       on the board at #7, with year and school groups (default)
//    notJoined    the join card and a full board
//    first        joined and #1
//    empty        nobody has scored yet
//    failed       the board didn't load
//    nameProblem  joined, but the server refused the name
//

#if DEBUG
import SwiftUI
import SwiftData

enum LeaderboardSample: String {
    case joined, notJoined, first, empty, failed, nameProblem

    /// The scenario asked for on the command line, if any.
    static var fromLaunchArguments: LeaderboardSample? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-leaderboardSample") else { return nil }
        return i + 1 < args.count ? LeaderboardSample(rawValue: args[i + 1]) ?? .joined : .joined
    }

    var isJoined: Bool { self != .notJoined }

    static let myName = "You (sample)"
    static let mySchool = "Sample School of Medicine"

    /// Invented handles and schools: none of these is a real player.
    private static let others: [(String, String)] = [
        ("MurmurMaven", "Example University SOM"),
        ("ZebraHunter", "Placeholder College of Medicine"),
        ("QBankQueen", "Sample School of Medicine"),
        ("SaddleNose", "Example University SOM"),
        ("LupusLurker", "Demo State COM"),
        ("AnkiAddict", "Placeholder College of Medicine"),
        ("TachyCardia", "Sample School of Medicine"),
        ("PinkPuffer", "Demo State COM"),
        ("BlueBloater", "Example University SOM"),
        ("CrackleCraft", "Placeholder College of Medicine"),
        ("HeartSounds", "Demo State COM"),
    ]

    func rows(_ board: LeaderboardBoard) -> [BoardRow] {
        if self == .empty || self == .failed { return [] }
        let myRank = self == .first ? 1 : self.isJoined && self != .nameProblem ? 7 : nil
        let base = board == .allTime ? 48_000 : board.isRapid ? 2_400 : board == .week ? 3_900 : 1_150
        var rows: [BoardRow] = []
        var others = Self.others.makeIterator()
        for rank in 1...10 {
            // Ranks 2 and 3 tie, so the podium shows two silver medals.
            let shownRank = rank == 3 ? 2 : rank
            let score = base - (shownRank - 1) * base / 14
            if rank == myRank {
                rows.append(BoardRow(rank: shownRank, displayName: Self.myName, schoolName: Self.mySchool, score: score, isMe: true))
            } else if let (name, school) = others.next() {
                rows.append(BoardRow(rank: shownRank, displayName: name, schoolName: school, score: score, isMe: false))
            }
        }
        return rows
    }

    var myEntry: MyLeaderboardEntry? {
        guard isJoined else { return nil }
        return MyLeaderboardEntry(
            displayName: self == .nameProblem ? "" : Self.myName,
            schoolID: "sample_som",
            schoolName: Self.mySchool,
            visibility: "global"
        )
    }

    var nameProblem: LeaderboardWriteError? {
        self == .nameProblem ? .nameTaken : nil
    }

    /// An in-memory store holding the local profile when the scenario is joined.
    @MainActor
    func container() -> ModelContainer? {
        guard let made = try? ModelContainer(
            for: LeaderboardProfile.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ) else { return nil }
        if isJoined {
            made.mainContext.insert(LeaderboardProfile(
                displayName: Self.myName, schoolID: "sample_som", schoolName: Self.mySchool,
                state: "CA", visibilityLevel: .global
            ))
        }
        return made
    }
}

/// LeaderboardView on a sample board, in its own in-memory store.
struct LeaderboardSamplePreview: View {
    let sample: LeaderboardSample
    @State private var container: ModelContainer?

    var body: some View {
        Group {
            if let container {
                LeaderboardView().modelContainer(container)
            } else {
                ProgressView()
            }
        }
        .task {
            LeaderboardManager.shared.useSample(sample)
            container = sample.container()
        }
    }
}
#endif
