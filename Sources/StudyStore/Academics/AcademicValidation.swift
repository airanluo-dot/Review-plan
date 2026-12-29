import Foundation
import StudyCore

extension AcademicRecord {
    /// Validate the complete graph before writing. External content UUIDs can
    /// be detached by a move or deletion, so only private edges are required.
    public func validate() throws { try validate(comparedTo: nil) }

    /// The previous value has already been verified by the private archive.
    /// Reuse only an unchanged entry's own field checks, never cross-record
    /// ownership or uniqueness. A school rule or class removal can affect any row.
    func validate(comparedTo previous: AcademicRecord?) throws {
        var known = Set<UUID>()
        known.reserveCapacity(focus.count + sessions.count + assessments.count)
        func register<T: Identifiable>(_ items: [T]) throws where T.ID == UUID {
            for (index, item) in items.enumerated() {
                if index.isMultiple(of: 2048) { try Task.checkCancellation() }
                guard known.insert(item.id).inserted else {
                    throw ContentError("学业", "有重复的记录编号，已停止写入。")
                }
            }
        }
        func title(_ value: String, _ kind: String) throws {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 8_192,
                !value.utf8.contains(0)
            else { throw ContentError(kind, "请填写有效名称，长度不得超过 8 KiB。") }
        }
        func number(_ value: Double, _ field: String, positive: Bool = false) throws {
            guard value.isFinite, (value == 0 && !positive || (0.000001...1_000_000).contains(value)) else {
                throw ContentError(field, positive ? "请输入 0.000001 至 1000000 之间的正数。" : "数值不能为负或超出范围。")
            }
        }
        try register(schools)
        try register(terms)
        try register(courses)
        try register(topics)
        try register(assessments)
        try register(sessions)
        try register(purchases)
        try register(availability)
        try register(focus)
        if let timer { try register([timer]) }

        let materials = Set(courses.compactMap(\.catalogCourseID))
        guard known.isDisjoint(with: materials) else {
            throw ContentError("课程", "课程资料编号不能同时用作学业记录编号。")
        }
        func checkBlock(_ blockID: UUID?) throws {
            if let blockID, known.contains(blockID) || materials.contains(blockID) {
                throw ContentError("关联原文", "内容块与课程或学业记录使用了同一编号。")
            }
        }
        func checkText(_ value: String) throws {
            guard !value.utf8.contains(0), value.utf8.count <= ContentPath.maxText else {
                throw ContentError("学业", "文本包含空字符或超过 8 MiB。")
            }
        }

        let schoolMap = Dictionary(uniqueKeysWithValues: schools.map { ($0.id, $0) })
        let termMap = Dictionary(uniqueKeysWithValues: terms.map { ($0.id, $0) })
        let courseIDs = Set(courses.map(\.id))
        for school in schools {
            try title(school.title, "学校")
            var marks = Set<String>()
            var boundaries = Set<Double>()
            for band in school.bands {
                try title(band.mark, "等级")
                try number(band.points, "绩点")
                guard (0...100).contains(band.threshold), boundaries.insert(band.threshold).inserted,
                    marks.insert(band.mark.trimmingCharacters(in: .whitespacesAndNewlines)).inserted
                else { throw ContentError("评分规则", "等级名称和分数线不可重复，分数线应在 0 至 100 之间。") }
            }
            guard boundaries.contains(0) else { throw ContentError("评分规则", "请设置最低分数线为 0 的等级。") }
        }
        for term in terms {
            try title(term.title, "学期")
            guard schoolMap[term.schoolID] != nil, EventClock.valid(term.start), EventClock.valid(term.end),
                term.start < term.end
            else { throw ContentError("学期", "请选择学校，并检查学期的起止日期。") }
        }
        for course in courses {
            try title(course.title, "课程")
            try number(course.credits, "学分")
            guard let term = termMap[course.termID], let school = schoolMap[term.schoolID],
                (0...100).contains(course.targetPercent)
            else { throw ContentError("课程", "请选择学期，目标总评须在 0 至 100 之间。") }
            try course.officialGrade?.validate(in: school)
            let weights = AcademicAssessment.Kind.allCases.map { course.categoryWeights[$0] }
            for weight in weights { try number(weight, "类别权重") }
            if (course.weighting ?? school.weighting) == .categories, !weights.contains(where: { $0 > 0 }) {
                throw ContentError("课程", "按类别计分时至少需要一项非零权重。")
            }
        }

        let nodes = Dictionary(uniqueKeysWithValues: topics.map { ($0.id, $0) })
        for topic in topics {
            try title(topic.title, "课程目录")
            try checkBlock(topic.blockID)
            guard courseIDs.contains(topic.courseID) else { throw ContentError("课程目录", "请选择有效课程。") }
            var parent = topic.parentID
            var depth = 1
            while let id = parent {
                guard let node = nodes[id], node.courseID == topic.courseID, id != topic.id, depth < 64 else {
                    throw ContentError("课程目录", "父项必须属于同一课程，不能形成循环或超过 64 层。")
                }
                parent = node.parentID
                depth += 1
            }
        }
        let work = Dictionary(uniqueKeysWithValues: assessments.map { ($0.id, $0.courseID) })
        func checkOwner(_ course: UUID?, _ assessment: UUID?) throws {
            if let course, !courseIDs.contains(course) { throw ContentError("学业", "关联课程已移除，请重新选择。") }
            if let assessment, course == nil || work[assessment] != course {
                throw ContentError("学业", "评分项目必须属于同一门课程。")
            }
        }
        for item in assessments {
            try title(item.title, "评分项目")
            try checkBlock(item.blockID)
            try checkText(item.note)
            try checkOwner(item.courseID, nil)
            try number(item.possible, "满分", positive: true)
            try number(item.weight, "项目权重")
            guard (item.status == .graded) == (item.score != nil),
                item.status.pending || item.predictedScore == nil,
                [item.score, item.predictedScore].compactMap({ $0 }).allSatisfy({ (0...item.possible).contains($0) }
                )
            else {
                throw ContentError("成绩", "仅已评分项目可填写实得分，未评分可填写预估分。分数应在 0 和满分之间。")
            }
            guard (0...100_800).contains(item.estimatedMinutes), (1...1440).contains(item.examMinutes),
                item.due.map(EventClock.valid) ?? true,
                item.kind != .exam
                    || (item.due.map({ EventClock.valid($0.addingTimeInterval(Double(item.examMinutes) * 60)) })
                        ?? true)
            else { throw ContentError("评分项目", "请检查截止时间、考试时长与估计用时。") }
        }
        let meetings = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        var makeup = Set<UUID>()
        for item in sessions {
            try title(item.title, "课程安排")
            try checkText(item.location)
            try checkOwner(item.courseID, item.assessmentID)
            try number(item.units, "课时")
            guard EventClock.valid(item.start), EventClock.valid(item.end), (1...1440).contains(item.minutes),
                item.kind != .study || item.units == 0,
                !item.automatic || (item.kind == .study && item.assessmentID != nil)
            else { throw ContentError("课程安排", "时长须为 1 至 1440 分钟，自习不扣课时。") }
            if let original = item.makeupForID {
                guard let prior = meetings[original], item.kind == .makeup, prior.courseID == item.courseID,
                    prior.kind == .lesson, [.postponed, .missed].contains(prior.status),
                    !item.status.occupied || makeup.insert(original).inserted
                else { throw ContentError("补课", "请选择本课程延后或缺席的课次，同一节课只能有一次有效补课。") }
            }
        }
        for item in purchases {
            try checkText(item.note)
            try checkOwner(item.courseID, nil)
            try number(item.units, "购买课时", positive: true)
            guard EventClock.valid(item.date) else { throw ContentError("课时", "请检查购买日期。") }
        }
        var latest = [Int: Int]()
        for item in availability.sorted(by: { $0.startMinute < $1.startMinute }) {
            guard (1...7).contains(item.weekday), (0..<1440).contains(item.startMinute),
                item.startMinute < item.endMinute, item.endMinute <= 1440,
                item.startMinute >= latest[item.weekday, default: 0]
            else { throw ContentError("可用时间", "时间需在同一天内，开始早于结束，并且不同区间不能重叠。") }
            latest[item.weekday] = item.endMinute
        }

        func validateSpans(_ spans: [AcademicSpan], from start: Date, to end: Date?) throws {
            var last = start
            guard EventClock.valid(start), end.map(EventClock.valid) ?? true else {
                throw ContentError("专注", "无效的日期。")
            }
            for span in spans {
                guard EventClock.valid(span.start), EventClock.valid(span.end),
                    span.start >= last, span.start < span.end
                else { throw ContentError("专注", "专注区间必须按时间顺序排列，且不能重叠。") }
                last = span.end
            }
            guard end.map({ last <= $0 }) ?? true else {
                throw ContentError("专注", "专注区间超出本次记录的时间范围。")
            }
        }
        let prior = previous?.focus ?? []
        var activities = Set<UUID>()
        for (index, item) in focus.enumerated() {
            if index.isMultiple(of: 2048) { try Task.checkCancellation() }
            try checkBlock(item.blockID)
            try checkOwner(item.courseID, item.assessmentID)
            guard !item.intervals.isEmpty, item.startedAt < item.endedAt,
                (item.origin == .mathematics || item.origin == .english) == (item.activityID != nil),
                item.activityID.map({ !known.contains($0) && activities.insert($0).inserted }) ?? true
            else { throw ContentError("专注", "学时无效或已记录过这次练习。") }
            if index < prior.count, item == prior[index],
                item.title.utf8.elementsEqual(prior[index].title.utf8)
            {
                continue
            }
            try title(item.title, "专注")
            try validateSpans(item.intervals, from: item.startedAt, to: item.endedAt)
        }
        if let timer {
            try title(timer.title, "专注目标")
            try checkBlock(timer.blockID)
            try checkOwner(timer.courseID, timer.assessmentID)
            try validateSpans(timer.intervals, from: timer.start, to: timer.runningSince)
        }
    }
}
