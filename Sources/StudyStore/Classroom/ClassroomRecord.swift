import Foundation
import StudyCore

/// A location follows a passage UUID. Numbers and transcript timecodes are
/// optional reading aids, and are never used as identities.
public struct StudyPassage: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var text: String
    public let page: Int?
    public let start: Double?
    public let end: Double?
    public let speaker: String?

    public init(
        id: UUID = UUID(), text: String, page: Int? = nil, start: Double? = nil, end: Double? = nil,
        speaker: String? = nil
    ) {
        self.id = id
        self.text = text
        self.page = page
        self.start = start
        self.end = end
        self.speaker = speaker
    }

    public var location: String {
        var parts = [String]()
        if let page { parts.append("第 \(page) 页") }
        if let start, start.isFinite, (0...864_000).contains(start) {
            let seconds = Int(start)
            func padded(_ number: Int) -> String { number < 10 ? "0" + String(number) : String(number) }
            parts.append("\(padded(seconds / 3600)):\(padded(seconds % 3600 / 60)):\(padded(seconds % 60))")
        }
        if let speaker, !speaker.isEmpty { parts.append(speaker) }
        return parts.joined(separator: " · ")
    }

    func validate() throws {
        // Check length before scanning. Testing scalar membership keeps the
        // same whitespace set without allocating a full trimmed page.
        func containsNull() -> Bool {
            text.utf8.withContiguousStorageIfAvailable { bytes in
                guard let base = bytes.baseAddress else { return false }
                return memchr(base, 0, bytes.count) != nil
            } ?? text.utf8.contains(0)
        }
        let spaces = CharacterSet.whitespacesAndNewlines
        guard text.utf8.count <= ContentPath.maxText, !containsNull(),
            text.unicodeScalars.contains(where: { !spaces.contains($0) }),
            page.map({ (1...100_000).contains($0) }) ?? true,
            start.map({ (0...864_000).contains($0) }) ?? true,
            end.map({ $0 > (start ?? .infinity) && $0 <= 864_000 }) ?? true,
            (speaker?.utf8.count ?? 0) <= 1024
        else { throw ContentError("课堂资料", "请检查文字、页码、发言人和时间范围。") }
    }
}

public struct ClassroomDocument: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case notes, transcript, audio, pdf, picture, document, table
        public var title: String {
            switch self {
            case .notes: "笔记"
            case .transcript: "转录"
            case .audio: "录音"
            case .pdf: "PDF"
            case .picture: "图片"
            case .document: "文档"
            case .table: "表格"
            }
        }
    }

    public let id: UUID
    public var title: String
    public let kind: Kind
    public let created: Date
    public var passages: [StudyPassage]
    public let mediaID: UUID?
    public var sourceBlockID: UUID?
    public var lessonID: UUID?
    public var courseID: UUID?
    public var tags: [String]
    public var text: String { passages.map(\.text).joined(separator: "\n\n") }

    public init(
        id: UUID = UUID(), title: String, kind: Kind, created: Date = .now, passages: [StudyPassage],
        mediaID: UUID? = nil, sourceBlockID: UUID? = nil, lessonID: UUID? = nil,
        courseID: UUID? = nil, tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.created = created
        self.passages = passages
        self.mediaID = mediaID
        self.sourceBlockID = sourceBlockID
        self.lessonID = lessonID
        self.courseID = courseID
        self.tags = tags
    }

    public func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 1024,
            EventClock.valid(created), tags.count <= 100, tags.allSatisfy({ $0.utf8.count <= 200 }),
            !passages.isEmpty || (kind == .audio && mediaID != nil), passages.count <= 100_000
        else { throw ContentError("课堂资料", "请核对标题、标签与内容。无文字的录音应保留音频原件。") }
        var total = 0
        var ids = Set<UUID>([id])
        for passage in passages {
            try Task.checkCancellation()
            try passage.validate()
            total += passage.text.utf8.count
            guard total <= 32 << 20, ids.insert(passage.id).inserted else {
                throw ContentError("课堂资料", "段落编号重复或全文超过 32 MiB，请拆分后再导入。")
            }
        }
    }
}

/// Citations are constructed locally, from excerpts actually supplied to the
/// selected task. A model may select an index but never creates a trusted URL.
public struct StudyCitation: Codable, Hashable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        case block(UUID)
        case passage(document: UUID, id: UUID)
    }

    public let source: Source
    public let title: String
    public let location: String
    public let excerpt: String

    public init(source: Source, title: String, location: String = "", excerpt: String) {
        self.source = source
        self.title = title
        self.location = location
        self.excerpt = excerpt
    }

    public func resolve(in catalog: Catalog, classroom: ClassroomRecord) -> String? {
        switch source {
        case .block(let id):
            guard let path = catalog.identities[id] else { return nil }
            for lesson in catalog.lessons where path.hasPrefix(lesson.path + "/") {
                return lesson.module(for: id)?.blocks.first(where: { $0.id == id })?.text
            }
            return nil
        case .passage(let document, let id):
            return classroom.documents.first(where: { $0.id == document })?.passages.first { $0.id == id }?.text
        }
    }
}

public enum ClassroomTask: String, Codable, CaseIterable, Identifiable, Sendable {
    case organize, summary, homework, vocabulary, cards, exercises, question
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .organize: "整理课堂笔记"
        case .summary: "提炼摘要与重点"
        case .homework: "提取作业与知识点"
        case .vocabulary: "提取词汇"
        case .cards: "制作复习卡"
        case .exercises: "生成练习"
        case .question: "按资料问答"
        }
    }
}

public struct StudySuggestion: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Identifiable, Sendable {
        case note, concept, homework, word, card, exercise, answer
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .note: "笔记"
            case .concept: "知识点"
            case .homework: "作业"
            case .word: "词汇"
            case .card: "复习卡"
            case .exercise: "练习"
            case .answer: "回答"
            }
        }
    }
    public let id: UUID
    public var kind: Kind
    public var prompt: String
    public var answer: String
    public var explanation: String
    public var citations: [StudyCitation]
    public var due: Date?

    public init(
        id: UUID = UUID(), kind: Kind, prompt: String, answer: String = "", explanation: String = "",
        citations: [StudyCitation], due: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.prompt = prompt
        self.answer = answer
        self.explanation = explanation
        self.citations = citations
        self.due = due
    }

    public func validate() throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            ![.card, .exercise, .answer].contains(kind)
                || !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            (1...24).contains(citations.count),
            [prompt, answer, explanation].allSatisfy({ $0.utf8.count <= 64 << 10 }),
            citations.allSatisfy({
                !$0.excerpt.isEmpty && $0.excerpt.utf8.count <= 32 << 10
                    && $0.title.utf8.count <= 8192 && $0.location.utf8.count <= 2048
            }), due.map(EventClock.valid) ?? true
        else { throw ContentError("整理结果", "请填写内容和必要的答案，并核对引用与日期。") }
    }
}

public struct ClassroomResult: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let task: ClassroomTask
    public let question: String
    public let model: String?
    public var suggestions: [StudySuggestion]
    public var title: String {
        task == .question
            ? String(question.prefix(100)) : suggestions.first.map { String($0.prompt.prefix(100)) } ?? task.title
    }

    public init(
        id: UUID = UUID(), date: Date = .now, task: ClassroomTask, question: String = "",
        model: String? = nil, suggestions: [StudySuggestion]
    ) {
        self.id = id
        self.date = date
        self.task = task
        self.question = question
        self.model = model
        self.suggestions = suggestions
    }

    public func validate() throws {
        guard (1...200).contains(suggestions.count), question.utf8.count <= 16_384,
            (model?.utf8.count ?? 0) <= 256, EventClock.valid(date)
        else { throw ContentError("整理结果", "请至少选择一项内容，每次最多保存 200 项。") }
        for item in suggestions { try item.validate() }
    }
}

public struct ClassroomRecord: Equatable, Codable, Sendable {
    public var documents: [ClassroomDocument] = []
    public var results: [ClassroomResult] = []
    public init() {}

    public var recordIDs: [UUID] {
        documents.flatMap { [$0.id] + $0.passages.map(\.id) }
            + results.flatMap { [$0.id] + $0.suggestions.map(\.id) }
    }
    public var mediaIDs: Set<UUID> { Set(documents.compactMap(\.mediaID)) }

    public func validate() throws { try validate(comparedTo: nil) }

    func validate(comparedTo previous: Self?) throws {
        let ids = recordIDs
        guard Set(ids).count == ids.count else { throw ContentError("课堂资料", "记录编号重复，未写入。") }
        let priorDocs = Dictionary(uniqueKeysWithValues: (previous?.documents ?? []).map { ($0.id, $0) })
        let priorResults = Dictionary(uniqueKeysWithValues: (previous?.results ?? []).map { ($0.id, $0) })
        for document in documents where priorDocs[document.id] != document { try document.validate() }
        for result in results where priorResults[result.id] != result { try result.validate() }
    }

    public var searchItems: [LearningSearchItem] {
        documents.map {
            LearningSearchItem(
                id: $0.id, area: .classroom, title: $0.title,
                detail: $0.tags.joined(separator: " ") + "\n" + $0.text)
        }
            + results.map {
                LearningSearchItem(
                    id: $0.id, area: .classroom, title: $0.title,
                    detail: $0.suggestions.map { [$0.prompt, $0.answer, $0.explanation].joined(separator: " ") }
                        .joined(separator: "\n"))
            }
    }
}
