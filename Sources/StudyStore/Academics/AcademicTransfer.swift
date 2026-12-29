import Foundation
import StudyCore

/// Interchange is explicitly separate from shared course material. An import
/// is an additive preview that refuses any changed UUID. Editing an item in
/// situ is the only way to replace an existing mark through this interface.
public enum AcademicTransfer: String, CaseIterable, Sendable {
    case grades, timetable, archive

    private struct Archive: Codable {
        let version: Int
        let academics: AcademicRecord
    }

    public var fileExtension: String { self == .archive ? "json" : "csv" }

    public func export(_ record: AcademicRecord) throws -> Data {
        try record.validate()
        if self == .archive {
            guard record.timer == nil else { throw ContentError("导出学业数据", "请先结束正在进行的专注计时。") }
            let data = try VaultWire.encode(Archive(version: 1, academics: record))
            guard data.count <= ContentPath.maxFile else { throw ContentError("导出学业数据", "文件超过 128 MiB。") }
            return data
        }
        let titles = Dictionary(uniqueKeysWithValues: record.courses.map { ($0.id, $0.title) })
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .gmt
        func timestamp(_ date: Date) -> String {
            let seconds = date.timeIntervalSinceReferenceDate
            var whole = floor(seconds)
            var nanos = Int(((seconds - whole) * 1_000_000_000).rounded())
            if nanos == 1_000_000_000 { whole += 1; nanos = 0 }
            let base = formatter.string(from: Date(timeIntervalSinceReferenceDate: whole))
            if nanos == 0 { return base }
            return String(base.dropLast()) + String(format: ".%09dZ", nanos)
        }
        func optional(_ score: Double?) -> String { score.map { String($0) } ?? "" }
        let template = self == .grades ? AcademicCSV.gradeFields : AcademicCSV.timetableFields
        var text = AcademicCSV.line(template)
        if self == .grades {
            for item in record.assessments {
                try Task.checkCancellation()
                let fields: [String] = [
                    item.id.uuidString, item.courseID.uuidString, titles[item.courseID] ?? "", item.title,
                    item.kind.rawValue, item.status.rawValue, optional(item.score), String(item.possible),
                    String(item.weight), item.due.map(timestamp) ?? "", optional(item.predictedScore),
                    String(item.estimatedMinutes), String(item.examMinutes), item.blockID?.uuidString ?? "", item.note,
                ]
                text += AcademicCSV.line(fields)
            }
        } else {
            for item in record.sessions {
                try Task.checkCancellation()
                let fields: [String] = [
                    item.id.uuidString, item.courseID.uuidString, titles[item.courseID] ?? "", item.title,
                    item.kind.rawValue, item.status.rawValue, timestamp(item.start), String(item.minutes),
                    String(item.units), item.location, item.assessmentID?.uuidString ?? "",
                    item.makeupForID?.uuidString ?? "", String(item.automatic),
                ]
                text += AcademicCSV.line(fields)
            }
        }
        guard text.utf8.count <= AcademicCSV.maximumBytes else {
            throw ContentError("导出 CSV", "表格超过 16 MiB，请改用学业数据 JSON。")
        }
        return Data(text.utf8)
    }

    public func preview(
        _ data: Data, into record: AcademicRecord, fallbackCourseID: UUID? = nil
    ) throws -> AcademicImport {
        var incoming = AcademicRecord()
        var generated = 0
        var count = 0
        let fallback = record.courses.first { $0.id == fallbackCourseID }
        func check(_ row: AcademicCSV.Row) throws {
            count += 1
            guard count <= 100_000 else { throw ContentError("CSV", "一次最多导入 100000 项。") }
            if row.value("id") == nil { generated += 1 }
            if row.value("courseID") == nil, let name = row.value("course"), name != fallback?.title {
                throw ContentError("CSV 第 \(row.number) 条记录", "课程名称与当前课程不同，请提供准确的 courseID。")
            }
        }
        switch self {
        case .grades:
            try AcademicCSV.parse(data, template: AcademicCSV.gradeFields) { row in
                try check(row)
                incoming.assessments.append(try row.assessment(course: fallbackCourseID))
            }
        case .timetable:
            try AcademicCSV.parse(data, template: AcademicCSV.timetableFields) { row in
                try check(row)
                incoming.sessions.append(try row.session(course: fallbackCourseID))
            }
        case .archive:
            guard data.count <= ContentPath.maxFile else { throw ContentError("学业数据", "文件超过 128 MiB。") }
            do {
                try VaultWire.checkedJSON(data, maximumValues: data.count)
                let decoder = JSONDecoder()
                let archive = try decoder.decode(Archive.self, from: data)
                guard archive.version == 1, archive.academics.timer == nil else {
                    throw ContentError("学业数据", "不支持此版本或仍有未结束的专注计时。")
                }
                let encoded = try VaultWire.encode(archive)
                if data != encoded {
                    guard try decoder.decode(VaultValue.self, from: encoded) == decoder.decode(VaultValue.self, from: data)
                    else { throw ContentError("学业数据", "存在未知字段或无法完整保留的值。") }
                }
                incoming = archive.academics
            } catch let error as ContentError {
                throw error
            } catch {
                throw ContentError("学业数据", "无法识别这个 JSON 文件。")
            }
            try incoming.validate()
        }
        return try AcademicImport(existing: record, incoming: incoming, generated: generated)
    }
}

public struct AcademicImport: Sendable {
    public let added: Int
    public let unchanged: Int
    public let generated: Int
    public let sample: [String]
    public let newConflicts: Int
    public let result: AcademicRecord
    private let baseline: AcademicRecord

    fileprivate init(existing: AcademicRecord, incoming: AcademicRecord, generated: Int) throws {
        self.generated = generated
        try existing.validate()
        let ids = incoming.recordIDs
        guard Set(ids).count == ids.count else { throw ContentError("导入学业数据", "文件中有重复的编号。") }
        baseline = existing
        var target = existing
        var labels: [String] = []
        var added = 0
        let names = (existing.courses + incoming.courses).reduce(into: [UUID: String]()) { $0[$1.id] = $1.title }
        func insert<T: Identifiable & Equatable>(
            _ path: WritableKeyPath<AcademicRecord, [T]>, title: (T) -> String
        ) throws where T.ID == UUID {
            let known = Dictionary(uniqueKeysWithValues: existing[keyPath: path].map { ($0.id, $0) })
            var inserted: [T] = []
            for item in incoming[keyPath: path] {
                try Task.checkCancellation()
                if let prior = known[item.id] {
                    guard prior == item else {
                        throw ContentError("导入学业数据", "同一编号已有不同记录，请先核对。没有替换现有数据。")
                    }
                } else {
                    inserted.append(item)
                    if labels.count < 12 { labels.append(title(item)) }
                }
            }
            added += inserted.count
            target[keyPath: path].append(contentsOf: inserted)
        }
        try insert(\.schools) { "学校 · " + $0.title }
        try insert(\.terms) { "学期 · " + $0.title }
        try insert(\.courses) { "课程 · " + $0.title }
        try insert(\.topics) { "目录 · " + $0.title }
        try insert(\.assessments) { (names[$0.courseID] ?? "成绩") + " · " + $0.title }
        try insert(\.sessions) { (names[$0.courseID] ?? "课表") + " · " + $0.title }
        try insert(\.purchases) { "已购 \($0.units) 课时" }
        try insert(\.availability) { _ in "每周可用时间" }
        try insert(\.focus) { "专注 · " + $0.title }
        try target.validate()
        self.added = added
        self.unchanged = ids.count - added
        self.sample = labels
        self.newConflicts = AcademicCalendar(record: target).conflicts
            .subtracting(AcademicCalendar(record: existing).conflicts).count
        self.result = target
    }

    public func apply(to current: inout AcademicRecord) throws {
        guard current == baseline else { throw ContentError("导入学业数据", "预览后学业记录已变动，请重新导入。") }
        current = result
    }
}
