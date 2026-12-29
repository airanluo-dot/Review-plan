import AppKit
import Foundation
import Observation
import StudyCore
import StudyStore
import SwiftUI

enum AcademicPage: String, CaseIterable {
    case course = "课程", grades = "成绩", calendar = "日历", plan = "计划", focus = "专注", reports = "报告"
}

enum AcademicAction {
    case setup
    case school(AcademicSchool)
    case term(AcademicTerm)
    case course(AcademicCourse)
    case topic(AcademicTopic)
    case assessment(AcademicAssessment)
    case session(AcademicSession)
    case purchase(AcademicPurchase)
    case available(AcademicAvailability)
    case focus(AcademicFocus)
    case timer(UUID?, UUID?)
    case preview(AcademicPlan)
    case incoming(AcademicImport)
    case card(UUID, String, UUID?)
}

struct AcademicPresentation: Identifiable {
    let id = UUID()
    let action: AcademicAction
    let baseline: AcademicRecord
    let library: Library?
}

@MainActor @Observable
final class AcademicNavigation {
    var page = AcademicPage.course
    var schoolID: UUID?
    var termID: UUID?
    var courseID: UUID?
    var selection: UUID?
    var pendingBlock: UUID?
    var sourceTitle = ""
    var day = Date.now
    var sheet: AcademicPresentation?
}

/// Window-local selection and editors, shared revision-checked library data.
@MainActor
struct AcademicContext {
    let session: Session
    let nav: AcademicNavigation
    var record: AcademicRecord { session.learning.academics }
    var school: AcademicSchool? { record.schools.first { $0.id == nav.schoolID } ?? record.schools.first }
    var terms: [AcademicTerm] {
        let id = school?.id
        return record.terms.filter { $0.schoolID == id }
    }
    var term: AcademicTerm? {
        let terms = self.terms
        return terms.first { $0.id == nav.termID } ?? terms.first { $0.start <= .now && .now < $0.end }
            ?? terms.first
    }
    var courses: [AcademicCourse] {
        let id = term?.id
        return record.courses.filter { $0.termID == id }
    }
    var course: AcademicCourse? {
        let courses = self.courses
        return courses.first { $0.id == nav.courseID } ?? courses.first
    }
    var source: UUID? { session.block?.id }
    var courseLabels: [UUID: String] {
        let schools = Dictionary(uniqueKeysWithValues: record.schools.map { ($0.id, $0.title) })
        let termNames = Dictionary(
            uniqueKeysWithValues: record.terms.map {
                ($0.id, (schools[$0.schoolID] ?? "") + " › " + $0.title)
            })
        let labels = Dictionary(grouping: record.courses, by: \.title)
        return Dictionary(
            uniqueKeysWithValues: record.courses.map { course in
                let suffix =
                    (labels[course.title]?.count ?? 0) > 1
                    ? " · " + (termNames[course.termID] ?? "") + " · " + String(course.id.uuidString.prefix(5)) : ""
                return (course.id, course.title + suffix)
            })
    }

    func copyIdentifier(_ id: UUID) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.setString(id.uuidString.lowercased(), forType: .string) {
            session.error = "无法将编号复制到剪贴板，请再试一次。"
        }
    }

    func choose(_ school: AcademicSchool) {
        nav.schoolID = school.id
        nav.termID = nil
        nav.courseID = nil
        nav.selection = nil
    }

    func choose(_ term: AcademicTerm) {
        nav.schoolID = term.schoolID
        nav.termID = term.id
        nav.courseID = nil
        nav.selection = nil
    }

    func choose(_ course: AcademicCourse) {
        nav.schoolID = record.terms.first { $0.id == course.termID }?.schoolID
        nav.termID = course.termID
        nav.courseID = course.id
        nav.selection = nil
    }

    func reveal(_ target: UUID) {
        func route(_ id: UUID, _ page: AcademicPage) {
            if let item = record.courses.first(where: { $0.id == id }) { choose(item) }
            nav.page = page
            nav.selection = target
        }
        nav.pendingBlock = nil
        if session.catalog?.roles[target] != nil && record.recordIDs.contains(target) {
            session.error = "此编号同时属于原文与学业记录，请核对后重新打开。"
            return
        }
        if session.catalog?.roles[target] == "block", let path = session.catalog?.identities[target],
            let lesson = session.catalog?.lessons.first(where: { path.hasPrefix($0.path + "/") }),
            let block = lesson.module(for: target)?.blocks.first(where: { $0.id == target })
        {
            if let topic = record.topics.first(where: { $0.blockID == target }) {
                route(topic.courseID, .course)
                nav.selection = topic.id
            } else if let item = record.assessments.first(where: { $0.blockID == target }) {
                route(item.courseID, .grades)
                nav.selection = item.id
            } else {
                let linked = record.courses.filter { $0.catalogCourseID == lesson.course.id }
                if linked.count == 1, let enrolled = linked.first { choose(enrolled) }
                nav.page = .course
                nav.selection = nil
            }
            nav.pendingBlock = target
            let text = String(block.summary.prefix(65))
            nav.sourceTitle = text.isEmpty ? lesson.title : text
        } else if let item = record.assessments.first(where: { $0.id == target }) {
            route(item.courseID, .grades)
        } else if let item = record.sessions.first(where: { $0.id == target }) {
            route(item.courseID, .calendar)
            nav.day = item.start
        } else if let item = record.topics.first(where: { $0.id == target }) {
            route(item.courseID, .course)
        } else if let item = record.purchases.first(where: { $0.id == target }) {
            route(item.courseID, .course)
        } else if let item = record.courses.first(where: { $0.id == target }) {
            route(item.id, .course)
        } else if let item = record.terms.first(where: { $0.id == target }) {
            choose(item)
            nav.page = .course
        } else if let item = record.schools.first(where: { $0.id == target }) {
            choose(item)
            nav.page = .course
        } else if record.timer?.id == target || record.focus.contains(where: { $0.id == target }) {
            nav.page = .focus
            nav.selection = target
        } else {
            session.error = "原学业记录已移除，请重新搜索。"
        }
    }

    func present(_ action: AcademicAction) {
        session.error = nil
        nav.sheet = .init(action: action, baseline: record, library: session.library)
    }

    func addTerm() {
        guard let school else { present(.setup); return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: .now)
        let end = calendar.date(byAdding: .month, value: 4, to: start) ?? start
        present(.term(.init(schoolID: school.id, title: "", start: start, end: end)))
    }

    func addCourse() {
        guard let term else { addTerm(); return }
        let source = session.lesson?.course.id == Catalog.inboxID ? nil : session.lesson?.course
        present(.course(.init(termID: term.id, title: source?.title ?? "", catalogCourseID: source?.id)))
    }

    func addAssessment(_ course: AcademicCourse, kind: AcademicAssessment.Kind = .homework) {
        present(.assessment(.init(courseID: course.id, title: "", kind: kind)))
    }

    func addSession(_ course: AcademicCourse, on date: Date, makeup: AcademicSession? = nil) {
        let calendar = Calendar.current
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
        let now = Date.now
        let quarter = Date(timeIntervalSinceReferenceDate: ceil(now.timeIntervalSinceReferenceDate / 900) * 900)
        let start = calendar.isDate(date, inSameDayAs: now) ? max(morning, quarter) : morning
        var value = AcademicSession(
            courseID: course.id, title: makeup?.title ?? course.title, kind: makeup == nil ? .lesson : .makeup,
            start: start, minutes: makeup?.minutes ?? 60)
        value.makeupForID = makeup?.id
        value.units = makeup?.units ?? 1
        value.location = makeup?.location ?? ""
        present(.session(value))
    }

    func addAvailability() {
        present(
            .available(
                .init(
                    weekday: Calendar.current.component(.weekday, from: .now),
                    startMinute: 18 * 60, endMinute: 19 * 60)))
    }

    func addStudyTime() {
        let now = Date.now
        present(
            .focus(.init(courseID: course?.id, title: "", startedAt: now.addingTimeInterval(-1500), endedAt: now)))
    }

    var stale: ContentError { .init("学业", "这条记录在其他窗口中有改动。请保留输入并重新核对。") }

    func commit(
        _ title: String, change: (inout AcademicRecord) throws -> Void, after: @escaping () -> Void = {}
    ) throws {
        guard let editor = nav.sheet, let library = session.library, editor.library === library else { throw stale }
        var next = record
        try change(&next)
        // The library actor validates the full graph before commit. Preserve
        // the editor until a successful save, including on validation errors.
        if next == record {
            nav.sheet = nil
            after()
            return
        }
        session.updateLearning(
            title, { $0.academics = next },
            onSaved: {
                if nav.sheet?.id == editor.id { nav.sheet = nil }
                after()
            })
    }

    func existed<T: Identifiable>(_ value: T, _ key: KeyPath<AcademicRecord, [T]>) -> Bool {
        nav.sheet?.baseline[keyPath: key].contains { $0.id == value.id } ?? false
    }

    func save<T: Identifiable & Equatable>(
        _ value: T, to key: WritableKeyPath<AcademicRecord, [T]>, title: String,
        after: @escaping () -> Void = {}
    ) throws {
        let prior = nav.sheet?.baseline[keyPath: key].first { $0.id == value.id }
        try commit(
            title,
            change: { data in
                let index = data[keyPath: key].firstIndex { $0.id == value.id }
                let latest = index.map { data[keyPath: key][$0] }
                guard latest == prior else { throw stale }
                if let index { data[keyPath: key][index] = value } else { data[keyPath: key].append(value) }
            }, after: after)
    }

    func remove<T: Identifiable & Equatable>(
        _ value: T, from key: WritableKeyPath<AcademicRecord, [T]>
    ) throws where T.ID == UUID {
        let prior = nav.sheet?.baseline[keyPath: key].first { $0.id == value.id }
        try commit(
            "删除学业记录",
            change: { data in
                guard let original = data[keyPath: key].first(where: { $0.id == value.id }),
                    original == prior
                else { throw stale }
                let id = value.id
                let inUse =
                    data.terms.contains { $0.schoolID == id } || data.courses.contains { $0.termID == id }
                    || data.topics.contains { $0.courseID == id || $0.parentID == id }
                    || data.assessments.contains { $0.courseID == id }
                    || data.sessions.contains { $0.courseID == id || $0.assessmentID == id || $0.makeupForID == id }
                    || data.purchases.contains { $0.courseID == id }
                    || data.focus.contains { $0.courseID == id || $0.assessmentID == id }
                    || data.timer?.courseID == id || data.timer?.assessmentID == id
                guard !inUse else { throw ContentError("无法删除", "还有记录引用此项，请先调整关联。") }
                data[keyPath: key].removeAll { $0.id == id }
            })
    }
}
