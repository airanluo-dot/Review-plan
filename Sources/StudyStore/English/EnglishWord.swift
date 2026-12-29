import Foundation
import StudyCore

public enum EnglishPart: String, Codable, CaseIterable, Sendable {
    case unknown, noun, verb, adjective, adverb, pronoun, preposition, conjunction, determiner, interjection, phrase

    public var label: String {
        switch self {
        case .unknown: "待确认"
        case .noun: "名词"
        case .verb: "动词"
        case .adjective: "形容词"
        case .adverb: "副词"
        case .pronoun: "代词"
        case .preposition: "介词"
        case .conjunction: "连词"
        case .determiner: "限定词"
        case .interjection: "感叹词"
        case .phrase: "短语"
        }
    }
}

/// A quotation preserves the context in which a form was learnt. Only UUIDs
/// navigate to live material. The quotation is never used to rebind a source.
public struct EnglishSource: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var courseID: UUID?
    public var lessonID: UUID?
    public var blockID: UUID?
    public var documentID: UUID?
    public var documentPassageID: UUID?
    public var passageID: UUID?
    public var paragraphID: UUID?
    public var cueID: UUID?
    public var date: Date
    public var quote: String

    public init(
        id: UUID = UUID(), courseID: UUID? = nil, lessonID: UUID? = nil, blockID: UUID? = nil,
        documentID: UUID? = nil, documentPassageID: UUID? = nil, passageID: UUID? = nil, paragraphID: UUID? = nil,
        cueID: UUID? = nil,
        date: Date = .now, quote: String = ""
    ) {
        self.id = id
        self.courseID = courseID
        self.lessonID = lessonID
        self.blockID = blockID
        self.documentID = documentID
        self.documentPassageID = documentPassageID
        self.passageID = passageID
        self.paragraphID = paragraphID
        self.cueID = cueID
        self.date = date
        self.quote = quote
    }

    func sameContext(as other: Self) -> Bool {
        courseID == other.courseID && lessonID == other.lessonID && blockID == other.blockID
            && documentID == other.documentID && documentPassageID == other.documentPassageID
            && passageID == other.passageID && paragraphID == other.paragraphID
            && cueID == other.cueID && quote == other.quote
    }
}

public struct EnglishWord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var term: String
    public var meaning: String
    public var example: String
    public var phonetic: String
    public var part: EnglishPart
    public var prefix = ""
    public var stem = ""
    public var suffix = ""
    public var forms = [String]()
    public var derivatives = [String]()
    public var synonyms = [String]()
    public var antonyms = [String]()
    public var collocations = [String]()
    public var related = [UUID]()
    public var sources = [EnglishSource]()
    public var textbook = ""
    public var topics = [String]()
    public var date: Date
    public var archived = false
    /// Set only for an explicit vocabulary headword, never for words mined
    /// from an arbitrary block. Ordinary sources must not inherit its grades.
    public var reviewBlockID: UUID?

    public init(
        id: UUID = UUID(), term: String, meaning: String = "", example: String = "", phonetic: String = "",
        part: EnglishPart = .unknown, date: Date = .now
    ) {
        self.id = id
        self.term = term
        self.meaning = meaning
        self.example = example
        self.phonetic = phonetic
        self.part = part
        self.date = date
    }

    public var key: String { EnglishText.key(term) }

    public var searchDetail: String {
        [meaning, example, phonetic, part.label, prefix, stem, suffix, textbook]
            .joined(separator: " ") + " "
            + [topics, derivatives, synonyms, antonyms, collocations, forms].flatMap { $0 }.joined(separator: " ")
    }

    mutating func include(_ other: Self) {
        if meaning.isEmpty { meaning = other.meaning }
        if example.isEmpty { example = other.example }
        if phonetic.isEmpty { phonetic = other.phonetic }
        if part == .unknown { part = other.part }
        if stem.isEmpty {
            stem = other.stem
            prefix = other.prefix
            suffix = other.suffix
        }
        if textbook.isEmpty { textbook = other.textbook }
        if reviewBlockID == nil { reviewBlockID = other.reviewBlockID }
        forms = EnglishText.unique(forms + other.forms)
        synonyms = EnglishText.unique(synonyms + other.synonyms)
        antonyms = EnglishText.unique(antonyms + other.antonyms)
        derivatives = EnglishText.unique(derivatives + other.derivatives)
        collocations = EnglishText.unique(collocations + other.collocations)
        topics = EnglishText.unique(topics + other.topics)
        for var source in other.sources where !sources.contains(where: { $0.sameContext(as: source) }) {
            // A source selected for many words is a separate association per word.
            source.id = UUID()
            sources.append(source)
        }
    }
}

public enum EnglishText {
    public static func key(_ text: String) -> String {
        // Fast path for ordinary ASCII headwords (no spacing to normalize).
        if text.utf8.allSatisfy({ (33...126).contains($0) }) { return text.lowercased() }
        return text.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‑", with: "-")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && seen.insert(key(trimmed)).inserted ? trimmed : nil
        }
    }

    public static func items(_ text: String) -> [String] {
        unique(text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n")))
    }

    static func check(_ text: String, _ label: String, limit: Int, required: Bool = false) throws {
        guard !required || text.contains(where: { !$0.isWhitespace }), text.utf8.count <= limit,
            !text.utf8.contains(0)
        else { throw ContentError("英语", "请检查\(label)是否为空、过长或含无效字符。") }
    }

    static func checkTerm(_ term: String) throws {
        try check(term, "词条", limit: 512, required: true)
        guard term.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) }),
            term.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw ContentError("英语", "请输入含英文字母的单词或短语，每条一行。") }
    }
}
