import Foundation
import StudyCore

/// Shared CSV limits and spreadsheet-safe escaping for academic tables.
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
        guard let first = value.unicodeScalars.first else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(first)
            || CharacterSet.controlCharacters.contains(first)
            || "'=+-@＝＋－＠".unicodeScalars.contains(first)
    }

    /// Bound expansion as the table grows. Repeating a long course title
    /// across many rows must not allocate an oversized intermediate string.
    struct Writer {
        private(set) var bytes: Data
        private var count = 0

        init(_ header: [String]) {
            bytes = Data(Self.line(header).utf8)
        }

        mutating func append(_ fields: [String]) throws {
            try Task.checkCancellation()
            guard count < 100_000 else {
                throw ContentError("导出 CSV", "表格超过 100000 行，请改用学业数据 JSON。")
            }
            let row = Self.line(fields)
            guard bytes.count + row.utf8.count <= AcademicCSV.maximumBytes else {
                throw ContentError("导出 CSV", "表格超过 16 MiB，请改用学业数据 JSON。")
            }
            bytes.append(contentsOf: row.utf8)
            count += 1
        }

        private static func line(_ fields: [String]) -> String {
            fields.map { field in
                // Quoting alone does not prevent spreadsheet formula evaluation.
                let prefix = AcademicCSV.protect(field) ? "\"'" : "\""
                let value =
                    field.utf8.contains(34)
                    ? field.replacingOccurrences(of: "\"", with: "\"\"") : field
                return prefix + value + "\""
            }.joined(separator: ",") + "\r\n"
        }
    }

    static func parse(_ data: Data, template: [String], consume: (Row) throws -> Void) throws {
        var headers: [String] = []
        try DelimitedText.read(data, maximumColumns: template.count) { line, raw in
            let row = raw.map { field in
                if field.unicodeScalars.first == "'" {
                    let raw = String(field.unicodeScalars.dropFirst())
                    if protect(raw) { return raw }
                }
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

        func choice<T: RawRepresentable>(_ key: String, default fallback: T) throws -> T
        where T.RawValue == String {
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
