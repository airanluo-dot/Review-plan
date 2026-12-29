import Foundation
import StudyCore

extension AcademicTranscript {
    /// A calculated summary is separate from the gradebook and the official
    /// transcript CSV. Never re-import a summary as another assessment.
    public func csv(school: AcademicSchool, term: AcademicTerm) throws -> Data {
        guard term.schoolID == school.id, rows.allSatisfy({ $0.course.termID == term.id }) else {
            throw ContentError("成绩汇总", "所选学期与课程不一致，请重新核对。")
        }
        var writer = AcademicCSV.Writer([
            "学校", "学期", "课程", "课程学分", "计入学分", "成绩来源", "当前总评（%）", "等级", "绩点", "剩余权重（%）", "目标（%）", "课程 UUID",
            "学期 GPA",
        ])
        for row in rows {
            let credit = row.band == nil ? 0 : row.course.credits
            try writer.append([
                school.title, term.title, row.course.title, String(row.course.credits), String(credit),
                row.course.officialGrade == nil ? "评分项目" : "学校公布", row.percent.map { String($0) } ?? "",
                row.band?.mark ?? "",
                row.band.map { String($0.points) } ?? "",
                row.course.officialGrade == nil ? row.grade.remainingPercent.map { String($0) } ?? "" : "",
                String(row.course.targetPercent),
                row.course.id.uuidString, "",
            ])
        }
        try writer.append([
            school.title, term.title, provisional ? "学期合计（暂估）" : "学期合计",
            String(rows.reduce(0.0) { $0 + $1.course.credits }), String(credits),
            "", "", "", "", "", "", "", gpa.map { String($0) } ?? "",
        ])
        return writer.bytes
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
            guard output.utf8.count <= ContentPath.maxFile - 16 else {
                throw ContentError("日历", "日历文件超过 128 MiB，请选择课程表 CSV 或完整学业数据 JSON。")
            }
        }
        line("END:VCALENDAR")
        return Data(output.utf8)
    }
}
