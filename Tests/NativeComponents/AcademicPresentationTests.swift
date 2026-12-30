import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    // Keep first-use visual evidence independent of the grading workflow:
    // a hosted screenshot failure must not suppress actual grade assertions.
    @Test(.enabled(if: !(HostedPixelReader.available &&
        ProcessInfo.processInfo.environment["REVIEWPLAN_ACADEMIC_ACTUAL_UI"] == "1"),
        "Three hosted offscreen captures were fully transparent; the paired actual application XCUITest must run instead."))
    func academicFirstCourseCanStartFromLesson() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let block = try #require(lesson.blocks.first?.id)
        let session = host.session
        session.showStudy(.academics, target: block)
        _ = try await host.render(
            AcademicWorkspace(session: session),
            width: 650, height: 470, title: "academic-first-course")
        let first: String
        do {
            first = try await host.text("academic-first-course")
        } catch {
            try Task.checkCancellation()
            guard HostedPixelReader.available, host.hasTransparentCapture("academic-first-course") else { throw error }
            // A cold hosting view can stay entirely transparent even after
            // a new presentation cycle. Rebuild the same actual native view
            // with its unchanged session; a second failure still fails CI.
            _ = try await host.render(
                AcademicWorkspace(session: session),
                width: 650, height: 470, title: "academic-first-course-rebuilt")
            first = try await host.text("academic-first-course-rebuilt")
        }
        #expect(first.contains("建立第一门课程") || first.contains("开始管理课程"))
    }

    @Test func academicWorkspaceLinksLessonGradingAndRejectsStaleEditors() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let block = try #require(lesson.blocks.first?.id)
        let session = host.session
        let context = AcademicContext(session: session, nav: AcademicNavigation())
        session.showStudy(.academics, target: block)

        let school = AcademicSchool(title: "示例学校")
        let term = AcademicTerm(
            schoolID: school.id, title: "示例学期",
            start: Date.now.addingTimeInterval(-86_400), end: Date.now.addingTimeInterval(30 * 86_400))
        let course = AcademicCourse(termID: term.id, title: "程序设计", catalogCourseID: lesson.course.id)
        let topic = AcademicTopic(courseID: course.id, title: "数组与排序", blockID: block)
        var assignment = AcademicAssessment(courseID: course.id, title: "排序练习", blockID: block)
        assignment.weight = 40
        var exam = AcademicAssessment(courseID: course.id, title: "期末考试", kind: .exam)
        exam.weight = 60
        context.present(.setup)
        try context.commit(
            "建立示例课程",
            change: { record in
                record.schools = [school]
                record.terms = [term]
                record.courses = [course]
                record.topics = [topic]
                record.assessments = [assignment, exam]
            })
        try await host.waitFor { session.operation == nil }
        #expect(session.error == nil && context.nav.sheet == nil)
        context.reveal(block)
        #expect(context.nav.page == .course && context.nav.selection == topic.id)
        #expect(context.course?.id == course.id)
        _ = try await host.render(
            AcademicWorkspace(session: session),
            width: 650, height: 470, dark: true, title: "academic-course-dark")

        let companion = try await host.companionWindow()
        let second = AcademicContext(session: companion, nav: AcademicNavigation())
        second.present(.assessment(assignment))
        context.present(.assessment(assignment))
        assignment.status = .graded
        // A missing grade must fail without dismissing the editor or
        // masquerading as a zero. The original draft can then be corrected.
        try context.save(assignment, to: \.assessments, title: "未填写实得分")
        try await host.waitFor { session.operation == nil }
        #expect(session.error?.contains("实得分") == true)
        #expect(context.nav.sheet != nil)
        #expect(context.record.assessments.first?.status == .notSubmitted)
        assignment.score = 80
        try context.save(assignment, to: \.assessments, title: "记录评分")
        try await host.waitFor { session.operation == nil }
        #expect(session.error == nil)
        let store = try #require(companion.library)
        companion.accept(try await store.scan(), register: false)
        var otherVersion = assignment
        otherVersion.score = 0
        do {
            try second.save(otherVersion, to: \.assessments, title: "旧表单")
            Issue.record("A stale editor replaced a newer mark")
        } catch let issue as ContentError {
            #expect(issue.reason.contains("其他窗口"))
        }
        #expect(second.nav.sheet != nil && second.record.assessments.first?.score == 80)
        context.reveal(assignment.id)
        #expect(context.nav.page == .grades && context.nav.selection == assignment.id)
        context.nav.selection = nil
        _ = try await host.render(
            AcademicGradeView(context: context, course: course, term: term, school: school),
            width: 780, height: 600, title: "academic-grades")
        let grades = try await host.text("academic-grades")
        #expect(grades.contains("当前成绩") || grades.contains("预测总评"))
        #expect(try await host.library.cloudSummary().pending.isEmpty)
        session.openStudySource(block)
        #expect(session.studyArea == nil && session.blockID == block)
    }

    @Test func academicCalendarPlanFocusAndReportingUseOnePrivateHistory() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        _ = try await host.seed()
        let session = host.session
        let context = AcademicContext(session: session, nav: AcademicNavigation())
        let calendar = Calendar.current
        let now = Date.now, today = calendar.startOfDay(for: now)
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let start = try #require(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow))
        let school = AcademicSchool(title: "示例学校")
        let term = AcademicTerm(
            schoolID: school.id, title: "示例学期",
            start: today, end: tomorrow.addingTimeInterval(7 * 86_400))
        let course = AcademicCourse(termID: term.id, title: "复习课")
        var exam = AcademicAssessment(
            courseID: course.id, title: "课堂考试", kind: .exam,
            due: start.addingTimeInterval(3600))
        exam.estimatedMinutes = 20
        let booking = AcademicSession(courseID: course.id, title: "答疑", start: start, minutes: 20)
        let availability = AcademicAvailability(
            weekday: calendar.component(.weekday, from: tomorrow),
            startMinute: 540, endMinute: 660)
        session.updateLearning(
            "准备合成课表",
            { value in
                value.academics.schools = [school]
                value.academics.terms = [term]
                value.academics.courses = [course]
                value.academics.assessments = [exam]
                value.academics.sessions = [booking]
                value.academics.availability = [availability]
                value.academics.timer = AcademicTimer(
                    courseID: course.id, title: "单元复习",
                    start: now.addingTimeInterval(-1500))
            })
        try await host.waitFor { session.operation == nil }
        #expect(session.error == nil)
        let plan = try AcademicPlan(record: context.record, now: now, days: 2, blockMinutes: 25, calendar: calendar)
        #expect(plan.proposed.first?.start == booking.end)
        context.present(.preview(plan))
        try context.commit("应用合成计划", change: { try plan.apply(to: &$0) })
        try await host.waitFor { session.operation == nil }
        #expect(context.record.sessions.count == 2)
        #expect(AcademicCalendar(record: context.record).conflicts.isEmpty)
        context.reveal(booking.id)
        #expect(context.nav.page == .calendar && context.nav.day == start)
        _ = try await host.render(
            AcademicCalendarView(context: context),
            width: 650, height: 470, dark: true, title: "academic-calendar-narrow")
        _ = try await host.render(
            AcademicPlanView(context: context),
            width: 760, height: 580, title: "academic-plan")
        _ = try await host.render(
            AcademicFocusView(context: context),
            width: 650, height: 470, title: "academic-focus")
        let timer = try #require(context.record.timer)
        session.updateLearning(
            "完成合成专注",
            { value in
                value.academics.focus.append(try timer.finished(at: now))
                value.academics.timer = nil
            })
        try await host.waitFor { session.operation == nil }
        let reopened = try await host.library.scan()
        #expect(reopened.learning.academics.timer == nil)
        #expect(reopened.learning.academics.focus.first?.seconds == 1500)
        _ = try await host.render(
            AcademicReportView(context: context),
            width: 760, height: 580, dark: true, title: "academic-report-dark")
        #expect(try await host.library.cloudSummary().pending.isEmpty)
    }
}
