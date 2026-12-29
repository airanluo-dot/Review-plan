import Foundation
import StudyCore
import StudyMath
import XCTest

@testable import StudyStore

final class WorkshopFlowTests: LibraryCase {
    func testFictionalWorkshopFromOpenCourseToPrivateArchive() async throws {
        let example = repo.appendingPathComponent("Examples/Learning")
        let input = example.appendingPathComponent("Course")
        let loaded = try await library.apply(library.check(folder: input))
        let lesson = try XCTUnwrap(loaded.catalog.lessons.first)
        let original = try XCTUnwrap(lesson.modules.first?.blocks.first)
        XCTAssertTrue(MathSyntax.diagnostics(in: original.text).isEmpty)
        let profile = try ReviewStudy(
            catalog: loaded.catalog, personal: loaded.personal, now: .now, calendar: .current)
        XCTAssertEqual(profile.words.map(\.title), ["domain", "factor", "removable discontinuity"])

        var records = LearningRecords()
        let school = AcademicSchool(title: "合成学校")
        let format = ISO8601DateFormatter()
        let term = AcademicTerm(
            schoolID: school.id, title: "示例学期", start: try XCTUnwrap(format.date(from: "2027-01-01T00:00:00Z")),
            end: try XCTUnwrap(format.date(from: "2027-07-01T00:00:00Z")))
        let prior = AcademicTerm(
            schoolID: school.id, title: "历史学期", start: try XCTUnwrap(format.date(from: "2026-08-01T00:00:00Z")),
            end: term.start)
        var course = AcademicCourse(
            termID: term.id, title: lesson.course.title, catalogCourseID: lesson.course.id)
        course.targetPercent = 80
        records.academics.schools = [school]
        records.academics.terms = [prior, term]
        records.academics.courses = [course]
        for (kind, path) in [
            (AcademicTransfer.timetable, "课程表.csv"), (.grades, "评分明细.csv"), (.transcript, "学校成绩单.csv"),
        ] {
            let csv = try Data(contentsOf: example.appendingPathComponent(path))
            let plan = try kind.preview(
                csv, into: records.academics, fallbackCourseID: course.id,
                catalog: loaded.catalog, personal: loaded.personal, termID: prior.id)
            XCTAssertEqual(plan.unresolved, 0)
            try plan.apply(to: &records.academics, catalog: loaded.catalog)
            let repeated = try kind.preview(
                csv, into: records.academics, fallbackCourseID: course.id,
                catalog: loaded.catalog, personal: loaded.personal, termID: prior.id)
            XCTAssertEqual(repeated.added, 0)
        }
        let result = AcademicGrade(course: course, school: school, assessments: records.academics.assessments)
        XCTAssertEqual(try XCTUnwrap(result.current), 160.0 / 3, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(result.remainingPercent), 70, accuracy: 1e-8)
        guard case .needed(let needed) = result.target else { return XCTFail("Expected a reachable goal") }
        XCTAssertEqual(needed, 640.0 / 7, accuracy: 1e-8)
        XCTAssertEqual(AcademicCalendar(record: records.academics).conflicts.count, 2)
        XCTAssertEqual(AcademicTranscript(record: records.academics, school: school, termID: prior.id).gpa, 3.75)

        let media = try LearningMediaImport.prepare(example.appendingPathComponent("课堂转录.vtt"))
        let transcript = try StudyDocumentParser.parse(media)
        XCTAssertEqual(transcript.passages.count, 4)
        records.media = [media.media]
        let document = ClassroomDocument(
            title: "合成课堂", kind: transcript.kind, passages: transcript.passages, mediaID: media.media.id,
            sourceBlockID: original.id, lessonID: lesson.id, courseID: lesson.course.id)
        records.classroom.documents = [document]
        let imported = try await library.saveLearning(records, from: loaded, title: "导入演练资料", adding: [media])
        let corpus = StudyCorpus(catalog: loaded.catalog, classroom: records.classroom)
        let excerpts = try corpus.excerpts(scope: .document(document.id))
        let review = try LocalStudyAssistant.generate(task: .homework, context: excerpts)
        let due = try XCTUnwrap(review.suggestions.compactMap(\.due).first)
        XCTAssertEqual(due, format.date(from: "2027-02-17T02:00:00Z"))
        var destination = StudyDestinations()
        destination.courseID = course.id
        try records.accept(review, into: destination, catalog: loaded.catalog)
        let accepted = try await library.saveLearning(records, from: imported, title: "保存演练结果")
        XCTAssertEqual(accepted.learning.academics.assessments.last?.due, due)
        XCTAssertEqual(accepted.learning.academics.assessments.last?.blockID, original.id)

        let backup = sandbox.appendingPathComponent("complete.reviewbackup")
        try await library.export(to: backup, includePersonal: true)
        let share = sandbox.appendingPathComponent("share")
        try await library.export(to: share, includePersonal: false)
        XCTAssertEqual(try FileTree.read(share), try FileTree.read(input))
        let restoredRoot = sandbox.appendingPathComponent("restored")
        try FileTree.ensure(restoredRoot)
        let target = Library(root: restoredRoot, home: sandbox.appendingPathComponent("restoredPrivate"))
        let restored = try await target.restore(target.previewRestore(from: backup))
        XCTAssertEqual(restored.learning, records)
        let before = try await library.undo(XCTUnwrap(accepted.point))
        XCTAssertEqual(before.learning, imported.learning)
    }
}
