import Foundation
import StudyCore

#if canImport(NaturalLanguage)
import Accelerate
import NaturalLanguage
#endif

public enum StudySourceScope: Hashable, Sendable {
    case block(UUID)
    case lesson(UUID)
    case document(UUID)
    case passage(document: UUID, id: UUID)
    case quoted([StudyCitation])
    case library
}

public struct StudyMatch: Identifiable, Sendable {
    public var id: StudyCitation.Source { citation.source }
    public let citation: StudyCitation
    public let score: Double
    public let usedEmbedding: Bool
}

public struct StudyContext: Sendable {
    public let sources: [StudyCitation]
    public let total: Int
    public let truncated: Bool
    public let semantic: Bool

    public init(sources: [StudyCitation], total: Int, truncated: Bool, semantic: Bool) {
        self.sources = sources
        self.total = total
        self.truncated = truncated
        self.semantic = semantic
    }
}

/// A read-only snapshot. Centralized source enumeration makes it possible to
/// give the network client only the explicitly chosen passages, with no access
/// to the filesystem, arbitrary private notes or another library.
public struct StudyCorpus: Sendable {
    public let catalog: Catalog
    public let classroom: ClassroomRecord

    private let cache: StudyRetrievalCache

    public init(
        catalog: Catalog, classroom: ClassroomRecord, cache: StudyRetrievalCache = StudyRetrievalCache()
    ) {
        self.catalog = catalog
        self.classroom = classroom
        self.cache = cache
    }

    // Page labels and speaker timecodes are only needed for a returned
    // citation, not for every candidate on every key press.
    private enum Location {
        case label(String)
        case passage(StudyPassage)

        var text: String {
            switch self {
            case .label(let text): text
            case .passage(let passage): passage.location
            }
        }
    }
    private typealias Visit = (StudyCitation.Source, String, Location, String) throws -> Void

    private func enumerate(
        _ scope: StudySourceScope, _ visit: Visit
    ) throws {
        if case .quoted(let citations) = scope {
            for item in try verified(citations) {
                try visit(item.source, item.title, .label(item.location), item.excerpt)
            }
            return
        }
        if case .passage(let document, let id) = scope {
            guard let owner = classroom.documents.first(where: { $0.id == document }),
                let passage = owner.passages.first(where: { $0.id == id })
            else { throw StudyAIError.empty }
            try visit(.passage(document: document, id: id), owner.title, .passage(passage), passage.text)
            return
        }
        if case .document(let id) = scope {
            guard let document = classroom.documents.first(where: { $0.id == id }) else { throw StudyAIError.empty }
            try visitDocument(document, visit)
            return
        }
        do {
            for lesson in catalog.lessons {
                try Task.checkCancellation()
                if case .lesson(let id) = scope, lesson.id != id { continue }
                if case .block(let id) = scope, catalog.identities[id]?.hasPrefix(lesson.path + "/") != true {
                    continue
                }
                for module in lesson.modules {
                    let title = [lesson.course.title, lesson.title, module.title].joined(separator: " › ")
                    for block in module.blocks {
                        if case .block(let id) = scope, block.id != id { continue }
                        try Task.checkCancellation()
                        try visit(.block(block.id), title, .label(""), block.text)
                    }
                }
            }
        }
        if case .block = scope { return }
        if case .lesson = scope { return }
        for document in classroom.documents { try visitDocument(document, visit) }
    }

    private func visitDocument(
        _ document: ClassroomDocument, _ visit: Visit
    ) throws {
        for passage in document.passages {
            try Task.checkCancellation()
            try visit(
                .passage(document: document.id, id: passage.id), document.title, .passage(passage), passage.text)
        }
    }

    /// Avoid building a second copy of a whole library. For a long single
    /// lesson, uniformly sample chunks rather than dropping the entire ending.
    public func excerpts(scope: StudySourceScope, limit: Int = 12_000) throws -> StudyContext {
        guard scope != .library else {
            throw ContentError("课堂资料", "全库仅支持检索与按资料问答，请先选定一份资料再整理。")
        }
        let budget = min(64_000, max(1, limit))
        var total = 0
        let size = max(1, min(2700, budget / 4))
        func chunks(_ visit: (Int, StudyCitation.Source, String, Location, Substring) -> Void) throws {
            var index = 0
            try enumerate(scope) { key, title, location, text in
                var remainder = text[...]
                while !remainder.isEmpty {
                    try Task.checkCancellation()
                    let cut =
                        remainder.index(remainder.startIndex, offsetBy: size, limitedBy: remainder.endIndex)
                        ?? remainder.endIndex
                    var chunk = remainder[..<cut]
                    if cut != remainder.endIndex,
                        let split = chunk.suffix(size / 3).lastIndex(where: {
                            $0.isNewline || "。？！!?.".contains($0)
                        })
                    {
                        chunk = chunk[...split]
                    }
                    guard !chunk.isEmpty else { break }
                    remainder = remainder[chunk.endIndex...]
                    guard chunk.contains(where: { !$0.isWhitespace }) else { continue }
                    visit(index, key, title, location, chunk)
                    index += 1
                }
            }
        }
        var sizes = [Int]()
        try chunks { _, _, _, _, text in sizes.append(text.count) }
        total = sizes.count
        guard total > 0 else { throw StudyAIError.empty }
        let count = min(24, total)
        var indices = Set<Int>()
        for i in 0..<count { indices.insert(i * (total - 1) / max(1, count - 1)) }
        var left = budget
        var remaining = count
        var used = [StudyCitation]()
        var shortened = count < total
        let fits = sizes.reduce(0, +) <= budget
        try chunks { index, key, title, location, text in
            guard indices.contains(index), left > 0 else { return }
            let allowance = fits ? left : max(1, left / remaining)
            let slice = text.prefix(allowance)
            shortened = shortened || slice.endIndex != text.endIndex
            used.append(.init(source: key, title: title, location: location.text, excerpt: String(slice)))
            remaining -= 1
            left -= slice.count
        }
        return .init(sources: used, total: total, truncated: shortened, semantic: false)
    }

    static func tokens(_ text: String) -> Set<String> {
        var result = Set<String>()
        var word = ""
        var previous: Character?
        func finish() {
            if !word.isEmpty { result.insert(word); word.removeAll(keepingCapacity: true) }
        }
        for letter in text {
            if let scalar = letter.unicodeScalars.first,
                (0x3400...0x9fff).contains(scalar.value) || (0x20000...0x3134f).contains(scalar.value)
            {
                finish()
                result.insert(String(letter))
                if let previous { result.insert(String([previous, letter])) }
                previous = letter
            } else {
                previous = nil
                if letter.isLetter || letter.isNumber { word.append(letter) } else { finish() }
            }
        }
        finish()
        result.subtract([
            "the", "in", "on", "of", "and", "or", "a", "is", "what", "why", "to", "are", "do",
            "的", "了", "有", "和", "是", "请", "问", "什么", "什", "么", "如", "何", "如何",
        ])
        return result
    }

    /// A bounded lexical shortlist plus on-device sentence similarity when a
    /// system embedding is installed. Full-text matching always scans all text,
    /// even when only a limited number of semantic candidates can be retained.
    public func search(
        _ query: String, scope: StudySourceScope = .library, excluding: StudyCitation.Source? = nil,
        excludingDocument: UUID? = nil, limit: Int = 12, semantic: Bool = true
    ) throws -> [StudyMatch] {
        let text = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1024))
        let normalized = SearchIndex.fold(text)
        guard !normalized.isEmpty, !normalized.utf8.contains(0), limit > 0 else { return [] }
        let tokens = Self.tokens(normalized)
        let anchors = tokens.sorted { left, right in
            left.count == right.count ? left < right : left.count > right.count
        }.prefix(8)
        let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]
        var candidates = [(item: StudyCitation, lexical: Double, order: Int)]()
        let capacity = max(160, min(64, limit) * 8)
        var order = 0
        func trim() {
            candidates.sort { left, right in
                left.lexical == right.lexical ? left.order < right.order : left.lexical > right.lexical
            }
            if excludingDocument != nil {
                // A single long transcript must not evict other documents
                // from the shortlist before the semantic rerank.
                var shown = Set<UUID>()
                candidates = candidates.filter { row in
                    if case .passage(let id, _) = row.item.source { return shown.insert(id).inserted }
                    return true
                }
            }
            if candidates.count > capacity { candidates.removeLast(candidates.count - capacity) }
        }
        try enumerate(scope) { key, title, location, body in
            guard key != excluding, !body.isEmpty else { return }
            if case .passage(let document, _) = key, document == excludingDocument { return }
            defer { order += 1 }
            let heading = cache.features(title)
            let excerpt: String
            let content: StudyRetrievalCache.Features
            let exact: Bool
            if body.utf8.count <= 1200 {
                excerpt = body
                content = cache.features(body)
                exact = content.contains(normalized)
            } else {
                // Work with indices in the original, never in folded text.
                // Even a 1,201-byte paragraph can have the only answer just
                // past its first 1,200 characters.
                let match = body.range(of: text, options: options)
                var focus = match?.lowerBound
                if focus == nil {
                    for token in anchors {
                        try Task.checkCancellation()
                        if let hit = body.range(of: token, options: options) { focus = hit.lowerBound; break }
                    }
                }
                let start =
                    focus.flatMap { body.index($0, offsetBy: -170, limitedBy: body.startIndex) } ?? body.startIndex
                excerpt = String(body[start...].prefix(1200))
                content = cache.features(excerpt)
                exact = match != nil
            }
            var common = 0
            for token in tokens where content.terms.contains(token) || heading.terms.contains(token) {
                common += 1
            }
            let coverage = Double(common) / Double(max(1, tokens.count))
            let score = (exact ? 2.0 : 0) + (heading.contains(normalized) ? 1.0 : 0) + coverage
            guard score > 0 || (semantic && candidates.count < capacity) else { return }
            candidates.append(
                (.init(source: key, title: title, location: location.text, excerpt: excerpt), score, order))
            if candidates.count >= capacity * 2 { trim() }
        }
        trim()
        #if canImport(NaturalLanguage)
        let language = NLLanguageRecognizer.dominantLanguage(for: text)
        let model = semantic ? language.flatMap { NLEmbedding.sentenceEmbedding(for: $0) } : nil
        let queryVector = model?.vector(for: text)
        #endif
        var results = [(StudyMatch, Int)]()
        for candidate in candidates {
            try Task.checkCancellation()
            var similarity = 0.0
            var embedded = false
            #if canImport(NaturalLanguage)
            let passage = String(candidate.item.excerpt.prefix(360))
            if let queryVector, let language, let model,
                let vector = cache.vector(
                    language: language.rawValue, text: passage,
                    build: {
                        model.vector(for: passage)
                    }), queryVector.count == vector.count, !vector.isEmpty
            {
                let n = vDSP_Length(vector.count)
                var numerator = 0.0, lhs = 0.0, rhs = 0.0
                vDSP_dotprD(queryVector, 1, vector, 1, &numerator, n)
                vDSP_svesqD(queryVector, 1, &lhs, n)
                vDSP_svesqD(vector, 1, &rhs, n)
                if lhs > 0, rhs > 0 {
                    similarity = max(0, min(1, numerator / sqrt(lhs * rhs)))
                    embedded = true
                }
            }
            #endif
            guard candidate.lexical > 0 || similarity >= 0.54 else { continue }
            let match = StudyMatch(
                citation: candidate.item, score: candidate.lexical + similarity, usedEmbedding: embedded)
            results.append((match, candidate.order))
        }
        results.sort { $0.0.score == $1.0.score ? $0.1 < $1.1 : $0.0.score > $1.0.score }
        return results.prefix(limit).map(\.0)
    }

    /// Regeneration can only revisit the exact excerpts previously cited.
    /// Never widen a single-paragraph task to a whole course or library.
    private func verified(_ citations: [StudyCitation]) throws -> [StudyCitation] {
        var unique = Set<StudyCitation>()
        var result = [StudyCitation]()
        for citation in citations where unique.insert(citation).inserted {
            try Task.checkCancellation()
            guard let text = citation.resolve(in: catalog, classroom: classroom),
                !citation.excerpt.isEmpty, text.range(of: citation.excerpt, options: .literal) != nil
            else { throw ContentError("重新整理", "引用的原文已改变或移除。请重新选择资料。") }
            result.append(citation)
        }
        guard !result.isEmpty else { throw StudyAIError.empty }
        return result
    }

    public func context(
        for task: ClassroomTask, scope: StudySourceScope, question: String, limit: Int = 12_000
    ) throws -> StudyContext {
        if case .quoted(let quoted) = scope {
            let citations = try verified(quoted)
            guard citations.count <= 24, citations.reduce(question.count, { $0 + $1.excerpt.count }) <= limit
            else { throw StudyAIError.tooLong }
            return .init(sources: citations, total: citations.count, truncated: false, semantic: false)
        }
        if task != .question { return try excerpts(scope: scope, limit: limit) }
        let matches = try search(question, scope: scope, limit: 10)
        guard !matches.isEmpty else { throw StudyAIError.empty }
        var remaining = limit - question.count
        guard remaining > 32 else { throw StudyAIError.tooLong }
        var sources = [StudyCitation]()
        var truncated = false
        for match in matches {
            if remaining <= 0 { truncated = true; break }
            let original = match.citation
            let snippet = String(original.excerpt.prefix(remaining))
            truncated = truncated || snippet != original.excerpt
            sources.append(
                .init(
                    source: original.source, title: original.title, location: original.location, excerpt: snippet))
            remaining -= snippet.count
        }
        return .init(
            sources: sources, total: matches.count, truncated: truncated,
            semantic: matches.contains(where: \.usedEmbedding))
    }
}
