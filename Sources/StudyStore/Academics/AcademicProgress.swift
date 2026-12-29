import Foundation
import StudyCore

public struct AcademicCourseProgress: Equatable, Sendable {
    public let topics: Int
    public let completed: Int
    public let materialCount: Int
    public let mastered: Int
    public let learning: Int
    public let assignments: Int
    public let submitted: Int

    public init(record: AcademicRecord, course: AcademicCourse, catalog: Catalog?, personal: Personal) {
        let group = record.topics.filter { $0.courseID == course.id }
        topics = group.count
        completed = group.filter(\.completed).count
        var linked = Set(group.compactMap(\.blockID))
        if let courseID = course.catalogCourseID, let catalog {
            for lesson in catalog.lessons where lesson.course.id == courseID {
                for module in lesson.modules { linked.formUnion(module.blocks.map(\.id)) }
            }
        }
        var levels = group.filter { $0.blockID == nil }.map(\.mastery)
        levels.append(contentsOf: linked.map { personal.entry($0).mastery })
        materialCount = levels.count
        mastered = levels.filter { $0 == .mastered }.count
        learning = levels.filter { $0 == .learning }.count
        let tasks = record.assessments.filter { $0.courseID == course.id && $0.status != .exempt }
        assignments = tasks.count
        submitted = tasks.filter { $0.status == .submitted || $0.status == .graded }.count
    }
}

extension AcademicRecord {
    /// A private directory can be seeded from an existing course without
    /// copying or editing Markdown. UUIDs in the public library stay external.
    public func topicOutline(for course: AcademicCourse, catalog: Catalog) -> [AcademicTopic] {
        guard let source = course.catalogCourseID else { return [] }
        var result: [AcademicTopic] = []
        var units: [UUID: UUID] = [:]
        for lesson in catalog.lessons where lesson.course.id == source {
            if units[lesson.unit.id] == nil {
                let unit = AcademicTopic(courseID: course.id, title: lesson.unit.title, kind: .unit)
                result.append(unit)
                units[lesson.unit.id] = unit.id
            }
            let chapter = AcademicTopic(
                courseID: course.id, title: lesson.title, kind: .lesson, parentID: units[lesson.unit.id],
                blockID: lesson.modules.lazy.compactMap { $0.blocks.first?.id }.first)
            result.append(chapter)
        }
        return result
    }

    /// The score is not a grade or probability. It only adjusts placement and
    /// additional practice time. Missing evidence carries no penalty.
    func recentPerformance(
        catalog: Catalog?, personal: Personal?, now: Date, calendar: Calendar
    ) -> [UUID: Double] {
        var scores: [UUID: Double] = [:]
        let schools = Dictionary(uniqueKeysWithValues: self.schools.map { ($0.id, $0) })
        let terms = Dictionary(uniqueKeysWithValues: self.terms.map { ($0.id, $0.schoolID) })
        let groups = Dictionary(grouping: assessments, by: \.courseID)
        for course in courses {
            guard let schoolID = terms[course.termID], let school = schools[schoolID] else { continue }
            let grade = AcademicGrade(course: course, school: school, assessments: groups[course.id] ?? [])
            scores[course.id] = grade.current
        }
        guard let personal, !personal.reviewEvents.isEmpty,
            let start = calendar.date(byAdding: .day, value: -30, to: now)
        else { return scores }

        var feedback: [UUID: (total: Double, count: Int)] = [:]
        for event in personal.reviewEvents.values where event.date >= start && event.date <= now {
            let value: Double
            switch event.result {
            case .again: value = 0
            case .hard: value = 40
            case .good: value = 80
            case .easy: value = 100
            }
            feedback[event.subjectID, default: (0, 0)].total += value
            feedback[event.subjectID, default: (0, 0)].count += 1
        }
        var sources: [UUID: Set<UUID>] = [:]
        if let catalog {
            for lesson in catalog.lessons {
                for module in lesson.modules {
                    for block in module.blocks where feedback[block.id] != nil {
                        sources[lesson.course.id, default: []].insert(block.id)
                    }
                }
            }
        }
        var links: [UUID: Set<UUID>] = [:]
        for topic in topics {
            if let block = topic.blockID { links[topic.courseID, default: []].insert(block) }
        }
        for item in assessments {
            if let block = item.blockID { links[item.courseID, default: []].insert(block) }
        }
        for course in courses {
            var subjects = course.catalogCourseID.flatMap { sources[$0] } ?? []
            if let extra = links[course.id] { subjects.formUnion(extra) }
            let results = subjects.compactMap { feedback[$0] }
            let count = results.reduce(0) { $0 + $1.count }
            guard count > 0 else { continue }
            let recent = results.reduce(0) { $0 + $1.total } / Double(count)
            scores[course.id] = scores[course.id].map { ($0 + recent) / 2 } ?? recent
        }
        return scores
    }
}
