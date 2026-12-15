//
//  GameModesView.swift
//  Rounds
//
//  Hub for alternative game modes. Case Connections is live; more coming.
//
//  `NewGameModes.marked` lists the modes announced as new. While any of them
//  is switched on and not yet played on this device, the Play tab's Game
//  Modes entry and that mode's card here show a "New" tag.
//

import SwiftUI

// MARK: - "New" tag

/// The modes on this screen, as the "New" tag counts plays of them.
enum GameMode: String, CaseIterable, Sendable {
    case connections, differential, rapidFire

    /// The mode's `app_config` switch. Connections and the Differential
    /// Challenge have none, so they are always on.
    @MainActor var isEnabled: Bool {
        switch self {
        case .connections, .differential: return true
        case .rapidFire: return ServerConfig.shared.rapidFireEnabled
        }
    }
}

/// Which "new" modes this device has played. A mode counts as played when a
/// game of it finishes (its result is recorded), not when its screen opens.
@MainActor
@Observable
final class NewGameModes {
    static let shared = NewGameModes()

    /// The modes announced as new in this version. To announce another one,
    /// add it here; drop a mode once it's no longer news.
    static let marked: [GameMode] = [.rapidFire]

    private static let playedKey = "gameModes.played.v1"
    private(set) var played: Set<String>

    private init() {
        played = Set(UserDefaults.standard.stringArray(forKey: Self.playedKey) ?? [])
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-resetNewGameModes") { played = [] }
        #endif
    }

    /// Marked new, switched on, and not played here yet.
    func isNew(_ mode: GameMode) -> Bool {
        Self.marked.contains(mode) && mode.isEnabled && !played.contains(mode.rawValue)
    }

    /// True while the Play tab's Game Modes entry should carry the tag.
    var hasUnplayed: Bool { Self.marked.contains { isNew($0) } }

    func markPlayed(_ mode: GameMode) {
        guard !played.contains(mode.rawValue) else { return }
        played.insert(mode.rawValue)
        UserDefaults.standard.set(played.sorted(), forKey: Self.playedKey)
    }
}

/// The small "NEW" capsule, on the Play tab entry and on a mode's card.
struct NewTag: View {
    /// White on the Play tab's blue→purple entry; gradient elsewhere.
    var onGradient = false

    var body: some View {
        Text("NEW")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .tracking(0.5)
            .foregroundStyle(onGradient ? AnyShapeStyle(Color.purple) : AnyShapeStyle(Color.white))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(onGradient
                    ? AnyShapeStyle(Color.white)
                    : AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)))
            )
            .accessibilityLabel("New")
    }
}

struct GameModesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showingConnections = false
    @State private var showingDDxChallenge = false
    @State private var showingRapidFire = false
    @State private var showingHospital = false

    private var newModes: NewGameModes { NewGameModes.shared }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color.blue.opacity(0.1), Color.purple.opacity(0.1)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        GameModeCard(
                            icon: "square.grid.2x2.fill",
                            title: "Case Connections",
                            subtitle: "Group 16 terms into 4 clinical concepts",
                            colors: [.blue, .purple],
                            status: .available,
                            isNew: newModes.isNew(.connections)
                        ) { showingConnections = true }

                        GameModeCard(
                            icon: "list.bullet.rectangle.portrait.fill",
                            title: "Differential Challenge",
                            subtitle: "Read a case, pick your differential, don't miss the dangerous causes",
                            colors: [.teal, .green],
                            status: .available,
                            isNew: newModes.isNew(.differential)
                        ) { showingDDxChallenge = true }

                        // Behind the shared `enable_rapid_fire` switch; DEBUG always on.
                        GameModeCard(
                            icon: "bolt.fill",
                            title: "Rapid Fire",
                            subtitle: "Beat the clock on quick-fire diagnoses",
                            colors: [.orange, .pink],
                            status: GameMode.rapidFire.isEnabled ? .available : .comingSoon,
                            isNew: newModes.isNew(.rapidFire)
                        ) { showingRapidFire = true }

                        // Rounds Hospital (beta), the web game in a native shell.
                        // Behind `enable_ios_hospital`; DEBUG always on (HospitalBeta.swift).
                        if HospitalBeta.isEnabled {
                            GameModeCard(
                                icon: "cross.case.fill",
                                title: "Rounds Hospital",
                                subtitle: "Run your own hospital: work up, treat and discharge patients",
                                colors: [.indigo, .purple],
                                status: .available,
                                badge: "BETA"
                            ) { showingHospital = true }
                        }

                        GameModeCard(
                            icon: "testtube.2",
                            title: "Lab Values",
                            subtitle: "Match findings to the right lab panel",
                            colors: [.mint, .cyan],
                            status: .comingSoon
                        )

                        GameModeCard(
                            icon: "photo.stack.fill",
                            title: "Image Rounds",
                            subtitle: "Read the scan, name the diagnosis",
                            colors: [.indigo, .blue],
                            status: .comingSoon
                        )

                        Text("More modes are on the way. Have an idea? Send us feedback!")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 8)
                            .padding(.horizontal, 24)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Game Modes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $showingConnections) {
                ConnectionsGameView()
            }
            .fullScreenCover(isPresented: $showingDDxChallenge) {
                DDxChallengeView()
            }
            .fullScreenCover(isPresented: $showingRapidFire) {
                RapidFireView()
            }
            .fullScreenCover(isPresented: $showingHospital) {
                HospitalBetaView()
            }
            // A Rapid Fire run that couldn't save is retried here too.
            .task {
                await RapidFireSaver.shared.flushPending()
                await GameContentStore.shared.refreshDDx()
            }
        }
    }
}

// MARK: - Game mode card

private struct GameModeCard: View {
    enum Status { case available, comingSoon }

    let icon: String
    let title: String
    let subtitle: String
    let colors: [Color]
    let status: Status
    var badge: String? = nil
    var isNew = false
    var action: (() -> Void)? = nil

    var body: some View {
        Button {
            if status == .available { action?() }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 52, height: 52)
                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(.headline, design: .rounded))
                            .foregroundStyle(.primary)
                        if let badge {
                            Text(badge)
                                .font(.system(size: 9, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)))
                        }
                        if isNew { NewTag() }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer()

                if status == .available {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Text("SOON")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .opacity(status == .available ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .disabled(status != .available)
    }
}

#Preview {
    GameModesView()
}
