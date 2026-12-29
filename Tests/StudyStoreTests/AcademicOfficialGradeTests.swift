import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class AcademicOfficialGradeTests: XCTestCase {
    private let f = AcademicFixture()

    func testPublishedLettersDoNotInventPercentagesOrDuplicateAWeight() throws {
        var data = f.record
        data.assessments = [f.task(.graded, 100)]
        let csv = Data("title,credits,mark,percent\n历史课程甲,2,B,\n历史课程乙,1,,65\n".utf8)
        let format = AcademicTransfer.transcript
        let plan = try format.preview(csv, into: data, termID: f.term.id)
        XCTAssertEqual(plan.transcript?.previousGPA, 4)
        XCTAssertEqual(plan.transcript?.resultingGPA, 2.75)
        XCTAssertEqual(plan.generated, 2)
        try plan.apply(to: &data)
        XCTAssertEqual(data.assessments.count, 1)
        let transcript = AcademicTranscript(record: data, school: f.school, termID: f.term.id)
        XCTAssertEqual(transcript.rows.count, 3)
        XCTAssertFalse(transcript.provisional)
        XCTAssertNil(transcript.rows[1].percent)
        XCTAssertEqual(transcript.rows[1].band?.mark, "B")
        XCTAssertEqual(transcript.rows[2].percent, 65)
        XCTAssertEqual(transcript.rows[2].band?.mark, "D")
        XCTAssertEqual(transcript.credits, 4)

        // Missing IDs cannot be used to silently merge repeated titles.
        XCTAssertThrowsError(try format.preview(csv, into: data, termID: f.term.id))
        let official = try format.export(data, termID: f.term.id)
        let repeated = try format.preview(official, into: data, termID: f.term.id)
        XCTAssertEqual(repeated.unchanged, 2)
        XCTAssertEqual(repeated.added, 0)
        XCTAssertEqual(repeated.result, data)
        let outgoing = String(decoding: official, as: UTF8.self)
        XCTAssertFalse(outgoing.contains(f.course.id.uuidString))
        XCTAssertThrowsError(
            try format.preview(
                Data(outgoing.replacingOccurrences(of: "\"B\"", with: "\"A\"").utf8),
                into: data, termID: f.term.id))
    }

    func testHistoricalGradeOverridesGPAOnlyAndCanBeRemovedToResumeScheduling() throws {
        var data = f.record
        data.courses[0].officialGrade = .init(percent: 92, mark: "C")
        data.assessments = [f.task(.graded, 85), f.task(.notSubmitted)]
        data.availability = [.init(weekday: 2, startMinute: 600, endMinute: 700)]
        let record = AcademicTranscript(record: data, school: f.school)
        XCTAssertEqual(record.gpa, 2)
        XCTAssertFalse(record.provisional)
        XCTAssertEqual(record.rows.first?.grade.current, 85)
        XCTAssertEqual(record.rows.first?.percent, 92)
        XCTAssertEqual(record.rows.first?.band?.mark, "C")
        XCTAssertTrue(
            try AcademicPlan(
                record: data, now: f.start, days: 1, blockMinutes: 20, calendar: f.calendar
            ).proposed.isEmpty)
        data.courses[0].officialGrade = nil
        XCTAssertEqual(AcademicTranscript(record: data, school: f.school).gpa, 3)
        XCTAssertFalse(
            try AcademicPlan(
                record: data, now: f.start, days: 1, blockMinutes: 20, calendar: f.calendar
            ).proposed.isEmpty)
        let archive = try AcademicTransfer.archive.export(data)
        XCTAssertFalse(String(decoding: archive, as: UTF8.self).contains("officialGrade"))
        XCTAssertEqual(try AcademicTransfer.archive.preview(archive, into: .init()).result, data)
    }

    func testOfficialCSVRejectsWrongSchoolAndInvalidOrConflictingIdentity() throws {
        let format = AcademicTransfer.transcript
        let examples = [
            "title,credits,percent\nA,1,101",
            "title,credits,mark\nA,1,B+",
            "title,credits,mark\nA,-1,A",
            "title,credits,mark\nA,1,",
            "title,mark\nA,A",
            "title,credits,mark\nA,1,B\na,2,A",
            "school,title,credits,mark\n外校,A,1,B",
            "term,title,credits,mark\n下学期,A,1,B",
            "title,credits,mark,id\nA,1,B,\(f.course.id)",
            "title,credits,percent,id\nB,1,80,\(f.school.id)",
        ]
        for text in examples {
            XCTAssertThrowsError(try format.preview(Data(text.utf8), into: f.record, termID: f.term.id), text)
        }
        XCTAssertThrowsError(try format.preview(Data(examples[0].utf8), into: f.record))
        XCTAssertThrowsError(try format.export(f.record))
    }
}
