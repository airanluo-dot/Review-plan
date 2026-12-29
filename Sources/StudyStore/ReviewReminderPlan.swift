import Foundation
import StudyCore

/// The scheduler needs just a date per library. A removed block stays in
/// private history, but must no longer create notifications.
public enum ReviewReminderPlan {
    public static func firstDue(
        catalog: Catalog, personal: Personal, english: EnglishRecord = .init()
    ) throws -> Date? {
        let active = (Array(personal.reviewEvents.values) + english.blockPractice()).filter {
            $0.role == "block" && catalog.roles[$0.subjectID] == "block"
        }
        let first = try ReviewMemory.project(active).values.lazy.map(\.due).min()
        return try [first, english.firstDue(personal: personal)].compactMap { $0 }.min()
    }

    /// One key per local civil day, shared by every library and window.
    public static func key(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return [parts.era, parts.year, parts.month, parts.day].map { String($0 ?? 0) }.joined(separator: "-")
    }

    /// Nonrepeating requests allow rescheduling when the earliest due date
    /// moves. Use calendar days (including DST transitions), never 86400s.
    public static func dates(
        firstDue: Date?, minuteOfDay: Int, now: Date, calendar: Calendar, attempted: Set<String>
    ) -> [Date] {
        guard let firstDue, (0..<1440).contains(minuteOfDay) else { return [] }
        let start = calendar.startOfDay(for: max(now, firstDue))
        var dates = [Date]()
        for index in 0..<14 {
            guard let day = calendar.date(byAdding: .day, value: index, to: start),
                !attempted.contains(key(day, calendar: calendar)),
                let date = calendar.date(
                    bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: day,
                    matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward),
                date > now, calendar.isDate(date, inSameDayAs: day)
            else { continue }
            dates.append(date)
        }
        return dates
    }
}
