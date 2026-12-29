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
        for item in assessments {
            let suffix = item.note.isEmpty ? "" : " · " + String(item.note.prefix(160))
            append(item.id, item.title, hierarchy[item.courseID, default: "课程"] + " · 评分项目" + suffix)
        }
        for topic in topics {
            append(topic.id, topic.title, hierarchy[topic.courseID, default: "课程"] + " · 课程目录")
        }
        for session in sessions {
            let place = session.location.isEmpty ? "" : " · " + session.location
            append(session.id, session.title, hierarchy[session.courseID, default: "课程"] + " · 课程安排" + place)
        }
        return result
    }
}
