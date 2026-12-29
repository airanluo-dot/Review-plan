import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class AcademicPlanningTests: XCTestCase {
    private let f = AcademicFixture()

    func testActualConsumptionReservationsAndMakeupAreNotDoubleCharged() throws {
        var data = f.record
        data.purchases = [.init(courseID: f.course.id, date: f.start, units: 3.5)]
        var postponed = meeting(30, 60)
        postponed.status = .postponed
        var makeup = meeting(200, 60)
        makeup.kind = .makeup
        makeup.makeupForID = postponed.id
        makeup.status = .completed
        makeup.units = 1.5
        data.sessions = [postponed, makeup, meeting(300, 60)]
        try data.validate()
        let hours = AcademicHours(record: data, courseID: f.course.id)
        XCTAssertEqual(hours.purchased, 3.5)
        XCTAssertEqual(hours.consumed, 1.5)
        XCTAssertEqual(hours.reserved, 1)
        XCTAssertEqual(hours.remaining, 2)
        var duplicate = meeting(400, 60)
        duplicate.kind = .makeup
        duplicate.makeupForID = postponed.id
        data.sessions.append(duplicate)
        XCTAssertThrowsError(try data.validate())
        data.sessions[3].status = .cancelled
        try data.validate()
        data.sessions[0].status = .completed
        XCTAssertThrowsError(try data.validate())
    }

    func testAgendaDetectsAllNestedConflictsAcrossCoursesAndMidnight() throws {
        var data = f.record
        let second = AcademicCourse(termID: f.term.id, title: "另一门课")
        data.courses.append(second)
        var exam = f.task(.notSubmitted, kind: .exam)
        exam.courseID = second.id
        exam.due = f.time(60)
        exam.examMinutes = 90
        let task = AcademicAssessment(courseID: f.course.id, title: "提交", due: f.time(100))
        data.assessments = [exam, task]
        var inactive = meeting(50, 90)
        inactive.status = .postponed
        data.sessions = [
            meeting(0, 60), meeting(60, 30), meeting(75, 10), inactive, meeting(150, 30),
            meeting(1410, 60), meeting(1380, 30), meeting(2880, 30),
        ]
        try data.validate()
        let agenda = AcademicCalendar(record: data)
        XCTAssertEqual(agenda.conflicts, Set([exam.id, data.sessions[1].id, data.sessions[2].id]))
        let period = DateInterval(start: f.start, end: f.time(2880))
        let days = agenda.days(in: period, calendar: f.calendar, courseID: f.course.id)
        XCTAssertEqual(days[f.time(1440)]?.map(\.id), [data.sessions[5].id])
        XCTAssertEqual(days[f.start]?.count, 8)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(agenda.items.last?.days(from: f.time(1420), calendar: f.calendar), 2)
        let next = agenda.days(in: DateInterval(start: f.time(1440), end: f.time(2880)), calendar: f.calendar)
        XCTAssertEqual(next[f.time(1440)]?.map(\.id), [data.sessions[5].id])
    }

    func testPlannerRespectsCurrentTimeExamManualSlotsReplanningAndOverdue() throws {
        var data = f.record
        data.availability = [.init(weekday: 2, startMinute: 540, endMinute: 780)]
        var exam = f.task(.notSubmitted, kind: .exam)
        exam.due = f.time(630)
        exam.estimatedMinutes = 70
        exam.examMinutes = 30
        var slower = f.task(.notSubmitted)
        slower.due = f.time(775)
        slower.estimatedMinutes = 200
        var late = f.task(.notSubmitted)
        late.due = f.time(300)
        var waiting = f.task(.submitted)
        waiting.due = f.time(550)
        data.assessments = [slower, waiting, exam, late]
        var manual = meeting(680, 20, .study)
        manual.assessmentID = slower.id
        var old = meeting(700, 50, .study)
        old.assessmentID = slower.id
        old.automatic = true
        data.sessions = [meeting(560, 40), manual, old]
        let now = f.time(541).addingTimeInterval(0.5)
        let plan = try AcademicPlan(
            record: data, now: now, days: 1, blockMinutes: 25, breakMinutes: 0, calendar: f.calendar)
        XCTAssertEqual(plan.allocations.map(\.id), [late.id, exam.id, slower.id])
        XCTAssertTrue(plan.allocations[0].overdue)
        XCTAssertEqual(plan.allocations[1].scheduled, 48)
        XCTAssertEqual(plan.allocations[1].unscheduled, 22)
        XCTAssertEqual(plan.allocations[2].credited, 20)
        XCTAssertEqual(plan.allocations[2].scheduled, 95)
        XCTAssertEqual(plan.replacements, [old.id])
        XCTAssertEqual(plan.proposed.first?.start, f.time(542))
        XCTAssertTrue(plan.proposed.allSatisfy { $0.minutes <= 25 && $0.end <= f.time(775) })
        try plan.apply(to: &data)
        XCTAssertTrue(AcademicCalendar(record: data).conflicts.isEmpty)
        XCTAssertTrue(data.sessions.contains(manual))
        XCTAssertFalse(data.sessions.contains(old))
        XCTAssertThrowsError(try plan.apply(to: &data))
        let repeatPlan = try AcademicPlan(
            record: data, now: now, days: 1, blockMinutes: 25, breakMinutes: 0, calendar: f.calendar)
        XCTAssertEqual(plan.proposed.map(\.start), repeatPlan.proposed.map(\.start))
        XCTAssertEqual(plan.proposed.map(\.minutes), repeatPlan.proposed.map(\.minutes))
    }

    func testPlannerUsesFeedbackAndDoesNotDoubleCountFocusDuringStudy() throws {
        var data = f.record
        let blockID = UUID()
        let assignment = AcademicAssessment(courseID: f.course.id, title: "再练习", blockID: blockID)
        var grade = f.task(.graded, 20)
        grade.title = "上次测验"
        data.assessments = [assignment, grade]
        data.availability = [.init(weekday: 2, startMinute: 540, endMinute: 720)]
        var prior = meeting(400, 20, .study)
        prior.status = .completed
        prior.assessmentID = assignment.id
        data.sessions = [prior]
        data.focus = [
            .init(
                courseID: f.course.id, title: "专注", startedAt: f.time(410), endedAt: f.time(430),
                assessmentID: assignment.id)
        ]
        var personal = Personal()
        let event = VaultReviewEvent(subjectID: blockID, role: "block", date: f.time(400), result: .again)
        personal.reviewEvents[event.id] = event
        let plan = try AcademicPlan(
            record: data, now: f.time(520), days: 1, blockMinutes: 30, calendar: f.calendar, personal: personal)
        let item = try XCTUnwrap(plan.allocations.first)
        XCTAssertEqual(item.credited, 30)
        XCTAssertEqual(item.additional, 23)
        XCTAssertEqual(item.scheduled, 53)
        XCTAssertEqual(plan.proposed.map(\.start), [f.time(540), f.time(575)])
        data.availability.append(.init(weekday: 2, startMinute: 600, endMinute: 750))
        XCTAssertThrowsError(try data.validate())
        data.availability = []
        let empty = try AcademicPlan(
            record: data, now: f.time(520), days: 1, blockMinutes: 30, calendar: f.calendar)
        XCTAssertTrue(empty.proposed.isEmpty)
        XCTAssertEqual(empty.allocations.first?.unscheduled, 50)
    }

    func testSpringAndFallUseLocalDayBoundsAndRejectNonexistentWeeklyTime() throws {
        var cal = f.calendar
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let spring = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-08T05:00:00Z"))
        let autumn = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T04:00:00Z"))
        var data = f.record
        var task = f.task(.notSubmitted)
        data.terms[0].end = autumn.addingTimeInterval(3 * 86_400)
        task.estimatedMinutes = 1500
        data.assessments = [task]
        data.availability = [.init(weekday: 1, startMinute: 0, endMinute: 1440)]
        let springPlan = try AcademicPlan(
            record: data, now: spring, days: 1, blockMinutes: 60, breakMinutes: 0, calendar: cal)
        let autumnPlan = try AcademicPlan(
            record: data, now: autumn, days: 1, blockMinutes: 60, breakMinutes: 0, calendar: cal)
        XCTAssertEqual(springPlan.proposed.count, 23)
        XCTAssertEqual(autumnPlan.proposed.count, 25)
        var session = meeting(0, 60)
        session.start = spring.addingTimeInterval(-7 * 86_400 + 150 * 60)
        XCTAssertThrowsError(try session.repeated(weeks: 2, calendar: cal))
        session.start = spring.addingTimeInterval(-7 * 86_400 + 9 * 3600)
        let series = try session.repeated(weeks: 3, calendar: cal)
        XCTAssertEqual(Set(series.map(\.id)).count, 3)
        XCTAssertEqual(series.map { cal.component(.hour, from: $0.start) }, [9, 9, 9])
    }

    private func meeting(_ minute: Int, _ length: Int, _ kind: AcademicSession.Kind = .lesson) -> AcademicSession {
        .init(courseID: f.course.id, title: "上课", kind: kind, start: f.time(minute), minutes: length)
    }
}

extension AcademicPlanningTests {
    func testEachTermOnlyUsesItsOwnMinutesWithoutLosingEarlierFreeTime() throws {
        var record = f.record
        let future = AcademicTerm(schoolID: f.school.id, title: "夏季短课", start: f.time(570), end: f.time(615))
        let past = AcademicTerm(schoolID: f.school.id, title: "上一期", start: f.time(-1440), end: f.start)
        let later = AcademicCourse(termID: future.id, title: "新课")
        let former = AcademicCourse(termID: past.id, title: "旧课")
        record.terms += [future, past]
        record.courses += [later, former]
        var urgent = AcademicAssessment(courseID: later.id, title: "短课准备")
        urgent.estimatedMinutes = 25
        record.assessments = [
            .init(courseID: f.course.id, title: "早课", due: f.time(630)), urgent,
            .init(courseID: former.id, title: "旧课准备"),
        ]
        record.availability = [.init(weekday: 2, startMinute: 540, endMinute: 660)]
        let result = try AcademicPlan(record: record, now: f.start, days: 1, blockMinutes: 25, calendar: f.calendar)
        XCTAssertEqual(result.proposed.map(\.start), [f.time(540), f.time(570), f.time(600)])
        XCTAssertEqual(result.proposed.map(\.courseID), [f.course.id, later.id, f.course.id])
        XCTAssertEqual(result.allocations.first?.outsideTerm, true)
        XCTAssertEqual(result.allocations.first?.scheduled, 0)
        XCTAssertEqual(result.allocations.last?.unscheduled, 10)
    }
}
