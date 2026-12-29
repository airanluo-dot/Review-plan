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
        var cues = [EnglishCue]()
        if text.contains("-->") {
            let parsed = try StudyDocumentParser.parse(Data(text.utf8), type: "srt")
            for item in parsed.passages {
                guard let first = item.start, let last = item.end, !item.text.contains("-->") else { throw error }
                cues.append(.init(start: first, end: last, text: item.text))
            }
        } else {
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{feff}", with: "")
                .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            let time = #"((?:\d{1,4}:)?\d{1,2}:\d{2}(?:[.,]\d{1,3})?)"#
            let pattern = try NSRegularExpression(
                pattern: #"^\[?"# + time + #"(?:\s*[-–]\s*"# + time + #")?\]?\s+(.+)$"#)
            var openEnded = false
            for line in lines where !line.isEmpty {
                try Task.checkCancellation()
                let range = NSRange(line.startIndex..., in: line)
                guard let match = pattern.firstMatch(in: line, range: range),
                    let first = Range(match.range(at: 1), in: line).flatMap({
                        StudyDocumentParser.time(String(line[$0]))
                    }),
                    let body = Range(match.range(at: 3), in: line)
                else { throw error }
                let last: TimeInterval?
                if let endpoint = Range(match.range(at: 2), in: line) {
                    guard let parsed = StudyDocumentParser.time(String(line[endpoint])) else { throw error }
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
}
