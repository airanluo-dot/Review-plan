import Foundation
import StudyCore

extension AcademicTranscript {
    /// The transcript is a calculated report. Only item-level CSV and JSON
    /// can be imported, to avoid adding a summary grade as a second assessment.
    public func csv(school: AcademicSchool, term: AcademicTerm) -> Data {
        var output = AcademicCSV.line([
            "学校", "学期", "课程", "计入学分", "当前总评（%）", "等级", "绩点", "剩余权重（%）", "目标（%）", "课程 UUID",
        ])
        for row in rows {
            let credit = row.grade.band == nil ? 0 : row.course.credits
            output += AcademicCSV.line([
                school.title, term.title, row.course.title, String(credit),
                row.grade.current.map { String($0) } ?? "", row.grade.band?.mark ?? "",
                row.grade.band.map { String($0.points) } ?? "",
                row.grade.remainingPercent.map { String($0) } ?? "", String(row.course.targetPercent),
                row.course.id.uuidString,
            ])
        }
        return Data(output.utf8)
    }
}

/// iCalendar is an explicit local export, with no EventKit authorization or
/// background calendar writes. UUIDs remain stable across repeat exports.
extension AcademicCalendar {
    public func iCalendar(at date: Date) throws -> Data {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = Calendar(identifier: .gregorian)
        clock.timeZone = .gmt
        clock.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let timestamp = clock.string(from: date)
        var output = ""
        func line(_ value: String) {
            // RFC 5545: at most 75 octets per physical line, never splitting
            // a UTF-8 sequence. Count the continuation space.
            var used = 0
            for scalar in value.unicodeScalars {
                let bytes = scalar.utf8.count
                if used + bytes > 75 {
                    output += "\r\n "
                    used = 1
                }
                output.unicodeScalars.append(scalar)
                used += bytes
            }
            output += "\r\n"
        }
        func escaped(_ raw: String) -> String {
            raw.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: ",", with: "\\,")
                .replacingOccurrences(of: ";", with: "\\;")
        }
        line("BEGIN:VCALENDAR")
        line("VERSION:2.0")
        line("PRODID:-//ReviewPlan//Academic Calendar//ZH")
        for item in items where item.occupied || item.upcoming {
            try Task.checkCancellation()
            line("BEGIN:VEVENT")
            line("UID:" + item.id.uuidString.lowercased() + "@reviewplan.local")
            line("DTSTAMP:" + timestamp)
            line("DTSTART:" + clock.string(from: item.start))
            if item.end > item.start { line("DTEND:" + clock.string(from: item.end)) }
            if item.kind == .deadline { line("TRANSP:TRANSPARENT") }
            let prefix = item.kind == .deadline ? "截止 · " : (item.kind == .exam ? "考试 · " : "")
            line("SUMMARY:" + escaped(prefix + item.title))
            line("END:VEVENT")
        }
        line("END:VCALENDAR")
        return Data(output.utf8)
    }
}
