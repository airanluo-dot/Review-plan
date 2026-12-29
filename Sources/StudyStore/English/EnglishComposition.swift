import Foundation
import StudyCore

public struct EnglishParagraph: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public var note: String
    public var wordIDs: [UUID]

    public init(id: UUID = UUID(), text: String, note: String = "", wordIDs: [UUID] = []) {
        self.id = id
        self.text = text
        self.note = note
        self.wordIDs = wordIDs
    }
}

public struct EnglishReadingQuestion: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var paragraphID: UUID
    public var prompt: String
    public var answer: String
    public var explanation: String
    public var distractors: [String]
    public var reviews = [VaultReviewEvent]()

    public init(
        id: UUID = UUID(), paragraphID: UUID, prompt: String, answer: String,
        explanation: String = "", distractors: [String] = []
    ) {
        self.id = id
        self.paragraphID = paragraphID
        self.prompt = prompt
        self.answer = answer
        self.explanation = explanation
        self.distractors = distractors
    }

    public mutating func record(_ feedback: VaultReviewEvent.Result, date: Date = .now) {
        reviews.append(VaultReviewEvent(subjectID: id, role: "block", date: date, result: feedback))
    }
}

public struct EnglishPassage: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var paragraphs: [EnglishParagraph]
    public var questions = [EnglishReadingQuestion]()
    public let sourceBlockID: UUID?
    public let documentID: UUID?
    public let date: Date

    public init(
        id: UUID = UUID(), title: String, text: String, sourceBlockID: UUID? = nil, documentID: UUID? = nil,
        date: Date = .now
    ) {
        self.id = id
        self.title = title
        self.sourceBlockID = sourceBlockID
        self.documentID = documentID
        self.date = date
        paragraphs = text.split(whereSeparator: \.isNewline).compactMap {
            let value = String($0).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : EnglishParagraph(text: value)
        }
    }

    /// Test the location of a detail rather than invent facts. Only quote a
    /// complete sentence or clause that appears in exactly one paragraph.
    public func detailQuestions(limit: Int = 8) throws -> [EnglishReadingQuestion] {
        guard paragraphs.count >= 2, limit > 0 else { return [] }
        let labels = paragraphs.indices.map { "第 \($0 + 1) 段" }
        var questions = [EnglishReadingQuestion]()
        for (index, paragraph) in paragraphs.enumerated() {
            try Task.checkCancellation()
            let sentences = paragraph.text.components(separatedBy: CharacterSet(charactersIn: ".!?。！？"))
            guard
                let quote = sentences.map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: {
                    (20...250).contains($0.utf8.count) && $0.split(whereSeparator: \.isWhitespace).count >= 4
                })
            else { continue }
            let prompt = "哪一段提到以下细节？\n“\(quote)”"
            guard !self.questions.contains(where: { $0.prompt == prompt }),
                !paragraphs.contains(where: {
                    $0.id != paragraph.id && $0.text.localizedCaseInsensitiveContains(quote)
                })
            else { continue }
            let distractors = labels.enumerated().filter { $0.offset != index }.map(\.element).shuffled()
            questions.append(
                .init(
                    paragraphID: paragraph.id, prompt: prompt, answer: labels[index], explanation: paragraph.text,
                    distractors: Array(distractors.prefix(3))))
            if questions.count == min(30, limit) { break }
        }
        return questions
    }
}

public struct EnglishRevision: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let body: String
    public let note: String

    public init(id: UUID = UUID(), date: Date = .now, body: String, note: String = "") {
        self.id = id
        self.date = date
        self.body = body
        self.note = note
    }

    public var words: Int { Self.wordCount(in: body) }

    public static func wordCount(in text: String) -> Int {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && !"'’-".contains($0) })
            .lazy.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
    }

    public struct Change: Equatable, Sendable {
        public enum Kind: Sendable, Equatable { case unchanged, added, removed }
        public let kind: Kind
        public let text: String
    }

    /// Bound diff work for very long drafts. A coarse replacement still shows
    /// all text and never changes the authoritative strings in either revision.
    public func changes(since old: Self) -> [Change] {
        let prior = old.body.components(separatedBy: "\n")
        let next = body.components(separatedBy: "\n")
        guard prior.count <= 700, next.count <= 700,
            old.body.utf8.count + body.utf8.count < 300_000
        else {
            return old.body == body
                ? [.init(kind: .unchanged, text: body)]
                : [.init(kind: .removed, text: old.body), .init(kind: .added, text: body)]
        }
        var added = Set<Int>(), removed = Set<Int>()
        for change in next.difference(from: prior) {
            switch change {
            case .insert(let offset, _, _): added.insert(offset)
            case .remove(let offset, _, _): removed.insert(offset)
            }
        }
        var result = [Change]()
        var i = 0, j = 0
        while i < prior.count || j < next.count {
            if i < prior.count, removed.contains(i) || j == next.count {
                result.append(.init(kind: .removed, text: prior[i]))
                i += 1
            } else if j < next.count, added.contains(j) || i == prior.count {
                result.append(.init(kind: .added, text: next[j]))
                j += 1
            } else {
                result.append(.init(kind: .unchanged, text: next[j]))
                i += 1
                j += 1
            }
        }
        return result
    }
}

public struct EnglishEssay: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var prompt: String
    public var wordGoal: Int
    public var revisions: [EnglishRevision]
    public let sourceBlockID: UUID?

    public init(
        id: UUID = UUID(), title: String, prompt: String = "", wordGoal: Int = 250,
        revisions: [EnglishRevision] = [], sourceBlockID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.wordGoal = wordGoal
        self.revisions = revisions
        self.sourceBlockID = sourceBlockID
    }
}
