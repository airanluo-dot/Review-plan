import Foundation
import StudyCore

/// Small strict RFC 4180 reader for the two explicitly versioned exports.
/// A UTF-8 BOM and CRLF/LF are accepted, including multiline quoted fields.
enum AcademicCSV {
    static let maximumBytes = DelimitedText.maximumBytes
    static let gradeFields = [
        "id", "courseID", "course", "title", "kind", "status", "score", "possible", "weight", "due",
        "predictedScore", "estimatedMinutes", "examMinutes", "blockID", "note",
    ]
    static let timetableFields = [
        "id", "courseID", "course", "title", "kind", "status", "start", "minutes", "units", "location",
        "assessmentID", "makeupForID", "automatic",
    ]

    private static func protect(_ value: String) -> Bool {
        guard let first = value.first else { return false }
        if first == "'" || first.isWhitespace { return true }
        return "=+-@＝＋－＠".contains(first)
    }

    static func line(_ fields: [String]) -> String {
        fields.map { field in
            // CSV quoting alone cannot stop a spreadsheet evaluating a formula.
            let value = (protect(field) ? "'" : "") + field
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: ",") + "\r\n"
    }

    static func parse(_ data: Data, template: [String], consume: (Row) throws -> Void) throws {
        var headers: [String] = []
        try DelimitedText.read(data, maximumColumns: template.count) { line, raw in
            let row = raw.map { field in
                if field.hasPrefix("'"), protect(String(field.dropFirst())) { return String(field.dropFirst()) }
                return field
            }
            if row.count == 1, row[0].isEmpty { return }
            if headers.isEmpty {
                guard Set(row).count == row.count, Set(row).isSubset(of: template), row.contains("title") else {
                    throw ContentError("CSV 表头", "需要 title，其他列名须与模板相同且不可重复。")
                }
                headers = row
                return
            }
            guard row.count == headers.count else {
                throw ContentError("CSV 第 \(line) 条记录", "字段数量与表头不符。")
            }
            try consume(.init(number: line, fields: Dictionary(uniqueKeysWithValues: zip(headers, row))))
        }
        guard !headers.isEmpty else { throw ContentError("CSV", "缺少表头。") }
    }

    struct Row {
        let number: Int
        let fields: [String: String]

        func problem(_ key: String) -> ContentError {
            ContentError("CSV 第 \(number) 条记录", "字段 \(key) 缺失或格式错误。")
        }

        func value(_ key: String) -> String? {
            guard let field = fields[key], !field.isEmpty else { return nil }
            return field
        }

        func uuid(_ key: String) throws -> UUID? {
            guard let field = value(key) else { return nil }
            guard let id = UUID(uuidString: field) else { throw problem(key) }
            return id
        }

        func date(_ key: String) throws -> Date? {
            guard let field = value(key) else { return nil }
            guard field.utf8.count > 10, let date = EventClock.parse(field) else { throw problem(key) }
            return date
        }

        func numeric<T: LosslessStringConvertible>(_ key: String) throws -> T? {
            guard let field = value(key) else { return nil }
            guard let number = T(field) else { throw problem(key) }
            return number
        }

        func choice<T: RawRepresentable>(_ key: String, default fallback: T) throws -> T where T.RawValue == String {
            guard let field = value(key) else { return fallback }
            guard let option = T(rawValue: field) else { throw problem(key) }
            return option
        }

        func assessment(course: UUID?) throws -> AcademicAssessment {
            guard let resolved = try uuid("courseID") ?? course else { throw problem("courseID") }
            var item = try AcademicAssessment(
                id: uuid("id") ?? UUID(), courseID: resolved, title: value("title") ?? "",
                kind: choice("kind", default: .homework), due: date("due"), blockID: uuid("blockID"))
            item.score = try numeric("score")
            item.status = try choice("status", default: item.score == nil ? .notSubmitted : .graded)
            item.possible = try numeric("possible") ?? 100
            item.weight = try numeric("weight") ?? 1
            item.predictedScore = try numeric("predictedScore")
            item.estimatedMinutes = try numeric("estimatedMinutes") ?? 60
            item.examMinutes = try numeric("examMinutes") ?? 90
            item.note = value("note") ?? ""
            return item
        }

        func session(course: UUID?) throws -> AcademicSession {
            guard let resolved = try uuid("courseID") ?? course else { throw problem("courseID") }
            guard let start = try date("start") else { throw problem("start") }
            var item = try AcademicSession(
                id: uuid("id") ?? UUID(), courseID: resolved, title: value("title") ?? "",
                kind: choice("kind", default: .lesson), start: start, minutes: numeric("minutes") ?? 60)
            item.status = try choice("status", default: .planned)
            item.units = try numeric("units") ?? item.units
            item.location = value("location") ?? ""
            item.assessmentID = try uuid("assessmentID")
            item.makeupForID = try uuid("makeupForID")
            item.automatic = try numeric("automatic") ?? false
            return item
        }
    }
}
