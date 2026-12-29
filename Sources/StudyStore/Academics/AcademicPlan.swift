import Foundation
import StudyCore

/// A preview, never a background writer. A future, untouched automatic study
/// slot can be replaced. Editing an individual slot makes it manual.
public struct AcademicPlan: Sendable {
    public struct Allocation: Identifiable, Equatable, Sendable {
        public let assessment: AcademicAssessment
        public let additional: Int
        public let credited: Int
        public let scheduled: Int
        public let unscheduled: Int
        public let overdue: Bool
        public let outsideTerm: Bool
        public var id: UUID { assessment.id }
    }

    public let period: DateInterval
    public let replacements: Set<UUID>
    public let proposed: [AcademicSession]
    public let allocations: [Allocation]
    private let baseline: AcademicRecord
    private let scheduled: [AcademicSession]

    public init(
        record: AcademicRecord, now: Date, days: Int, blockMinutes: Int, breakMinutes: Int = 5,
        calendar: Calendar, catalog: Catalog? = nil, personal: Personal? = nil
    ) throws {
        try record.validate()
        guard EventClock.valid(now) else { throw ContentError("学习计划", "请检查系统日期。") }
        let today = calendar.startOfDay(for: now)
        guard (1...90).contains(days), (5...180).contains(blockMinutes), (0...60).contains(breakMinutes),
            let end = calendar.date(byAdding: .day, value: days, to: today),
            EventClock.valid(end), end > now
        else { throw ContentError("学习计划", "请选择 1 至 90 天、每段 5 至 180 分钟、间隔 0 至 60 分钟。") }
        let period = DateInterval(start: now, end: end)
        self.period = period
        baseline = record

        let removed = Set(
            record.sessions.compactMap { slot -> UUID? in
                guard slot.automatic, slot.status == .planned, slot.start >= now, slot.start < end else {
                    return nil
                }
                return slot.id
            })
        replacements = removed
        let occupied: [AcademicSpan] = AcademicCalendar(record: record).items.compactMap { item in
            guard item.occupied, !removed.contains(item.id) else { return nil }
            return AcademicSpan(item.start, item.end).clipped(to: period)
        }
        let windows = Self.openings(record.availability, period: period, calendar: calendar)
        let gaps = Self.subtract(occupied, from: windows)

        // Completed study, manual reservations and linked focus logs already
        // satisfy part of an estimate. Coalescing avoids double-counting.
        let terms = Dictionary(uniqueKeysWithValues: record.terms.map { ($0.id, $0) })
        let ranges = Dictionary(
            uniqueKeysWithValues: record.courses.compactMap { course in
                terms[course.termID].map { (course.id, $0) }
            })
        var deadlines: [UUID: Date] = [:]
        for item in record.assessments {
            let stop = ranges[item.courseID]?.end ?? end
            deadlines[item.id] = min(item.due ?? stop, stop)
        }
        var covered: [UUID: [AcademicSpan]] = [:]
        for item in record.sessions where item.kind == .study && item.status.occupied && !removed.contains(item.id)
        {
            guard let id = item.assessmentID else { continue }
            let start = item.status == .completed ? item.start : max(item.start, now)
            let stop = min(item.end, deadlines[id] ?? .distantFuture)
            if start < stop { covered[id, default: []].append(.init(start, stop)) }
        }
        for item in record.focus {
            guard let id = item.assessmentID else { continue }
            for span in item.intervals {
                let stop = min(span.end, now, deadlines[id] ?? .distantFuture)
                if span.start < stop { covered[id, default: []].append(.init(span.start, stop)) }
            }
        }

        let scores = record.recentPerformance(catalog: catalog, personal: personal, now: now, calendar: calendar)
        let targets = Dictionary(uniqueKeysWithValues: record.courses.map { ($0.id, $0.targetPercent) })
        let finished = Set(record.courses.filter { $0.officialGrade != nil }.map(\.id))
        let work = record.assessments.filter {
            $0.status == .notSubmitted && $0.estimatedMinutes > 0 && !finished.contains($0.courseID)
        }
        .sorted { lhs, rhs in
            let a = deadlines[lhs.id] ?? end, b = deadlines[rhs.id] ?? end
            if a != b { return a < b }
            let x = scores[lhs.courseID] ?? 100, y = scores[rhs.courseID] ?? 100
            if x != y { return x < y }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        var proposed: [AcademicSession] = []
        var allocations: [Allocation] = []
        // IndexSet keeps disjoint minute ranges compact and leaves earlier
        // gaps usable when a high-priority course has not yet started.
        let origin = Date(timeIntervalSinceReferenceDate: ceil(now.timeIntervalSinceReferenceDate / 60) * 60)
        func minute(_ date: Date, _ rounding: FloatingPointRoundingRule) -> Int {
            max(0, Int((date.timeIntervalSince(origin) / 60).rounded(rounding)))
        }
        var available = IndexSet()
        for gap in gaps {
            let first = minute(gap.start, .up), last = minute(gap.end, .down)
            if first < last { available.insert(integersIn: first..<last) }
        }
        for item in work {
            try Task.checkCancellation()
            let score = scores[item.courseID] ?? 100
            let deficit = max(0, (targets[item.courseID] ?? 0) - score)
            let extra = Int(ceil(Double(item.estimatedMinutes) * deficit / 200))
            let prior = AcademicSpan.union(covered[item.id] ?? []).reduce(0) { $0 + $1.seconds }
            let credited = min(Int(prior / 60), item.estimatedMinutes + extra)
            let needed = max(0, item.estimatedMinutes + extra - credited)
            var remaining = needed
            let release = max(now, ranges[item.courseID]?.start ?? now)
            let deadline = min(deadlines[item.id] ?? end, end)
            let first = minute(release, .up), last = minute(deadline, .down)
            // Query the first actual minute. Clipped IndexSet ranges can
            // be empty at a boundary even when another range is available.
            while remaining > 0, first < last,
                let lower = available.integerGreaterThanOrEqualTo(first), lower < last
            {
                try Task.checkCancellation()
                let cap = min(last - lower, remaining, blockMinutes)
                var duration = 1
                while duration < cap, available.contains(lower + duration) { duration += 1 }
                let start = origin.addingTimeInterval(Double(lower) * 60)
                var meeting = AcademicSession(
                    courseID: item.courseID, title: item.title, kind: .study, start: start, minutes: duration)
                meeting.assessmentID = item.id
                meeting.automatic = true
                proposed.append(meeting)
                remaining -= duration
                let low = max(0, lower - breakMinutes)
                let high = lower + duration + breakMinutes
                available.remove(integersIn: low..<high)
            }
            allocations.append(
                .init(
                    assessment: item, additional: extra, credited: credited, scheduled: needed - remaining,
                    unscheduled: remaining, overdue: item.due.map { $0 <= now } ?? false,
                    outsideTerm: release >= deadline))
        }
        let sorted = proposed.sorted { $0.start < $1.start }
        self.proposed = sorted
        self.allocations = allocations
        // Verify on the worker building the preview. Confirming on the main
        // actor then only needs to check the revision and swap one array.
        var checked = record
        checked.sessions.removeAll { removed.contains($0.id) }
        checked.sessions.append(contentsOf: sorted)
        try checked.validate(comparedTo: record)
        self.scheduled = checked.sessions
    }

    /// A stale plan cannot drop a new manual booking or resurrect a task.
    public func apply(to current: inout AcademicRecord) throws {
        guard current == baseline else { throw ContentError("学习计划", "预览后学业数据已变动，请重新生成。") }
        current.sessions = scheduled
    }

    private static func openings(
        _ availability: [AcademicAvailability], period: DateInterval, calendar: Calendar
    ) -> [AcademicSpan] {
        let weekly = Dictionary(grouping: availability, by: \.weekday)
        var day = calendar.startOfDay(for: period.start)
        var result: [AcademicSpan] = []
        while day < period.end {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            let tomorrow = calendar.startOfDay(for: next)
            guard tomorrow > day else { break }
            func time(_ minute: Int) -> Date? {
                if minute == 1440 { return tomorrow }
                if minute == 0 { return day }
                guard
                    let date = calendar.date(
                        bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day,
                        matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward),
                    day <= date && date < tomorrow
                else { return nil }
                return date
            }
            for slot in weekly[calendar.component(.weekday, from: day)] ?? [] {
                if let a = time(slot.startMinute), let b = time(slot.endMinute),
                    let interval = AcademicSpan(a, b).clipped(to: period)
                {
                    result.append(interval)
                }
            }
            day = tomorrow
        }
        return AcademicSpan.union(result)
    }

    private static func subtract(_ occupied: [AcademicSpan], from windows: [AcademicSpan]) -> [AcademicSpan] {
        let busy = AcademicSpan.union(occupied)
        var current = 0
        var gaps: [AcademicSpan] = []
        for window in windows {
            var cursor = window.start
            while current < busy.count && busy[current].start < window.end {
                let item = busy[current]
                if item.start > cursor { gaps.append(.init(cursor, item.start)) }
                cursor = max(cursor, item.end)
                if cursor > window.end { break }
                current += 1
            }
            if cursor < window.end { gaps.append(.init(cursor, window.end)) }
        }
        return gaps
    }
}
