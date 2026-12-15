//
//  PastDailies.swift
//  Rounds
//
//  Play any earlier day's Daily Case (Pro), as the web does at
//  /app/play/daily?day=YYYY-MM-DD. Reached from Case History → Daily, so it
//  adds no card or tab.
//
//  Same rules as the web:
//  - The case comes from `daily_case_for(p_day)`, the server function the web
//    calls, so both apps serve the same case for a day.
//  - Only past days: today's daily is the home screen's, and future days
//    would hand out tomorrow's answer.
//  - It's Pro, like the rest of the case library (web: requireProOrRedirect
//    'library'), following the admin paywall switch via `isProUser`.
//  - The play is saved as an ordinary library play (`play_mode` "archive",
//    not a daily): it doesn't touch the streak or today's daily.
//

import SwiftUI
import SwiftData
import Supabase

// MARK: - Play mode tag

private struct ArchiveDayKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// Set on a GameView opened from Past Dailies: the day ("2026-12-09") the
    /// case was scheduled. GameView then records `play_mode` "archive", the
    /// web's name for the same thing.
    var archiveDay: String? {
        get { self[ArchiveDayKey.self] }
        set { self[ArchiveDayKey.self] = newValue }
    }
}

// MARK: - Loader

@MainActor
enum PastDailies {
    /// `daily_case_for` returns the case row in the shape the library uses.
    static func fetchCase(for day: String) async throws -> MedicalCase? {
        let rows: [CaseRecord] = try await AccountManager.shared.supabase
            .rpc("daily_case_for", params: ["p_day": day])
            .execute()
            .value
        guard let row = rows.first else { return nil }
        // Prefer the copy already in the library, so names and alternative
        // spellings match everything else on the phone.
        if let id = UUID(uuidString: row.id),
           let local = CaseStore.shared.cases.first(where: { $0.id == id }) {
            return local
        }
        return row.makeCase()
    }

    private struct DayRow: Decodable, Sendable { let day: String }

    /// The first scheduled day, so the calendar doesn't page back forever.
    static func firstScheduledDay() async -> Date? {
        do {
            let rows: [DayRow] = try await AccountManager.shared.supabase
                .from("daily_cases")
                .select("day")
                .order("day", ascending: true)
                .limit(1)
                .execute()
                .value
            guard let first = rows.first?.day else { return nil }
            return date(fromKey: first)
        } catch {
            return nil
        }
    }

    static func date(fromKey key: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: key)
    }
}

// MARK: - Picker

struct PastDailyPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \CaseHistoryEntry.playedAt, order: .reverse) private var history: [CaseHistoryEntry]

    private static var yesterday: Date {
        Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date())) ?? Date()
    }

    @State private var selectedDay: Date = PastDailyPickerView.yesterday
    @State private var earliest: Date = Calendar.current.date(byAdding: .year, value: -2, to: Date()) ?? Date()
    @State private var phase: Phase = .idle
    @State private var caseToPlay: MedicalCase?
    @State private var showingGame = false
    @State private var showingPaywall = false

    private enum Phase: Equatable { case idle, loading, nothingScheduled, failed }

    private var subscriptionManager: SubscriptionManager { SubscriptionManager.shared }
    private var dayKey: String { CaseStore.dayKey(selectedDay) }

    /// The daily the player already played on that day, if any (any device,
    /// once synced).
    private var playedThatDay: CaseHistoryEntry? {
        history.first { $0.wasDailyCase && Calendar.current.isDate($0.playedAt, inSameDayAs: selectedDay) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    DatePicker("Day", selection: $selectedDay, in: earliest...Self.yesterday, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .tint(.orange)
                        .padding(.horizontal, 8)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                        .onChange(of: selectedDay) { _, _ in phase = .idle }

                    dayCard
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Past Dailies")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } }
            }
            .navigationDestination(isPresented: $showingGame) {
                if let caseToPlay {
                    GameView(medicalCase: caseToPlay, isDailyCase: false, caseContext: .category(caseToPlay.category))
                        .environment(\.archiveDay, dayKey)
                }
            }
            .sheet(isPresented: $showingPaywall) { RoundsPaywallView() }
            .task {
                if let first = await PastDailies.firstScheduledDay(), first < Self.yesterday {
                    earliest = first
                }
            }
        }
    }

    private var dayCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selectedDay.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                .font(.system(.headline, design: .rounded))

            if let played = playedThatDay {
                Label(played.wasCorrect ? "You solved this day's case" : "You played this day's case",
                      systemImage: played.wasCorrect ? "checkmark.circle.fill" : "arrow.counterclockwise.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(played.wasCorrect ? .green : .orange)
            }

            switch phase {
            case .nothingScheduled:
                Text("No case was scheduled for that day.")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .failed:
                Text("Couldn't load that day's case. Check your connection and try again.")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .idle, .loading:
                EmptyView()
            }

            Button {
                play()
            } label: {
                HStack {
                    if phase == .loading { ProgressView().tint(.white) }
                    Text(playedThatDay == nil ? "Play this case" : "Play it again")
                        .font(.system(.body, design: .rounded).weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .foregroundStyle(.white)
                .background(LinearGradient(colors: [.orange, .pink], startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(phase == .loading)
            .accessibilityIdentifier("pastDailies.play")

            Text("Counts as a regular case, not a daily: your streak doesn't change.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func play() {
        guard subscriptionManager.isProUser else { showingPaywall = true; return }
        phase = .loading
        let day = dayKey
        Task {
            do {
                if let found = try await PastDailies.fetchCase(for: day) {
                    caseToPlay = found
                    phase = .idle
                    showingGame = true
                    AnalyticsManager.shared.track("past_daily_opened", properties: ["day": day, "platform": "ios"])
                } else {
                    phase = .nothingScheduled
                }
            } catch {
                phase = .failed
            }
        }
    }
}

#Preview {
    PastDailyPickerView()
}
