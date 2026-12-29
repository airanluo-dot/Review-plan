import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class AcademicReportTests: XCTestCase {
    private let f = AcademicFixture()

    func testTimerSurvivesNavigationPausesAndRejectsRollback() throws {
        var data = f.record
        var timer = AcademicTimer(courseID: f.course.id, title: "复习", start: f.start)
        XCTAssertThrowsError(try timer.finished(at: f.time(-1)))
        try timer.toggle(at: f.time(25))
        data.timer = timer
        let decoded = try JSONDecoder().decode(AcademicRecord.self, from: JSONEncoder().encode(data))
        var restored = try XCTUnwrap(decoded.timer)
        XCTAssertNil(restored.runningSince)
        XCTAssertEqual(restored.elapsed(at: f.time(40)), 1500)
        XCTAssertThrowsError(try restored.toggle(at: f.time(20)))
        try restored.toggle(at: f.time(35))
        XCTAssertEqual(restored.elapsed(at: f.time(50)), 2400)
        let recorded = try restored.finished(at: f.time(50))
        XCTAssertEqual(recorded.intervals.count, 2)
        data.timer = nil
        data.focus.append(recorded)
        try data.validate()
        let report = AcademicReport(
            record: data, period: DateInterval(start: f.start, end: f.time(60)), now: f.time(60), calendar: f.calendar)
        XCTAssertEqual(report.focusRatio, 0.8)
        XCTAssertEqual(report.focusSeconds, 2400)
        XCTAssertEqual(report.activeDays, 1)
        data.focus[0].intervals[0].end = f.time(38)
        XCTAssertThrowsError(try data.validate())
    }

    func testCrossModuleActivitiesMatchOnlyByIdentityAndPeriodAndNeverInflateHours() throws {
        var data = f.record
        let source = UUID()
        let exercise = UUID()
        data.courses[0].catalogCourseID = source
        XCTAssertTrue(data.recordActivity(id: exercise, title: "模拟考试", startedAt: f.time(10), endedAt: f.time(50),
            catalogCourseID: source, origin: .mathematics))
        XCTAssertFalse(data.recordActivity(id: exercise, title: "重复", startedAt: f.time(10), endedAt: f.time(50),
            catalogCourseID: source, origin: .mathematics))
        XCTAssertEqual(data.focus.first?.courseID, f.course.id)
        XCTAssertFalse(data.recordIDs.contains(exercise))
        data.courses.append(.init(termID: f.term.id, title: f.course.title, catalogCourseID: source))
        XCTAssertTrue(data.recordActivity(id: UUID(), title: "单词", startedAt: f.time(40), endedAt: f.time(60),
            catalogCourseID: source, origin: .english))
        XCTAssertNil(data.focus.last?.courseID)
        XCTAssertFalse(data.recordActivity(id: UUID(), title: "单词", startedAt: f.time(60), endedAt: f.time(60),
            catalogCourseID: source, origin: .english))
        var slot = AcademicSession(courseID: f.course.id, title: "课", start: f.time(5), minutes: 20)
        slot.status = .completed
        data.sessions = [slot]
        try data.validate()
        let period = DateInterval(start: f.time(0), end: f.time(60))
        let report = AcademicReport(record: data, period: period, now: f.time(90), calendar: f.calendar)
        XCTAssertEqual(report.focusSeconds, 50 * 60)
        XCTAssertEqual(report.totalSeconds, 55 * 60)
        XCTAssertEqual(report.activeDays, 1)
        let scoped = AcademicReport(record: data, period: period, now: f.time(90), calendar: f.calendar,
            courseIDs: [f.course.id])
        XCTAssertEqual(scoped.focusSeconds, 40 * 60)
        XCTAssertEqual(scoped.totalSeconds, 45 * 60)
    }

    func testDayClippingWeekMonthTermYearAndHalfOpenDeadlines() throws {
        var data = f.record
        data.focus = [
            .init(courseID: nil, title: "跨天", startedAt: f.time(-10), endedAt: f.time(10)),
            .init(courseID: nil, title: "跨天", startedAt: f.time(1420), endedAt: f.time(1460)),
            .init(courseID: nil, title: "跨天", startedAt: f.time(2870), endedAt: f.time(2880)),
        ]
        data.assessments = [
            .init(courseID: f.course.id, title: "周一", due: f.start),
            .init(courseID: f.course.id, title: "下周一", due: f.time(7 * 1440)),
        ]
        try data.validate()
        for range in AcademicReport.Range.allCases {
            let period = try XCTUnwrap(AcademicReport.period(range, at: f.start, term: f.term, calendar: f.calendar))
            let report = AcademicReport(record: data, period: period, now: f.time(120), calendar: f.calendar)
            let early = range == .month || range == .year
            XCTAssertEqual(report.totalSeconds, early ? 4200 : 3600)
            XCTAssertEqual(report.activeDays, early ? 3 : 2)
            XCTAssertEqual(report.dueItems, range == .week ? 1 : 2)
            XCTAssertEqual(report.overdue, 1)
            XCTAssertEqual(report.history.reduce(0) { $0 + $1.seconds }, report.totalSeconds)
        }
        XCTAssertNil(AcademicReport.period(.term, at: f.start, term: nil, calendar: f.calendar))
    }

    func testCatalogOutlineAndMasterySurviveContentRenameWithoutGuessingByTitle() throws {
        let cid = UUID(), uid = UUID(), lid = UUID(), blockID = UUID()
        let module = try Markdown.make(header: Header(), blocks: [(blockID, "一元函数")])
        let catalog = try Catalog(files: [
            "学科/review.json": try Header(id: cid).encoded(),
            "学科/一/review.json": try Header(id: uid).encoded(),
            "学科/一/导数/review.json": try Header(id: lid).encoded(),
            "学科/一/导数/笔记.md": Data(module.utf8),
        ])
        var data = f.record
        data.courses[0].catalogCourseID = cid
        let course = data.courses[0]
        data.topics = data.topicOutline(for: course, catalog: catalog)
        try data.validate()
        XCTAssertEqual(data.topics.map(\.kind), [.unit, .lesson])
        XCTAssertEqual(data.topics[1].parentID, data.topics[0].id)
        XCTAssertEqual(data.topics[1].blockID, blockID)
        var personal = Personal()
        personal.entries[blockID, default: .init()].mastery = .mastered
        let progress = AcademicCourseProgress(record: data, course: course, catalog: catalog, personal: personal)
        XCTAssertEqual(progress.mastered, 1)
        XCTAssertEqual(progress.materialCount, 2)
        XCTAssertEqual(data.searchItems.first(where: { $0.matches("导数") })?.id, data.topics[1].id)
        var changed = course
        changed.catalogCourseID = UUID()
        XCTAssertTrue(data.topicOutline(for: changed, catalog: catalog).isEmpty)
    }
}

extension AcademicReportTests {
    func testLongRunningPracticeContributesOnlyItsActiveSegments() throws {
        var data = f.record
        let segments = [AcademicSpan(f.time(0), f.time(25)), AcademicSpan(f.time(1500), f.time(1515))]
        XCTAssertTrue(data.recordActivity(
            id: UUID(), title: "跨日练习", startedAt: f.start, endedAt: f.time(1520),
            origin: .mathematics, intervals: segments))
        XCTAssertEqual(data.focus.first?.seconds, 40 * 60)
        XCTAssertFalse(data.recordActivity(
            id: UUID(), title: "错误顺序", startedAt: f.start, endedAt: f.time(1520),
            origin: .mathematics, intervals: segments.reversed()))
        XCTAssertFalse(data.recordActivity(
            id: UUID(), title: "漏记结束", startedAt: f.start, endedAt: f.time(1520), origin: .english))
        try data.validate()
    }
}
