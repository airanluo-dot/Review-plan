import Foundation
import StudyCore

extension EnglishExtractor {
    /// Import explicitly authored vocabulary as a private snapshot. Preserve
    /// every block reference even if several lessons contain the same headword.
    public static func vocabulary(
        in catalog: Catalog, courseID: UUID? = nil, lessonID: UUID? = nil, limit: Int = 5_000
    ) throws -> [EnglishCandidate] {
        guard limit > 0 else { return [] }
        var candidates = [EnglishCandidate]()
        var byTerm = [String: Int]()
        for lesson in catalog.lessons {
            if let courseID, lesson.course.id != courseID { continue }
            if let lessonID, lesson.id != lessonID { continue }
            for module in lesson.modules where module.header.kind == "vocabulary" && !module.header.isReadOnly {
                let date = catalog.declaredTimes[module.id] ?? catalog.declaredTimes[lesson.id] ?? .now
                for block in module.blocks {
                    try Task.checkCancellation()
                    let source = EnglishSource(
                        courseID: lesson.course.id, lessonID: lesson.id, blockID: block.id, date: date)
                    guard let word = vocabularyBlock(block.text, source: source) else { continue }
                    if let known = byTerm[word.key] {
                        candidates[known].word.include(word)
                        candidates[known].frequency += 1
                    } else if candidates.count < limit {
                        byTerm[word.key] = candidates.count
                        candidates.append(EnglishCandidate(word: word))
                    }
                }
            }
        }
        return candidates
    }

    public static func vocabularyBlock(_ text: String, source: EnglishSource) -> EnglishWord? {
        let lines = text.prefix(8192).split(whereSeparator: \.isNewline)
        guard let heading = lines.first else { return nil }
        var line = String(heading.drop(while: { $0.isWhitespace || $0 == "#" }))
        var term = ""
        for emphasis in ["**", "__"] where line.hasPrefix(emphasis) {
            let remainder = line.dropFirst(emphasis.count)
            if let end = remainder.range(of: emphasis) {
                term = String(remainder[..<end.lowerBound])
                line = String(remainder[end.upperBound...])
                break
            }
        }
        if term.isEmpty {
            term = String(line.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || "'-".contains($0)) })
            line = String(line.dropFirst(term.count))
        }
        term = term.trimmingCharacters(in: .whitespaces)
        guard (try? EnglishText.checkTerm(term)) != nil else { return nil }
        let separators = CharacterSet(charactersIn: " ·,，.。:：-—–\t")
        line = line.trimmingCharacters(in: separators)
        var ipa = ""
        if line.hasPrefix("/"), let end = line.dropFirst().firstIndex(of: "/") {
            ipa = String(line[...end])
            line = String(line[line.index(after: end)...]).trimmingCharacters(in: separators)
        }
        var part: EnglishPart = term.contains(" ") ? .phrase : .unknown
        for value in EnglishPart.allCases where line.hasPrefix(value.label) {
            part = value
            line = String(line.dropFirst(value.label.count)).trimmingCharacters(in: separators)
            break
        }
        let example = lines.dropFirst().prefix(4).joined(separator: "\n")
        var word = EnglishWord(
            term: term, meaning: line, example: example, phonetic: ipa, part: part, date: source.date)
        var quote = source
        quote.quote = example
        word.sources = [quote]
        word.reviewBlockID = source.blockID
        return EnglishLexicon.enrich(word)
    }
}

public enum EnglishRelation: String, CaseIterable, Sendable {
    case related = "手动关联"
    case synonym = "近义"
    case antonym = "反义"
    case family = "派生"
    case root = "同词根"
}

public struct EnglishNeighbor: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let term: String
    public let relation: EnglishRelation
}

/// Build reverse edges once so browsing a family doesn't repeatedly traverse
/// the whole library. Explicit links survive edits to either word's spelling.
public struct EnglishNetwork: Sendable {
    private let byID: [UUID: EnglishWord]
    private var outgoing = [UUID: [EnglishNeighbor]]()
    private var roots = [String: [UUID]]()

    public init(words: [EnglishWord]) throws {
        var indexed = [UUID: EnglishWord](), ids = [String: UUID]()
        for word in words where !word.archived {
            indexed[word.id] = word
            ids[word.key] = word.id
            let base = EnglishText.key(word.stem)
            if !base.isEmpty { roots[base, default: []].append(word.id) }
        }
        byID = indexed
        for word in words where !word.archived {
            try Task.checkCancellation()
            func add(_ otherID: UUID?, _ type: EnglishRelation) {
                guard let otherID, otherID != word.id, let other = indexed[otherID] else { return }
                outgoing[word.id, default: []].append(.init(id: otherID, term: other.term, relation: type))
                outgoing[otherID, default: []].append(.init(id: word.id, term: word.term, relation: type))
            }
            for id in word.related { add(id, .related) }
            for value in word.synonyms { add(ids[EnglishText.key(value)], .synonym) }
            for value in word.antonyms { add(ids[EnglishText.key(value)], .antonym) }
            for value in word.derivatives { add(ids[EnglishText.key(value)], .family) }
            if !word.stem.isEmpty { add(ids[EnglishText.key(word.stem)], .root) }
        }
    }

    public func neighbors(of id: UUID) -> [EnglishNeighbor] {
        guard let word = byID[id] else { return [] }
        var seen: Set<UUID> = [id]
        var edges = outgoing[id, default: []]
        edges += roots[EnglishText.key(word.stem), default: []].compactMap {
            guard let item = byID[$0] else { return nil }
            return EnglishNeighbor(id: $0, term: item.term, relation: .root)
        }
        let priority = EnglishRelation.allCases
        return edges.sorted {
            if $0.relation == $1.relation { return $0.term < $1.term }
            return (priority.firstIndex(of: $0.relation) ?? 9) < (priority.firstIndex(of: $1.relation) ?? 9)
        }.filter { seen.insert($0.id).inserted }
    }
}
