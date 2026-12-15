//
//  FacultyAssignmentTitleTests.swift
//  RoundsTests
//
//  An assigned case must not show its diagnosis before the player has played
//  it: the diagnosis is the answer. Same cases as rounds-web
//  scripts/faculty-assignments.test.ts ("players never see an unplayed case
//  assignment's diagnosis").
//

import Testing
import Foundation
@testable import Rounds

@MainActor
struct FacultyAssignmentTitleTests {

    @Test func unplayedCaseHidesDiagnosis() {
        #expect(FacultyAssignment.displayTitle(kind: .case, status: .open, serverTitle: "Aortic Stenosis", caseNumber: 1) == "Assigned case 1")
        #expect(FacultyAssignment.displayTitle(kind: .case, status: .done, serverTitle: "Aortic Stenosis", caseNumber: 1) == "Aortic Stenosis")
        #expect(FacultyAssignment.displayTitle(kind: .case, status: .late, serverTitle: "Aortic Stenosis", caseNumber: 2) == "Aortic Stenosis")
        #expect(FacultyAssignment.displayTitle(kind: .topic, status: .open, serverTitle: "Cardiology", caseNumber: 1) == "Cardiology")
    }

    @Test func mappingNumbersCasesInServerOrder() {
        typealias Row = StudyProfileStore.AssignmentRow
        let rows = [
            Row(id: "a", kind: "case", case_id: UUID().uuidString, topic: nil, title: "Aortic Stenosis", due_on: "2026-12-15", status: "open"),
            Row(id: "b", kind: "topic", case_id: nil, topic: "Renal", title: "Renal", due_on: "2026-12-16", status: "open"),
            Row(id: "c", kind: "case", case_id: UUID().uuidString, topic: nil, title: "Mitral Stenosis", due_on: "2026-12-17", status: "done"),
            Row(id: "d", kind: "case", case_id: UUID().uuidString, topic: nil, title: "Assigned case 3", due_on: "2026-12-18", status: "open"),
        ]
        let mapped = StudyProfileStore.mapAssignments(rows)
        #expect(mapped.map(\.title) == ["Assigned case 1", "Renal", "Mitral Stenosis", "Assigned case 3"])
        #expect(mapped[0].topic == "")
        #expect(mapped[1].topic == "Renal")
    }
}
