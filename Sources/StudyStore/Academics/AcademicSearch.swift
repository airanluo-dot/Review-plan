import Foundation

extension AcademicRecord {
    public var recordIDs: [UUID] {
        var result = schools.map(\.id)
        result.append(contentsOf: terms.map(\.id))
        result.append(contentsOf: courses.map(\.id))
        result.append(contentsOf: topics.map(\.id))
        result.append(contentsOf: assessments.map(\.id))
        result.append(contentsOf: sessions.map(\.id))
        result.append(contentsOf: purchases.map(\.id))
        result.append(contentsOf: availability.map(\.id))
        result.append(contentsOf: focus.map(\.id))
        if let timer { result.append(timer.id) }
        return result
    }

    public var searchItems: [LearningSearchItem] {
        var result: [LearningSearchItem] = []
        var hierarchy: [UUID: String] = [:]
        func append(_ id: UUID, _ title: String, _ detail: String) {
            result.append(.init(id: id, area: .academics, title: title, detail: detail))
        }
        for school in schools {
            hierarchy[school.id] = school.title
            append(school.id, school.title, "学校")
        }
        for term in terms {
            let school = hierarchy[term.schoolID, default: "学校"]
            hierarchy[term.id] = school + " › " + term.title
            append(term.id, term.title, school + " · 学期")
        }
        for course in courses {
            hierarchy[course.id] = course.title
            append(course.id, course.title, hierarchy[course.termID, default: "学期"] + " · 课程")
        }
        func detail(_ label: String, _ note: String) -> String {
            guard !note.isEmpty else { return label }
            // Retain long notes by value and let the shared search index take
            // a snippet around the hit. Never truncate the searchable body.
            return note.utf8.count > 4096 ? note : label + " · " + note
        }
        for item in assessments {
            append(item.id, item.title, detail(hierarchy[item.courseID, default: "课程"] + " · 评分项目", item.note))
        }
        for topic in topics {
            append(topic.id, topic.title, hierarchy[topic.courseID, default: "课程"] + " · 课程目录")
        }
        for session in sessions {
            append(
                session.id, session.title,
                detail(hierarchy[session.courseID, default: "课程"] + " · 课程安排", session.location))
        }
        for receipt in purchases where !receipt.note.isEmpty {
            append(receipt.id, hierarchy[receipt.courseID, default: "课程"] + " · 购买课时", receipt.note)
        }
        // Automatically generated language and mathematics titles would
        // repeat tens of thousands of times. Their own workspaces index them.
        for item in focus where item.origin == .manual || item.origin == .timer {
            let course = item.courseID.flatMap { hierarchy[$0] } ?? "独立学习"
            append(item.id, item.title, course + " · 专注记录")
        }
        if let timer { append(timer.id, timer.title, "专注计时") }
        return result
    }
}
