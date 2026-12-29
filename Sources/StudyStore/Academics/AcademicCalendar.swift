import Foundation
import StudyCore

public struct AcademicAgendaItem: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable, Equatable { case session, exam, deadline }
    public let id: UUID
    public let courseID: UUID
    public let title: String
    public let kind: Kind
    public let start: Date
    public let end: Date
    public let occupied: Bool
    public let upcoming: Bool

    public func days(from date: Date, calendar: Calendar) -> Int {
        calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: start)
        ).day ?? 0
    }
}

public struct AcademicCalendar: Sendable {
    public let items: [AcademicAgendaItem]
    public let conflicts: Set<UUID>
    private let longest: TimeInterval

    public init(record: AcademicRecord) {
        var entries: [AcademicAgendaItem] = []
        entries.reserveCapacity(record.sessions.count + record.assessments.count)
        for item in record.sessions {
            entries.append(
                .init(
                    id: item.id, courseID: item.courseID, title: item.title, kind: .session,
                    start: item.start, end: item.end, occupied: item.status.occupied,
                    upcoming: item.status == .planned))
        }
        for item in record.assessments {
            guard let due = item.due else { continue }
            let exam = item.kind == .exam
            let minutes = exam ? item.examMinutes : 0
            entries.append(
                .init(
                    id: item.id, courseID: item.courseID, title: item.title, kind: exam ? .exam : .deadline,
                    start: due, end: due.addingTimeInterval(Double(minutes) * 60),
                    occupied: exam && item.status != .exempt && item.status != .absent,
                    upcoming: item.status == .notSubmitted))
        }
        entries.sort { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
        longest = entries.reduce(0) { max($0, $1.end.timeIntervalSince($1.start)) }
        var hits = Set<UUID>()
        var rightmost: AcademicAgendaItem?
        // A single pass after sorting marks every member of a conflict. An
        // interval that loses the rightmost endpoint has already been marked.
        for item in entries where item.occupied {
            if let prior = rightmost, prior.end > item.start {
                hits.insert(prior.id)
                hits.insert(item.id)
            }
            if rightmost == nil || item.end > (rightmost?.end ?? item.end) { rightmost = item }
        }
        items = entries
        conflicts = hits
    }

    /// Only the visible range is bucketed, including both sides of a class
    /// spanning midnight. A deadline is an instant and never blocks a slot.
    public func days(
        in period: DateInterval, calendar: Calendar, courseID: UUID? = nil
    ) -> [Date: [AcademicAgendaItem]] {
        var result: [Date: [AcademicAgendaItem]] = [:]
        // Limit work to the visible dates plus the longest cross-day
        // occurrence. Paging a recent month should not scan years of history.
        let earliest = period.start.addingTimeInterval(-longest)
        var first = 0, stop = items.count
        while first < stop {
            let pivot = first + (stop - first) / 2
            if items[pivot].start < earliest { first = pivot + 1 } else { stop = pivot }
        }
        for item in items.dropFirst(first) {
            if item.start >= period.end { break }
            if let courseID, item.courseID != courseID { continue }
            if item.start < period.start && item.end <= period.start { continue }
            var day = calendar.startOfDay(for: max(item.start, period.start))
            repeat {
                result[day, default: []].append(item)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
                let tomorrow = calendar.startOfDay(for: next)
                guard tomorrow > day else { break }
                day = tomorrow
            } while day < min(item.end, period.end)
        }
        return result
    }
}

extension AcademicSession {
    /// Build a weekly series in local wall time. Never use 604800 elapsed
    /// seconds or silently move a nonexistent DST slot to another hour.
    public func repeated(weeks: Int, calendar: Calendar) throws -> [AcademicSession] {
        guard (1...104).contains(weeks), weeks == 1 || (status == .planned && makeupForID == nil) else {
            throw ContentError("课程安排", "只有计划中的普通课程或自习可以重复，最多 104 周。")
        }
        var result = [self]
        for week in 1..<weeks {
            guard let date = calendar.date(byAdding: .weekOfYear, value: week, to: start),
                calendar.component(.hour, from: date) == calendar.component(.hour, from: start),
                calendar.component(.minute, from: date) == calendar.component(.minute, from: start)
            else { throw ContentError("课程安排", "时区变化使某次上课时间无效，请分段安排。") }
            var next = AcademicSession(
                courseID: courseID, title: title, kind: kind, start: date, minutes: minutes)
            next.location = location
            next.units = units
            next.assessmentID = assessmentID
            result.append(next)
        }
        return result
    }
}
