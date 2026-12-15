//
//  RemoteChangelogTests.swift
//  RoundsTests
//
//  What's New from the web admin (`changelog_entries`): which rows the sheet
//  shows, for which app version.
//

import Testing
import Foundation
@testable import Rounds

struct RemoteChangelogTests {

    private func row(_ version: String, _ title: String, _ body: String = "Body", at published: String? = nil) -> RemoteChangelogEntry {
        RemoteChangelogEntry(version: version, title: title, body: body, publishedAt: published)
    }

    @Test func showsTheNewestVersionWithEveryRowForItInPublishedOrder() {
        let notes = RemoteChangelog.notes(from: [
            row("1.6", "Second", at: "2026-12-10T10:00:00+00:00"),
            row("1.5.0", "Rapid Fire", at: "2026-11-14T07:32:51+00:00"),
            row("1.6.0", "First", at: "2026-12-09T10:00:00+00:00"),
        ], appVersion: "1.6")
        #expect(notes?.features.map(\.title) == ["First", "Second"])
        #expect(notes?.features.map(\.icon) == ["sparkles", "star.fill"])
    }

    @Test func notesWrittenAheadOfAReleaseWaitForThePhoneToHaveIt() {
        let entries = [row("1.5.0", "Rapid Fire"), row("1.7", "Not out yet")]
        #expect(RemoteChangelog.notes(from: entries, appVersion: "1.6")?.version == "1.5.0")
        #expect(RemoteChangelog.notes(from: entries, appVersion: "1.7")?.version == "1.7")
        #expect(RemoteChangelog.notes(from: [row("1.7", "Not out yet")], appVersion: "1.6") == nil)
    }

    @Test func skipsRowsWithNoVersionOrTitle() {
        #expect(RemoteChangelog.notes(from: [row("", "Blank"), row("1.6", "  ")], appVersion: "1.6") == nil)
        #expect(RemoteChangelog.notes(from: [], appVersion: "1.6") == nil)
    }

    @Test func versionsCompareByNumberNotText() {
        let notes = RemoteChangelog.notes(from: [row("1.9", "Nine"), row("1.10", "Ten")], appVersion: "1.10")
        #expect(notes?.version == "1.10")
        #expect(RemoteChangelog.sameVersion("1.6", "1.6.0"))
        #expect(!RemoteChangelog.sameVersion("1.6", "1.6.1"))
    }

    @Test func markdownListsBecomeBulletsAndBoldStaysForTheRow() {
        let text = RemoteChangelog.plainText(fromMarkdown: "Two things:\r\n- **Faster** cases\n* Fixes\n\n\n\nThanks")
        #expect(text == "Two things:\n• **Faster** cases\n• Fixes\n\nThanks")
    }

    @Test func decodesTheServerColumns() throws {
        let json = #"[{"version":"1.5.0","title":"Rapid Fire","body":"New mode.","published_at":"2026-11-14T07:32:51.412+00:00"}]"#
        let rows = try JSONDecoder().decode([RemoteChangelogEntry].self, from: Data(json.utf8))
        #expect(rows.first?.publishedAt == "2026-11-14T07:32:51.412+00:00")
        #expect(RemoteChangelog.notes(from: rows, appVersion: "1.6")?.features.first?.description == "New mode.")
    }
}
