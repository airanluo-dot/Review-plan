import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class AcademicTransferTests: XCTestCase {
    private let f = AcademicFixture()

    func testGradesAndTimetableRoundTripUnicodeQuotedFieldsAndFormulaGuard() throws {
        var data = f.record
        var task = f.task(.graded, 0)
        task.title = "=SUM(1,2)"
        task.note = "'literal\r\n保留 \" 原样"
        task.due = f.time(15).addingTimeInterval(0.12345)
        data.assessments = [task]
        var slot = AcademicSession(courseID: f.course.id, title: "@外语", start: f.time(90))
        slot.location = " A,1"
        data.sessions = [slot]
        let grades = try AcademicTransfer.grades.export(data)
        let timetable = try AcademicTransfer.timetable.export(data)
        XCTAssertTrue(String(decoding: grades, as: UTF8.self).contains("\"'=SUM(1,2)\""))
        XCTAssertTrue(String(decoding: timetable, as: UTF8.self).contains("\"'@外语\""))
        var output = f.record
        let preview = try AcademicTransfer.grades.preview(grades, into: output)
        XCTAssertEqual(preview.added, 1)
        try preview.apply(to: &output)
        let second = try AcademicTransfer.timetable.preview(timetable, into: output)
        try second.apply(to: &output)
        XCTAssertEqual(output, data)
        XCTAssertEqual(try AcademicTransfer.grades.preview(grades, into: output).unchanged, 1)
        XCTAssertThrowsError(try preview.apply(to: &output))
        output.assessments[0].score = 1
        XCTAssertThrowsError(try AcademicTransfer.grades.preview(grades, into: output))
    }

    func testCourseIDRequiredUnlessExplicitlyAssignedAndInvalidRowsRejectWholeFile() throws {
        let options = AcademicTransfer.grades
        let table = Data("\u{feff}title,score,possible\r\n测验,0,50\r\n项目,,100\r\n".utf8)
        XCTAssertThrowsError(try options.preview(table, into: f.record))
        let preview = try options.preview(table, into: f.record, fallbackCourseID: f.course.id)
        XCTAssertEqual(preview.added, 2)
        XCTAssertEqual(preview.generated, 2)
        let wrongCourse = Data("course,title,score\n另一门课,期中,90".utf8)
        XCTAssertThrowsError(try options.preview(wrongCourse, into: f.record, fallbackCourseID: f.course.id))
        XCTAssertEqual(preview.result.assessments.map(\.status), [.graded, .notSubmitted])
        XCTAssertEqual(preview.result.assessments.first?.score, 0)
        let invalid = [
            "title,title\nA,A", "title,bonus\nA,5", "title,score\nA,5\nB,-1", "title\n\"x",
            "title\n\"q\"x", "title,status\nA,made-up", "title,score\nA,NaN",
            "title,status,score\nA,exempt,0", "title,due\nA,2026-04-31T00:00:00Z",
            "title,due\nA,2026-01-01", "title,courseID\nA,not-a-uuid",
            "title,id\nA,\(f.school.id)\nB,\(f.school.id)", "title,score\nA", "title\u{0}\nA",
        ]
        for text in invalid {
            XCTAssertThrowsError(
                try options.preview(Data(text.utf8), into: f.record, fallbackCourseID: f.course.id), text)
        }
        XCTAssertThrowsError(
            try AcademicTransfer.timetable.preview(
                Data("title,start,minutes\nA,2026-12-31T15:00:00Z,-5".utf8), into: f.record,
                fallbackCourseID: f.course.id))
        XCTAssertThrowsError(
            try AcademicTransfer.timetable.preview(
                Data("title,start\nA,2026-12-31T15:00:00".utf8), into: f.record, fallbackCourseID: f.course.id))
    }

    func testJSONRejectsUnknownFieldsVersionsDuplicatesAndTimers() throws {
        var data = f.record
        data.assessments = [f.task(.submitted)]
        let bytes = try AcademicTransfer.archive.export(data)
        let original = String(decoding: bytes, as: UTF8.self)
        let target = try AcademicTransfer.archive.preview(bytes, into: .init())
        XCTAssertEqual(target.result, data)
        XCTAssertEqual(target.added, 4)
        for replacement in [#""version":2"#, #""version":1,"extra":1"#, #""version":1,"version":1"#] {
            let changed = original.replacingOccurrences(of: #""version":1"#, with: replacement)
            XCTAssertNotEqual(changed, original)
            XCTAssertThrowsError(try AcademicTransfer.archive.preview(Data(changed.utf8), into: f.record))
        }
        data.timer = .init(courseID: f.course.id, title: "测验", start: f.start)
        XCTAssertThrowsError(try AcademicTransfer.archive.export(data))
    }

    func testCommonDelimitedReaderKeepsWhitespaceAndMultilineTSV() throws {
        let bytes = Data("A\tB\r\n\"'=\tX\"\t\" a\r\nb \"\r\n\t\r\n".utf8)
        var output: [[String]] = []
        try DelimitedText.read(bytes, separator: 9, maximumColumns: 2) { index, row in
            XCTAssertEqual(index, output.count + 1)
            output.append(row)
        }
        XCTAssertEqual(output, [["A", "B"], ["'=\tX", " a\r\nb "], ["", ""]])
        XCTAssertThrowsError(try DelimitedText.read(bytes, separator: 9, maximumColumns: 1) { _, _ in })
        XCTAssertThrowsError(try DelimitedText.read(Data([0xff]), maximumColumns: 1) { _, _ in })
    }
}

extension AcademicTransferTests {
    func testTranscriptAndCalendarEscapeTitlesAndKeepUTCIdentity() throws {
        var record = f.record
        record.courses[0].title = "+总评"
        var task = f.task(.graded, 92)
        task.title = "测验"
        record.assessments = [task, .init(courseID: f.course.id, title: "笔记", due: f.time(120))]
        let title = String(repeating: "示例，课；", count: 12) + "\r\nX-TEST:a,b;c"
        let course = AcademicSession(courseID: f.course.id, title: title, start: f.start)
        record.sessions = [course]
        var cancelled = AcademicSession(courseID: f.course.id, title: "取消", start: f.time(100))
        cancelled.status = .cancelled
        record.sessions.append(cancelled)
        let transcript = AcademicTranscript(record: record, school: f.school, termID: f.term.id)
        let text = String(decoding: try transcript.csv(school: f.school, term: f.term), as: UTF8.self)
        XCTAssertTrue(text.contains("\"'+总评\""))
        XCTAssertTrue(text.contains("\"A\""))
        let bytes = try AcademicCalendar(record: record).iCalendar(at: f.start)
        let calendar = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(calendar.contains("DTSTART:20260105T000000Z\r\n"))
        XCTAssertTrue(calendar.contains("DTEND:20260105T010000Z\r\n"))
        XCTAssertTrue(calendar.contains("UID:" + course.id.uuidString.lowercased() + "@reviewplan.local"))
        XCTAssertFalse(calendar.contains("\r\nX-TEST:"))
        XCTAssertFalse(calendar.contains("取消"))
        XCTAssertTrue(calendar.contains("TRANSP:TRANSPARENT"))
        XCTAssertTrue(calendar.replacingOccurrences(of: "\r\n ", with: "").contains("\\nX-TEST:a\\,b\\;c"))
        XCTAssertTrue(calendar.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
    }

    func testPrivateExportRefusesManagedRootsLinksReplacementTraversalAndExistingTargets() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let library = root.appendingPathComponent("library")
        let chosen = root.appendingPathComponent("chosen")
        let repository = root.appendingPathComponent("project")
        for directory in [library, chosen, repository] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try Data("fixture".utf8).write(to: repository.appendingPathComponent(".git"))
        XCTAssertThrowsError(try PrivateStudyExport(folder: repository, excluding: []))
        XCTAssertThrowsError(try PrivateStudyExport(folder: library, excluding: [library]))
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: chosen)
        XCTAssertThrowsError(try PrivateStudyExport(folder: alias, excluding: [library]))
        let access = try PrivateStudyExport(folder: chosen, excluding: [library])
        let body = Data("合成记录".utf8)
        let file = try access.write(body, name: "ReviewPlan 记录.md")
        XCTAssertEqual(try Data(contentsOf: file), body)
        XCTAssertThrowsError(try access.write(Data("其他".utf8), name: file.lastPathComponent))
        XCTAssertEqual(try Data(contentsOf: file), body)
        for invalid in ["../outside.md", "nested/new.md", ".git", "x\\y", "path:child"] {
            XCTAssertThrowsError(try access.write(body, name: invalid))
        }
        try fm.createSymbolicLink(at: chosen.appendingPathComponent("link.md"), withDestinationURL: file)
        XCTAssertThrowsError(try access.write(body, name: "link.md"))
        try fm.moveItem(at: chosen, to: root.appendingPathComponent("old"))
        try fm.createDirectory(at: chosen, withIntermediateDirectories: false)
        XCTAssertThrowsError(try access.write(body, name: "new.md"))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: chosen.path).isEmpty)
    }
}

extension AcademicTransferTests {
    func testPreviewRejectsPublicIdentityCollisionsAndPreservesDetachedReferences() throws {
        let course = UUID()
        let catalog = try Catalog(files: ["示例/review.json": try Header(id: course).encoded()])
        let empty = try Catalog(files: [:])
        let transfer = AcademicTransfer.archive
        var imported = f.record
        imported.courses[0].catalogCourseID = course
        let data = try transfer.export(imported)
        let preview = try transfer.preview(data, into: .init(), catalog: empty)
        XCTAssertEqual(preview.unresolved, 1)
        var destination = AcademicRecord()
        XCTAssertThrowsError(try preview.apply(to: &destination, catalog: catalog))
        XCTAssertTrue(destination.courses.isEmpty)
        try preview.apply(to: &destination, catalog: empty)
        XCTAssertEqual(destination.courses.first?.catalogCourseID, course)
        imported.courses[0].catalogCourseID = nil
        imported.topics = [.init(courseID: f.course.id, title: "异类引用", blockID: course)]
        XCTAssertThrowsError(try transfer.preview(transfer.export(imported), into: .init(), catalog: catalog))
        imported.topics = [.init(id: course, courseID: f.course.id, title: "重复编号")]
        XCTAssertThrowsError(try transfer.preview(transfer.export(imported), into: .init(), catalog: catalog))
        var prior = Personal()
        prior.entries[course] = .init()
        XCTAssertThrowsError(
            try transfer.preview(transfer.export(imported), into: .init(), catalog: empty, personal: prior))
    }
}

extension AcademicTransferTests {
    func testSpreadsheetEscapingSeesDangerousFirstScalarsAndPreservesLiteralText() throws {
        let samples = ["=\u{0301}X", "+1", "-1", "@x", "＝1", "\u{feff}=x", "\t=x", "'+1"]
        var writer = AcademicCSV.Writer(["title"])
        for sample in samples { try writer.append([sample]) }
        let output = String(decoding: writer.bytes, as: UTF8.self)
        let lines = output.components(separatedBy: "\r\n").dropFirst().dropLast()
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("\"'") })
        var result: [String] = []
        try AcademicCSV.parse(writer.bytes, template: ["title"]) { row in result.append(row.value("title") ?? "") }
        XCTAssertEqual(result, samples)
        let transcript = AcademicTranscript(record: f.record, school: f.school, termID: f.term.id)
        let other = AcademicTerm(
            schoolID: f.school.id, title: "下一学期", start: f.term.end,
            end: f.term.end.addingTimeInterval(3600))
        XCTAssertThrowsError(try transcript.csv(school: f.school, term: other))
    }
}
