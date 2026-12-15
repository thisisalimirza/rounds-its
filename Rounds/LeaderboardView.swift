//
//  LeaderboardView.swift
//  Rounds
//
//  The leaderboard: Today / This Week / All Time / Rapid Fire boards, each for
//  everyone, your class year, or your school — the same boards as the web,
//  read from the same `web_leaderboard` function.
//
//  Anyone can browse. Joining (a name and a school) is what puts you on it,
//  and the invitation to join sits at the top until you do.
//

import SwiftUI
import SwiftData

struct LeaderboardView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Query private var profiles: [LeaderboardProfile]

    @AppStorage("leaderboardBoard") private var boardRaw: String = LeaderboardBoard.week.rawValue
    @AppStorage("leaderboardGroup") private var groupRaw: String = LeaderboardGroup.everyone.rawValue

    @State private var showingProfileSetup = false
    @State private var showingInvitePrompt = false
    @State private var joinedSchoolName: String = ""
    @State private var justJoined = false
    @State private var showingRename = false
    @State private var renameText = ""
    @State private var renameError: String?

    private let manager = LeaderboardManager.shared

    private var profile: LeaderboardProfile? { profiles.first }

    private var board: LeaderboardBoard { LeaderboardBoard(rawValue: boardRaw) ?? .week }

    /// The chosen group, falling back to Everyone when it isn't available
    /// (no year set, no school yet).
    private var group: LeaderboardGroup {
        let wanted = LeaderboardGroup(rawValue: groupRaw) ?? .everyone
        return manager.availableGroups(profile: profile).contains(wanted) ? wanted : .everyone
    }

    private var rows: [BoardRow] { manager.rows(board, group) ?? [] }
    private var top: [BoardRow] { rows.filter { $0.rank <= 50 } }
    private var me: BoardRow? { rows.first(where: \.isMe) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if profile == nil {
                        JoinHeroCard { showingProfileSetup = true }
                            .padding(.horizontal)
                            .transition(.scale.combined(with: .opacity))
                    } else if let problem = manager.nameProblem {
                        nameProblemBanner(problem)
                            .padding(.horizontal)
                    }

                    boardChips
                    if manager.availableGroups(profile: profile).count > 1 {
                        groupChips
                    }

                    headline
                        .padding(.horizontal)

                    content
                }
                .padding(.vertical, 12)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: profile == nil)
            }
            .background(
                LinearGradient(
                    colors: [Color.orange.opacity(0.08), Color.purple.opacity(0.06), Color(.systemBackground)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
            )
            .navigationTitle("Leaderboard")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(manager.isLoading(board, group))
                }
            }
            .refreshable { await reload() }
            .task { await initialLoad() }
            .onChange(of: boardRaw) { _, _ in Task { await manager.load(board, group) } }
            .onChange(of: groupRaw) { _, _ in Task { await manager.load(board, group) } }
            .sheet(isPresented: $showingProfileSetup, onDismiss: {
                // Presented from onDismiss rather than from the setup's
                // completion callback: that callback runs while the setup
                // sheet is still on screen, and SwiftUI drops a second sheet
                // presented then.
                if justJoined {
                    justJoined = false
                    showingInvitePrompt = true
                }
            }) {
                LeaderboardProfileSetupView { newProfile in
                    joinedSchoolName = newProfile.schoolName
                    justJoined = true
                    Task { await reload() }
                }
            }
            .sheet(isPresented: $showingInvitePrompt) {
                LeaderboardInvitePromptView(schoolName: joinedSchoolName)
                    .presentationDetents([.medium])
            }
            .alert("Pick a new name", isPresented: $showingRename) {
                TextField("Display name", text: $renameText)
                Button("Cancel", role: .cancel) { }
                Button("Save") { Task { await rename() } }
            } message: {
                Text(renameError ?? "2 to 20 characters. This is what everyone sees on the board.")
            }
        }
    }

    // MARK: - Loading

    private func initialLoad() async {
        #if DEBUG
        // A sample board: no analytics, no progress push, no server reads.
        if manager.sample != nil { await manager.load(board, group); return }
        #endif
        AnalyticsManager.shared.trackLeaderboardViewed(scope: "\(board.rawValue)/\(group.rawValue)", userRank: me?.rank)
        if manager.rows(board, group) == nil {
            await manager.load(board, group)
        }
        await manager.refreshMe(context: modelContext)
        // Today and This Week are summed from synced case history; make sure
        // the last game is up there before re-reading.
        await ProgressSyncManager.shared.pushIfPossible(force: true)
        await manager.load(board, group)
    }

    private func reload() async {
        await manager.refreshMe(context: modelContext)
        await manager.load(board, group)
    }

    private func rename() async {
        guard let profile else { return }
        do {
            try await manager.rename(profile, to: renameText, context: modelContext)
            renameError = nil
            await manager.load(board, group)
        } catch {
            renameError = (error as? LeaderboardWriteError)?.errorDescription ?? error.localizedDescription
            // Reopen with the reason in place.
            try? await Task.sleep(nanoseconds: 400_000_000)
            showingRename = true
        }
    }

    // MARK: - Chips

    private var boardChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LeaderboardBoard.allCases) { item in
                    ChipButton(
                        label: item.label,
                        icon: item.icon,
                        isSelected: item == board,
                        colors: [.orange, .pink]
                    ) {
                        boardRaw = item.rawValue
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 2)
        }
    }

    private var groupChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(manager.availableGroups(profile: profile)) { item in
                    ChipButton(
                        label: groupLabel(item),
                        icon: item.icon,
                        isSelected: item == group,
                        colors: [.blue, .purple]
                    ) {
                        groupRaw = item.rawValue
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 2)
        }
    }

    private func groupLabel(_ item: LeaderboardGroup) -> String {
        switch item {
        case .everyone: return "Everyone"
        case .year: return manager.schoolYear.map { "\($0.rawValue)s" } ?? "My Year"
        case .school:
            let name = manager.myEntry?.schoolName ?? profile?.schoolName ?? ""
            return name.isEmpty || name.count > 22 ? "My School" : name
        }
    }

    // MARK: - Headline

    private var headline: some View {
        HStack(alignment: .firstTextBaseline) {
            if let me {
                (Text("You're ")
                 + Text("#\(me.rank)").foregroundStyle(.orange).fontWeight(.heavy)
                 + Text(" \(groupPhrase) \(board.phrase)"))
                    .font(.system(.headline, design: .rounded))
                Spacer()
                Image(systemName: rankSymbol(me.rank))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(me.rank == 1 ? .yellow : .orange)
                    .accessibilityHidden(true)
            } else {
                Text(profile == nil ? "Who's on top \(board.phrase)" : joinedNotListedLine)
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func rankSymbol(_ rank: Int) -> String {
        switch rank {
        case 1: return "crown.fill"
        case 2...3: return "flame.fill"
        case 4...10: return "star.fill"
        default: return "chart.line.uptrend.xyaxis"
        }
    }

    /// Joined but not on this board yet: the board only lists scores above 0.
    private var joinedNotListedLine: String {
        switch board {
        case .allTime: return "Win a case to get on this board"
        case .today, .week: return "Win a case \(board.phrase) to get on this board"
        case .rapidDaily, .rapidRandom: return "Play Rapid Fire to get on this board"
        }
    }

    private var groupPhrase: String {
        switch group {
        case .everyone: return "overall"
        case .year: return manager.schoolYear.map { "among \($0.rawValue)s" } ?? "in your year"
        case .school: return "at your school"
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if manager.rows(board, group) == nil && manager.isLoading(board, group) {
            loadingView
        } else if manager.didFail(board, group) {
            messageCard(
                icon: "wifi.exclamationmark",
                title: "Leaderboard unavailable",
                body: "The rankings didn't load. Give it a moment and try again.",
                button: ("Try again", { Task { await reload() } })
            )
        } else if top.isEmpty {
            emptyState
        } else {
            VStack(spacing: 10) {
                if top.count >= 3 {
                    PodiumView(rows: Array(top.prefix(3)))
                        .padding(.horizontal)
                        .padding(.bottom, 4)
                }
                ForEach(top.count >= 3 ? Array(top.dropFirst(3)) : top) { row in
                    BoardRowView(row: row)
                }
                if let me, me.rank > 50 {
                    Text("• • •")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    BoardRowView(row: me)
                }
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if board.isRapid {
            messageCard(
                icon: "bolt.fill",
                title: "The top spot is open",
                body: "Nobody has scored \(board.phrase) yet. Rapid Fire is on getrounds.app for now — one run puts you on the board.",
                button: ("Play on the web", {
                    if let url = URL(string: AppLinks.website) { UIApplication.shared.open(url) }
                })
            )
        } else {
            messageCard(
                icon: "trophy.fill",
                title: "The top spot is open",
                body: board == .allTime
                    ? "Nobody's on this board yet. One solved case puts you on it."
                    : "Nobody has scored \(board.phrase) yet. One solved case puts you on the board.",
                button: ("Play a case", { dismiss() })
            )
        }
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Loading the rankings…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }

    private func messageCard(icon: String, title: String, body: String, button: (String, () -> Void)) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(height: 52)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.bold))
            Text(body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: button.1) {
                Text(button.0)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(LinearGradient(colors: [.orange, .pink], startPoint: .leading, endPoint: .trailing), in: Capsule())
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal)
    }

    private func nameProblemBanner(_ problem: LeaderboardWriteError) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "eye.slash.fill")
                .font(.title2)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("You're not showing on the board")
                    .font(.subheadline.weight(.bold))
                Text("“\(profile?.displayName ?? "")” didn't go through. \(problem.errorDescription ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Fix") {
                renameText = profile?.displayName ?? ""
                renameError = problem.errorDescription
                showingRename = true
            }
            .font(.subheadline.weight(.bold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding()
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.orange.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Join Hero

/// The way onto the board, at the top until the player joins.
private struct JoinHeroCard: View {
    let action: () -> Void
    @State private var bounce = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                // The owner's call: the trophy stays an emoji here, like the
                // podium medals. Everything else on the board is SF Symbols.
                Text("🏆")
                    .font(.system(size: 46))
                    .rotationEffect(.degrees(bounce ? -8 : 8))
                    .animation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true), value: bounce)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Join the Leaderboard")
                        .font(.system(.title3, design: .rounded).weight(.heavy))
                        .foregroundStyle(.white)
                    Text("Pick a name and your school. Takes 30 seconds.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                }
                Spacer(minLength: 0)
            }
            Button(action: action) {
                HStack {
                    Text("Claim my spot")
                    Image(systemName: "arrow.right")
                }
                .font(.headline)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(.white, in: RoundedRectangle(cornerRadius: 14))
            }
            .accessibilityIdentifier("leaderboard.join")
        }
        .padding(18)
        .background(
            LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
        .shadow(color: .pink.opacity(0.3), radius: 10, y: 5)
        .onAppear { bounce = true }
    }
}

// MARK: - Chip

private struct ChipButton: View {
    let label: String
    var icon: String? = nil
    let isSelected: Bool
    let colors: [Color]
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { action() }
        } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.caption) }
                Text(label)
                    .font(.subheadline.weight(isSelected ? .bold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Capsule().fill(isSelected
                               ? AnyShapeStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                               : AnyShapeStyle(Color(.systemGray5)))
            )
            .foregroundStyle(isSelected ? .white : .primary)
            .shadow(color: isSelected ? colors[0].opacity(0.35) : .clear, radius: 5, y: 2)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Podium

private struct PodiumView: View {
    let rows: [BoardRow]

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if rows.count == 3 {
                column(rows[1], height: 74)
                column(rows[0], height: 100)
                column(rows[2], height: 56)
            }
        }
    }

    // Medal and colour follow the rank, not the position: tied players share
    // a rank (the RPC uses rank()), so two can both be #2.
    private func column(_ row: BoardRow, height: CGFloat) -> some View {
        let medal = row.rank == 1 ? "🥇" : row.rank == 2 ? "🥈" : "🥉"
        let color: Color = row.rank == 1 ? .yellow : row.rank == 2 ? .gray : .orange
        return VStack(spacing: 6) {
            Text(medal).font(.system(size: 34))
            Text(row.displayName)
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(row.isMe ? .orange : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(row.schoolName.isEmpty ? " " : row.schoolName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [color.opacity(0.55), color.opacity(0.2)], startPoint: .top, endPoint: .bottom))
                    .frame(height: height)
                Text(row.score.formatted())
                    .font(.system(.callout, design: .rounded).weight(.heavy))
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
            if row.isMe {
                Text("You")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.orange, in: Capsule())
            }
        }
    }
}

// MARK: - Row

private struct BoardRowView: View {
    let row: BoardRow

    var body: some View {
        HStack(spacing: 12) {
            Text("\(row.rank)")
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(row.isMe ? .white : .secondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(row.isMe ? AnyShapeStyle(Color.orange) : AnyShapeStyle(Color(.systemGray5))))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.displayName)
                        .font(.headline)
                        .foregroundStyle(row.isMe ? .orange : .primary)
                        .lineLimit(1)
                    if row.isMe {
                        Text("You")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.orange, in: Capsule())
                    }
                }
                if !row.schoolName.isEmpty {
                    Text(row.schoolName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Text("\(row.score.formatted()) pts")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(row.isMe ? .orange : .primary)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(row.isMe ? Color.orange.opacity(0.12) : Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(row.isMe ? Color.orange.opacity(0.5) : .clear, lineWidth: 1.5)
        )
    }
}

// MARK: - Leaderboard Invite Prompt

/// Shown immediately after a user joins the leaderboard.
/// The pitch is self-interested: more classmates = a leaderboard worth competing on.
struct LeaderboardInvitePromptView: View {
    @Environment(\.dismiss) private var dismiss
    let schoolName: String

    @State private var showingShareSheet = false

    private var inviteText: String {
        """
        I just joined Rounds — a daily medical diagnosis game for med students. \
        Challenge me on the \(schoolName) leaderboard.
        Download it: \(AppLinks.appStoreShortURL)
        """
    }

    var body: some View {
        VStack(spacing: 24) {
            // Icon
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [.blue.opacity(0.15), .purple.opacity(0.15)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 80, height: 80)
                Image(systemName: "person.2.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.blue, .purple],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }

            VStack(spacing: 8) {
                Text("You're on the leaderboard!")
                    .font(.title3)
                    .fontWeight(.bold)
                    .multilineTextAlignment(.center)

                Text("A leaderboard is more fun when your whole class is competing. Invite classmates to \(schoolName) and actually fight for #1.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }

            // Invite button
            Button {
                showingShareSheet = true
                AnalyticsManager.shared.track("leaderboard_invite_tapped", properties: [
                    "school": schoolName
                ])
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "paperplane.fill")
                    Text("Invite Classmates")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    LinearGradient(
                        colors: [.blue, .purple],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .foregroundStyle(.white)
                .cornerRadius(12)
            }

            Button("Maybe later") {
                dismiss()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(28)
        .sheet(isPresented: $showingShareSheet) {
            ShareSheet(text: inviteText)
                .presentationDetents([.medium])
        }
    }
}

// MARK: - Preview

#if DEBUG
#Preview("Joined, #7") { LeaderboardSamplePreview(sample: .joined) }
#Preview("Not joined") { LeaderboardSamplePreview(sample: .notJoined) }
#Preview("#1") { LeaderboardSamplePreview(sample: .first) }
#Preview("Empty") { LeaderboardSamplePreview(sample: .empty) }
#Preview("Failed") { LeaderboardSamplePreview(sample: .failed) }
#Preview("Name refused") { LeaderboardSamplePreview(sample: .nameProblem) }
#endif
