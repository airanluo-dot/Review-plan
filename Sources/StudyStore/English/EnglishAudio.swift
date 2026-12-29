import Foundation
import StudyCore

public struct EnglishCue: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(id: UUID = UUID(), start: TimeInterval, end: TimeInterval, text: String = "") {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
    }

    public func check(duration: TimeInterval) throws {
        guard duration.isFinite, start.isFinite, end.isFinite, start >= 0, end <= duration, end - start >= 0.05
        else { throw ContentError("精听", "请把起止点设在音频内，至少间隔 0.05 秒。") }
        try EnglishText.check(text, "逐句文本", limit: 32_768)
    }
}

public struct EnglishTake: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let mediaID: UUID
    public let date: Date
    public let duration: TimeInterval
    public let sourceStart: TimeInterval
    public let sourceEnd: TimeInterval
    public var note: String

    public init(
        id: UUID = UUID(), mediaID: UUID, date: Date = .now, duration: TimeInterval,
        sourceStart: TimeInterval, sourceEnd: TimeInterval, note: String = ""
    ) {
        self.id = id
        self.mediaID = mediaID
        self.date = date
        self.duration = duration
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.note = note
    }
}

public struct EnglishTrack: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let mediaID: UUID
    public var title: String
    public var documentID: UUID?
    public let duration: TimeInterval
    public let date: Date
    public var cues = [EnglishCue]()
    public var takes = [EnglishTake]()

    public init(id: UUID = UUID(), mediaID: UUID, title: String, duration: TimeInterval, date: Date = .now) {
        self.id = id
        self.mediaID = mediaID
        self.title = title
        self.duration = duration
        self.date = date
    }

    public mutating func save(_ cue: EnglishCue) throws {
        try cue.check(duration: duration)
        if let i = cues.firstIndex(where: { $0.id == cue.id }) {
            cues[i] = cue
        } else {
            cues.append(cue)
        }
        cues.sort { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
    }
}

/// Parse known timing conventions, never invent timings for an untimed source.
/// A malformed numbered cue fails the entire import before existing cues change.
public enum EnglishTimedText {
    public static func parse(_ text: String, duration: TimeInterval) throws -> [EnglishCue] {
        try EnglishText.check(text, "字幕", limit: 8 * 1_024 * 1_024, required: true)
        guard duration.isFinite, duration >= 0.05 else { throw error }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{feff}", with: "")
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var cues = [EnglishCue]()
        if text.contains("-->") {
            var i = 0
            while i < lines.count {
                try Task.checkCancellation()
                let line = lines[i]
                i += 1
                if line.isEmpty || line.hasPrefix("WEBVTT") { continue }
                if line.hasPrefix("NOTE") || line == "STYLE" || line == "REGION" {
                    while i < lines.count, !lines[i].isEmpty { i += 1 }
                    continue
                }
                if !line.contains("-->"), i < lines.count, lines[i].contains("-->") { continue }
                let markers = line.components(separatedBy: "-->")
                guard markers.count == 2, let first = seconds(markers[0]),
                    let right = markers.last?.split(whereSeparator: \.isWhitespace).first,
                    let last = seconds(String(right))
                else { throw error }
                var content = [String]()
                while i < lines.count, !lines[i].isEmpty {
                    guard !lines[i].contains("-->") else { throw error }
                    content.append(lines[i])
                    i += 1
                }
                guard !content.isEmpty else { throw error }
                cues.append(.init(start: first, end: last, text: content.joined(separator: "\n")))
            }
        } else {
            let time = #"((?:\d{1,4}:)?\d{1,2}:\d{2}(?:[.,]\d{1,3})?)"#
            let pattern = try NSRegularExpression(
                pattern: #"^\[?"# + time + #"(?:\s*[-–]\s*"# + time + #")?\]?\s+(.+)$"#)
            var openEnded = false
            for line in lines where !line.isEmpty {
                try Task.checkCancellation()
                let range = NSRange(line.startIndex..., in: line)
                guard let match = pattern.firstMatch(in: line, range: range),
                    let first = Range(match.range(at: 1), in: line).flatMap({ seconds(String(line[$0])) }),
                    let body = Range(match.range(at: 3), in: line)
                else { throw error }
                let last: TimeInterval?
                if let endpoint = Range(match.range(at: 2), in: line) {
                    guard let parsed = seconds(String(line[endpoint])) else { throw error }
                    last = parsed
                } else {
                    last = nil
                }
                if openEnded { cues[cues.count - 1].end = first }
                cues.append(.init(start: first, end: last ?? duration, text: String(line[body])))
                openEnded = last == nil
            }
        }
        guard !cues.isEmpty, cues.count <= 50_000 else { throw error }
        var prior: TimeInterval = 0
        for cue in cues {
            try cue.check(duration: duration)
            guard cue.start >= prior else { throw error }
            prior = cue.start
        }
        return cues
    }

    private static var error: ContentError {
        ContentError("精听", "未能确认时间范围。请使用 SRT、VTT 或每行以 [分:秒] 开头的转录，并检查顺序和时长。")
    }

    private static func seconds(_ string: String) -> TimeInterval? {
        let value = string.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let fields = value.components(separatedBy: ":")
        guard (2...3).contains(fields.count) else { return nil }
        let parts = fields[fields.count - 1].components(separatedBy: ".")
        func digits(_ s: String, _ length: ClosedRange<Int>) -> Bool {
            length.contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) }
        }
        guard (1...2).contains(parts.count), digits(parts[0], 2...2),
            parts.count == 1 || digits(parts[1], 1...3), let second = Double(fields[fields.count - 1]),
            second < 60, digits(fields[fields.count - 2], 1...2), let minute = Int(fields[fields.count - 2]),
            minute < 60
        else { return nil }
        var hour = 0
        if fields.count == 3 {
            guard digits(fields[0], 1...4), let value = Int(fields[0]) else { return nil }
            hour = value
        }
        return TimeInterval(hour * 3600 + minute * 60) + second
    }
}
