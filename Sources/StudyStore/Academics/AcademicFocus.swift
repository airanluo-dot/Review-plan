import Foundation
import StudyCore

/// A half-open interval of actual study, excluding pauses. The decoder never
/// constructs a DateInterval from untrusted endpoints before validation.
public struct AcademicSpan: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date

    public init(_ start: Date, _ end: Date) {
        self.start = start
        self.end = end
    }

    public var seconds: TimeInterval { end.timeIntervalSince(start) }

    func clipped(to period: DateInterval) -> AcademicSpan? {
        let clipped = AcademicSpan(max(start, period.start), min(end, period.end))
        return clipped.start < clipped.end ? clipped : nil
    }

    /// Coalesce overlapping study intervals. A spelling test inside a running
    /// focus timer must not add twice to the total time spent.
    static func union(_ spans: [AcademicSpan]) -> [AcademicSpan] {
        var result: [AcademicSpan] = []
        for span in spans.sorted(by: { $0.start < $1.start }) where span.start < span.end {
            if let last = result.last, span.start <= last.end {
                if span.end > last.end { result[result.count - 1].end = span.end }
            } else {
                result.append(span)
            }
        }
        return result
    }
}

public struct AcademicFocus: Identifiable, Codable, Equatable, Sendable {
    public enum Origin: String, CaseIterable, Codable, Sendable { case manual, timer, mathematics, english }
    public let id: UUID
    public var courseID: UUID?
    public var assessmentID: UUID?
    public var blockID: UUID?
    public var title: String
    public var origin: Origin
    public var activityID: UUID?
    public var startedAt: Date
    public var endedAt: Date
    public var intervals: [AcademicSpan]

    public init(
        id: UUID = UUID(), courseID: UUID?, title: String, startedAt: Date, endedAt: Date,
        assessmentID: UUID? = nil, blockID: UUID? = nil
    ) {
        self.id = id
        self.courseID = courseID
        self.assessmentID = assessmentID
        self.blockID = blockID
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.origin = .manual
        self.intervals = [.init(startedAt, endedAt)]
    }

    public var seconds: Double { intervals.reduce(0) { $0 + $1.seconds } }
}

/// The timer is part of the same private, revision-checked state. Navigating
/// away or closing the window does not lose a start or pause transition.
public struct AcademicTimer: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var courseID: UUID?
    public var assessmentID: UUID?
    public var blockID: UUID?
    public var title: String
    public let start: Date
    public private(set) var runningSince: Date?
    public private(set) var intervals: [AcademicSpan] = []

    public init(
        id: UUID = UUID(), courseID: UUID?, title: String, start: Date, assessmentID: UUID? = nil,
        blockID: UUID? = nil
    ) {
        self.id = id
        self.courseID = courseID
        self.assessmentID = assessmentID
        self.blockID = blockID
        self.title = title
        self.start = start
        self.runningSince = start
    }

    public func elapsed(at date: Date) -> TimeInterval {
        intervals.reduce(0) { $0 + $1.seconds } + max(0, runningSince.map { date.timeIntervalSince($0) } ?? 0)
    }

    private func checkTime(_ date: Date) throws {
        guard EventClock.valid(date), date >= (runningSince ?? intervals.last?.end ?? start) else {
            throw ContentError("专注计时", "系统时间早于上次记录，请先检查日期与时区。")
        }
    }

    public mutating func toggle(at date: Date) throws {
        try checkTime(date)
        if let since = runningSince {
            if since < date { intervals.append(.init(since, date)) }
            runningSince = nil
        } else {
            runningSince = date
        }
    }

    public func finished(at date: Date) throws -> AcademicFocus {
        try checkTime(date)
        var spans = intervals
        if let since = runningSince, since < date { spans.append(.init(since, date)) }
        guard !spans.isEmpty else { throw ContentError("专注计时", "还没有有效时长，请开始计时后再保存。") }
        var entry = AcademicFocus(
            id: id, courseID: courseID, title: title, startedAt: start, endedAt: date, assessmentID: assessmentID,
            blockID: blockID)
        entry.origin = .timer
        entry.intervals = spans
        return entry
    }
}

extension AcademicRecord {
    /// A source activity is always recorded at most once. A title cannot bind
    /// an activity to an enrolment, even when there is only one course.
    @discardableResult
    public mutating func recordActivity(
        id: UUID, title: String, startedAt: Date, endedAt: Date, blockID: UUID? = nil,
        catalogCourseID: UUID? = nil, origin: AcademicFocus.Origin, intervals: [AcademicSpan]? = nil
    ) -> Bool {
        guard origin == .mathematics || origin == .english, EventClock.valid(startedAt),
            EventClock.valid(endedAt), startedAt < endedAt, !focus.contains(where: { $0.activityID == id })
        else { return false }
        if let intervals {
            guard !intervals.isEmpty else { return false }
            var previous = startedAt
            for span in intervals {
                guard span.start >= previous, span.end > span.start, span.end <= endedAt else { return false }
                previous = span.end
            }
        } else if endedAt.timeIntervalSince(startedAt) > 86_400 {
            return false
        }
        let candidates: [AcademicCourse]
        if let catalogCourseID {
            candidates = courses.filter { $0.catalogCourseID == catalogCourseID }
        } else if let blockID {
            let matching = Set(topics.compactMap { $0.blockID == blockID ? $0.courseID : nil })
            candidates = courses.filter { matching.contains($0.id) }
        } else {
            candidates = []
        }
        let enrolled = Set(terms.filter { $0.start <= startedAt && startedAt < $0.end }.map(\.id))
        let eligible = candidates.filter { enrolled.contains($0.termID) }
        let clean = String(title.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = origin == .mathematics ? "数学训练" : "英语训练"
        var item = AcademicFocus(
            courseID: eligible.count == 1 ? eligible.first?.id : nil,
            title: clean.isEmpty || clean.utf8.count > 8_192 || clean.utf8.contains(0) ? fallback : clean,
            startedAt: startedAt, endedAt: endedAt, blockID: blockID)
        if let intervals { item.intervals = intervals }
        item.origin = origin
        item.activityID = id
        focus.append(item)
        return true
    }
}
