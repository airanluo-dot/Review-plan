import Foundation
import StudyCore

/// All report boundaries are half-open, including a term's end and the local
/// midnight following a selected day. Durations use elapsed seconds, not the
/// number of clock labels crossed on a daylight-saving transition.
public struct AcademicReport: Equatable, Sendable {
    public enum Range: String, CaseIterable, Sendable { case week, month, term, year }
    public struct Slice: Equatable, Sendable, Identifiable {
        public let start: Date
        public let end: Date
        public let seconds: TimeInterval
        public var id: Date { start }
    }

    public let period: DateInterval
    public let totalSeconds: TimeInterval
    public let focusSeconds: TimeInterval
    public let focusCount: Int
    public let focusRatio: Double?
    public let activeDays: Int
    public let attendedUnits: Double
    public let completedSessions: Int
    public let pendingSessions: Int
    public let missedSessions: Int
    public let dueItems: Int
    public let overdue: Int
    public let assessed: Int
    public let history: [Slice]
    public let granularity: Calendar.Component

    public static func period(
        _ range: Range, at date: Date, term: AcademicTerm?, calendar: Calendar
    ) -> DateInterval? {
        switch range {
        case .week: return calendar.dateInterval(of: .weekOfYear, for: date)
        case .month: return calendar.dateInterval(of: .month, for: date)
        case .term:
            guard let term, term.start < term.end else { return nil }
            return DateInterval(start: term.start, end: term.end)
        case .year: return calendar.dateInterval(of: .year, for: date)
        }
    }

    public init(
        record: AcademicRecord, period: DateInterval, now: Date, calendar: Calendar,
        courseIDs: Set<UUID>? = nil
    ) {
        self.period = period
        func selected(_ id: UUID?) -> Bool {
            guard let courseIDs else { return true }
            return id.map(courseIDs.contains) ?? false
        }
        func within(_ date: Date) -> Bool { period.start <= date && date < period.end }

        var active: [AcademicSpan] = []
        var elapsed: [AcademicSpan] = []
        var count = 0
        for entry in record.focus where selected(entry.courseID) {
            guard let window = AcademicSpan(entry.startedAt, entry.endedAt).clipped(to: period) else { continue }
            elapsed.append(window)
            let intervals = entry.intervals.compactMap { $0.clipped(to: period) }
            if !intervals.isEmpty { count += 1 }
            active.append(contentsOf: intervals)
        }
        focusCount = count
        let seconds = AcademicSpan.union(active).reduce(0) { $0 + $1.seconds }
        let duration = AcademicSpan.union(elapsed).reduce(0) { $0 + $1.seconds }
        focusSeconds = seconds
        focusRatio = duration > 0 ? min(1, seconds / duration) : nil

        var completed = 0, planned = 0, missed = 0
        var units = 0.0
        for item in record.sessions where selected(item.courseID) {
            if item.status == .completed, let clipped = AcademicSpan(item.start, item.end).clipped(to: period) {
                active.append(clipped)
            }
            guard within(item.start) else { continue }
            switch item.status {
            case .completed:
                completed += 1
                units += item.units
            case .planned: planned += 1
            case .missed: missed += 1
            case .cancelled, .postponed: break
            }
        }
        completedSessions = completed
        pendingSessions = planned
        missedSessions = missed
        attendedUnits = units
        var due = 0, late = 0, graded = 0
        for item in record.assessments where selected(item.courseID) && item.status != .exempt {
            guard let date = item.due, within(date) else { continue }
            due += 1
            if item.status == .notSubmitted, date < now { late += 1 }
            if item.status == .graded { graded += 1 }
        }
        dueItems = due
        overdue = late
        assessed = graded

        let combined = AcademicSpan.union(active)
        totalSeconds = combined.reduce(0) { $0 + $1.seconds }
        var days = 0
        var previous: Date?
        for span in combined {
            let first = calendar.startOfDay(for: span.start)
            let last = calendar.startOfDay(for: span.end)
            var touched = calendar.dateComponents([.day], from: first, to: last).day ?? 0
            if span.end > last { touched += 1 }
            if first == previous { touched -= 1 }
            days += max(0, touched)
            previous = span.end == last ? nil : last
        }
        activeDays = days

        let dayCount = calendar.dateComponents([.day], from: period.start, to: period.end).day ?? 0
        let unit: Calendar.Component = dayCount <= 40 ? .day : (dayCount <= 730 ? .month : .year)
        granularity = unit
        var bins: [Slice] = []
        var cursor = period.start
        var idx = 0
        while cursor < period.end,
            let boundary = calendar.dateInterval(of: unit, for: cursor)?.end, boundary > cursor
        {
            let stop = min(period.end, boundary)
            let window = DateInterval(start: cursor, end: stop)
            var sum = 0.0
            while idx < combined.count, combined[idx].start < stop {
                let item = combined[idx]
                if let part = item.clipped(to: window) { sum += part.seconds }
                if item.end > stop { break }
                idx += 1
            }
            bins.append(Slice(start: cursor, end: stop, seconds: sum))
            cursor = stop
        }
        history = bins
    }
}
