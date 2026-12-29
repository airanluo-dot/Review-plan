import Foundation
import StudyCore

public struct ParsedStudyText: Sendable {
    public let kind: ClassroomDocument.Kind
    public let passages: [StudyPassage]

    public init(kind: ClassroomDocument.Kind, passages: [StudyPassage]) {
        self.kind = kind
        self.passages = passages
    }
}

/// Local, read-only decoders for common lecture and Plaud export formats.
/// Timecodes are offsets, never inferred calendar dates.
public enum StudyDocumentParser {
    private static let invalid = ContentError("课堂资料", "未找到可读文字。请检查编码或导出格式。")
    private static let timing = ContentError("转录", "时间码不完整或先后顺序错误。请核对转录原件。")
    private static let limit = 32 << 20

    public static func parse(_ input: LearningMediaImport) throws -> ParsedStudyText {
        let ext = input.media.fileExtension
        let bytes = try FileTree.bytes(
            input.file.url, matching: input.file.stamp, limit: ext == "docx" ? 128 << 20 : limit, cancellable: true)
        return try parse(bytes, type: ext)
    }

    public static func parse(_ data: Data, type: String) throws -> ParsedStudyText {
        try Task.checkCancellation()
        let kind = type.lowercased()
        if kind == "docx" {
            return try checked(.document, WordDocument.paragraphs(data))
        }
        guard !data.isEmpty, data.count <= limit else { throw invalid }
        switch kind {
        case "csv", "tsv": return try table(data, separator: kind == "csv" ? 44 : 9)
        case "json": return try checked(.transcript, json(data))
        case "txt", "md", "markdown", "srt", "vtt":
            let encoding: String.Encoding =
                data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) ? .utf16 : .utf8
            guard var text = String(data: data, encoding: encoding), !text.contains("\0") else { throw invalid }
            if text.first == "\u{feff}" { text.removeFirst() }
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            if kind == "vtt" || kind == "srt" { return try checked(.transcript, subtitles(lines)) }
            return try paragraphs(lines)
        default: throw ContentError("课堂资料", "请使用文本、表格、转录或 DOCX 文档。")
        }
    }

    private static func checked(
        _ kind: ClassroomDocument.Kind, _ passages: [StudyPassage]
    ) throws -> ParsedStudyText {
        guard !passages.isEmpty else { throw invalid }
        try ClassroomDocument(title: "课堂资料", kind: kind, passages: passages).validate()
        return .init(kind: kind, passages: passages)
    }

    static func time(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = text.replacingOccurrences(of: ",", with: ".").split(
            separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count), pieces.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 20 }) else {
            return nil
        }
        var total = 0.0
        for (index, part) in pieces.enumerated() {
            let last = index == pieces.count - 1
            guard part.utf8.allSatisfy({ (48...57).contains($0) || (last && $0 == 46) }),
                let number = Double(part), number.isFinite, number >= 0,
                index == 0 || number < 60
            else { return nil }
            total = total * 60 + number
        }
        return total <= 864_000 ? total : nil
    }

    private static func subtitles(_ text: String) throws -> [StudyPassage] {
        var rows = [StudyPassage]()
        var block = [String]()
        func finish() throws {
            defer { block.removeAll(keepingCapacity: true) }
            guard let first = block.first else { return }
            if first == "WEBVTT" || first.hasPrefix("WEBVTT ") || first.hasPrefix("NOTE")
                || first == "STYLE" || first == "REGION"
            {
                return
            }
            let from = first.contains("-->") ? 0 : 1
            guard block.count > from + 1 else { throw timing }
            let pair = block[from].components(separatedBy: "-->")
            guard pair.count == 2, pair[0].contains(":"), pair[1].contains(":"),
                let start = time(pair[0]), let last = pair[1].split(whereSeparator: \.isWhitespace).first,
                let end = time(String(last)), start < end, (rows.last?.start ?? 0) <= start
            else { throw timing }
            var body = block.dropFirst(from + 1).joined(separator: "\n")
            var speaker: String?
            if body.hasPrefix("<v "), let stop = body.firstIndex(of: ">") {
                speaker = String(body[body.index(body.startIndex, offsetBy: 3)..<stop])
                body = String(body[body.index(after: stop)...]).replacingOccurrences(of: "</v>", with: "")
            }
            rows.append(.init(text: body, start: start, end: end, speaker: speaker))
        }
        try eachLine(text) { line in
            if line.isEmpty { try finish() } else { block.append(line) }
        }
        try finish()
        return rows
    }

    private static func eachLine(_ text: String, _ visit: (String) throws -> Void) throws {
        var tail = text[...]
        var count = 0
        while !tail.isEmpty {
            try Task.checkCancellation()
            count += 1
            guard count <= 500_000 else { throw ContentError("课堂资料", "文件行数过多，请按课次拆分。") }
            let end = tail.firstIndex(of: "\n") ?? tail.endIndex
            try visit(tail[..<end].trimmingCharacters(in: .whitespaces))
            guard end < tail.endIndex else { break }
            tail = tail[tail.index(after: end)...]
        }
    }

    /// Plaud TXT and Markdown exports can put a speaker on a line of its own,
    /// or inline after a bracketed timestamp. Preserve prose before the first cue.
    public static func paragraphs(_ text: String) throws -> ParsedStudyText {
        guard text.utf8.count <= limit else { throw invalid }
        let stamp = try NSRegularExpression(
            pattern:
                #"^(?:[-#>*\s]+)?[\[（(]?([0-9]{1,3}:[0-9]{2}(?::[0-9]{2})?(?:[.,][0-9]{1,3})?)[\]）)]?(?:\s+|$)(.*)$"#
        )
        let label = try NSRegularExpression(
            pattern:
                #"^(?:\*{1,2})?((?:Speaker|说话人|发言人|讲者|老师|教师|Teacher|Student)\s*[\p{L}0-9_-]{0,20})(?:\*{1,2})?(?:\s*[:：]\s*|$)(.*)$"#,
            options: .caseInsensitive)
        func groups(_ expression: NSRegularExpression, _ line: String) -> (String, String)? {
            guard line.utf8.count <= 128 << 10,
                let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                let left = Range(match.range(at: 1), in: line), let right = Range(match.range(at: 2), in: line)
            else { return nil }
            return (String(line[left]), String(line[right]))
        }
        var rows = [StudyPassage]()
        var lines = [String]()
        var speaker: String?
        var start: Double?
        var hasTime = false
        var lineBytes = 0
        func finish() {
            defer { lines.removeAll(keepingCapacity: true); lineBytes = 0 }
            if !lines.isEmpty {
                rows.append(.init(text: lines.joined(separator: "\n"), start: start, speaker: speaker))
                start = nil
                speaker = nil
            }
        }
        try eachLine(text) { line in
            if line.isEmpty { finish(); return }
            var remainder = line
            if let (clock, suffix) = groups(stamp, line), let time = time(clock) {
                finish()
                hasTime = true
                start = time
                remainder = suffix
            }
            if let (name, content) = groups(label, remainder), start != nil || hasTime {
                if !lines.isEmpty { finish() }
                speaker = name
                remainder = content
            }
            if !remainder.isEmpty {
                if lineBytes + remainder.utf8.count > 16 << 10 { finish() }
                lines.append(remainder)
                lineBytes += remainder.utf8.count
            }
            guard rows.count <= 100_000 else { throw invalid }
        }
        finish()
        return try checked(hasTime ? .transcript : .notes, rows)
    }

    private static let textKeys = ["text", "content", "sentence", "transcript", "transcription", "文字", "内容", "文本"]
    private static let speakerKeys = ["speaker", "speaker_name", "speakername", "speakerlabel", "发言人", "说话人"]
    private static let startKeys = ["start", "starttime", "start_time", "time", "timestamp", "开始时间", "时间码"]
    private static let endKeys = ["end", "endtime", "end_time", "结束时间"]

    private static func cue(_ fields: [String: String]) throws -> StudyPassage {
        func first(_ keys: [String]) -> String? {
            keys.compactMap { fields[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
        }
        func seconds(_ names: [String], ms: [String]) throws -> Double? {
            if let raw = first(names) {
                guard let time = time(raw) else { throw timing }
                return time
            }
            if let raw = first(ms) {
                guard let value = Double(raw), value.isFinite else { throw timing }
                return value / 1000
            }
            return nil
        }
        guard let text = first(textKeys) else { throw invalid }
        return StudyPassage(
            text: text, start: try seconds(startKeys, ms: ["start_ms", "startms"]),
            end: try seconds(endKeys, ms: ["end_ms", "endms"]), speaker: first(speakerKeys))
    }

    private static func table(_ data: Data, separator: UInt8) throws -> ParsedStudyText {
        var rows = [StudyPassage]()
        var headers = [String]()
        var transcript = false
        try DelimitedText.read(data, separator: separator, maximumColumns: 256) { number, fields in
            if fields.allSatisfy({ $0.isEmpty }) { return }
            if headers.isEmpty {
                headers = fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                let keys = Set(headers)
                transcript =
                    !keys.isDisjoint(with: textKeys)
                    && !keys.isDisjoint(with: speakerKeys + startKeys + ["startms", "start_ms"])
                if transcript {
                    guard keys.count == fields.count else { throw ContentError("CSV", "转录表头重复。") }
                    return
                }
            }
            guard headers.count == fields.count, rows.count < 100_000 else {
                throw ContentError("第 \(number) 行", "表格列数不一致或行数过多。")
            }
            if transcript {
                rows.append(try cue(Dictionary(uniqueKeysWithValues: zip(headers, fields))))
            } else {
                rows.append(.init(text: fields.joined(separator: "\t")))
            }
        }
        return try checked(transcript ? .transcript : .table, rows)
    }

    private static func json(_ bytes: Data) throws -> [StudyPassage] {
        try VaultWire.checkedJSON(bytes, maximumValues: 1_500_000)
        let object = try JSONSerialization.jsonObject(with: bytes)
        func segments(_ value: Any, depth: Int) -> [[String: Any]]? {
            guard depth < 6 else { return nil }
            if let array = value as? [[String: Any]] { return array }
            guard let fields = value as? [String: Any] else { return nil }
            for key in ["segments", "transcripts", "sentences", "utterances", "transcript", "data", "result"] {
                if let nested = fields[key], let found = segments(nested, depth: depth + 1) { return found }
            }
            if fields["text"] is String || fields["transcript"] is String { return [fields] }
            return nil
        }
        guard let list = segments(object, depth: 0), list.count <= 100_000 else { throw invalid }
        return try list.map { object in
            try Task.checkCancellation()
            var fields = [String: String]()
            for (name, item) in object {
                let name = name.lowercased()
                guard fields[name] == nil else { throw invalid }
                if let text = item as? String {
                    fields[name] = text
                } else if let number = item as? NSNumber {
                    guard !textKeys.contains(name) else { throw invalid }
                    fields[name] = number.stringValue
                }
            }
            return try cue(fields)
        }
    }
}
