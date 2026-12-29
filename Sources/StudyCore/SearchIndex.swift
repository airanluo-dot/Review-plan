import Foundation

#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct SearchHit: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let lessonID: UUID
    public let moduleID: UUID?
    public let blockID: UUID?
    public let title: String
    public let context: String
    public let excerpt: String
}

/// Disposable block index. Preserve stable sort order, re-fold only changed rows.
/// Substring search works for Chinese, IPA and literal TeX without tokenization.
public struct SearchIndex: Sendable {
    private struct Row: Sendable {
        let hit: SearchHit
        let storage: StudyText
        let cached: String?
        var original: String { storage.value }
        var folded: String { cached ?? SearchIndex.fold(original) }
    }
    private var rows = [UUID: Row]()
    private var order = [UUID]()
    public private(set) var updatedCount = 0

    // Large catalogs retain UTF-8 pages. Keep small folded rows under a
    // per-index payload ceiling so a keystroke does not decode every page.
    // A deterministic per-row share keeps the bound after incremental edits.
    private static let pagedCacheBudget = 64 << 20
    private static func cache(_ storage: StudyText, prior: String?, allowance: Int) -> String? {
        if case .document(_, let range) = storage {
            guard let range, range.length <= min(2048, allowance) else { return nil }
            let value = prior ?? fold(storage.value)
            return value.utf8.count <= allowance ? value : nil
        }
        return prior ?? fold(storage.value)
    }

    public init(_ catalog: Catalog, previous: SearchIndex? = nil) {
        let allowance = Self.pagedCacheBudget / max(1, catalog.roles.count)
        func add(_ lesson: Lesson, _ module: StudyModule? = nil, _ block: StudyBlock? = nil) {
            let id = block?.id ?? module?.id ?? lesson.id
            let title = module?.title ?? lesson.title
            let context = [lesson.course.title, lesson.unit.title, module == nil ? nil : lesson.title].compactMap {
                $0
            }.joined(separator: " › ")
            let text = block?.storage ?? .inline(module?.title ?? "\(context) \(lesson.title)")
            let hit = SearchHit(
                id: id, lessonID: lesson.id, moduleID: module?.id, blockID: block?.id,
                title: title, context: context, excerpt: "")
            let folded: String?
            if let old = previous?.rows[id], old.storage == text {
                folded = Self.cache(text, prior: old.cached, allowance: allowance)
            } else {
                folded = Self.cache(text, prior: nil, allowance: allowance)
                updatedCount += 1
            }
            order.append(id)
            rows[id] = Row(hit: hit, storage: text, cached: folded)
        }
        for lesson in catalog.lessons {
            add(lesson)
            for module in lesson.modules {
                add(lesson, module)
                for block in module.blocks { add(lesson, module, block) }
            }
        }
    }

    /// The catalog supplies edits only after proving that every row's
    /// identity, context and position are unchanged.
    package func replacingBodies(_ edits: [StudyBlock]) throws -> SearchIndex? {
        let allowance = Self.pagedCacheBudget / max(1, rows.count)
        var updated = self
        updated.updatedCount = 0
        for block in edits {
            try Task.checkCancellation()
            guard let row = rows[block.id], row.hit.blockID == block.id else { return nil }
            updated.rows[block.id] = Row(
                hit: row.hit, storage: block.storage,
                cached: Self.cache(block.storage, prior: nil, allowance: allowance))
            updated.updatedCount += 1
        }
        return updated
    }

    package static func fold(_ value: String) -> String {
        // ASCII has no width, canonical composition or diacritic variants.
        if value.utf8.allSatisfy({ $0 < 128 }) { return value.lowercased() }
        return value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    public func search(_ query: String, limit: Int = 100) -> [SearchHit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let needle = Self.fold(term)
        guard !needle.isEmpty, !needle.utf8.contains(0), limit > 0 else { return [] }
        // All rows are NFC, case/width/diacritic-folded, NUL-free UTF-8. Searching
        // these bytes avoids Unicode collation per row on each keystroke.
        return needle.withCString { query in matches(query, term: term, limit: limit) }
    }

    /// Return a single stable jump target for each matching document. A map
    /// can cover every file without allocating an excerpt per block or applying
    /// the shorter result limit used in a reader's search sidebar.
    public func firstMatchingBlocks(_ query: String) -> [UUID: UUID] {
        let needle = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty, !needle.utf8.contains(0) else { return [:] }
        return needle.withCString { query in
            var targets = [UUID: UUID]()
            for id in order {
                if Task.isCancelled { return [:] }
                guard let row = rows[id], let module = row.hit.moduleID, let block = row.hit.blockID,
                    targets[module] == nil, row.folded.withCString({ strstr($0, query) != nil })
                else { continue }
                targets[module] = block
            }
            return targets
        }
    }

    private func matches(_ query: UnsafePointer<CChar>, term: String, limit: Int) -> [SearchHit] {
        var results = [SearchHit]()
        for id in order {
            if Task.isCancelled { return [] }
            guard let row = rows[id], row.folded.withCString({ strstr($0, query) != nil }) else { continue }
            let hit = row.hit
            let snippet = Self.snippet(row.original, matching: term)
            results.append(
                SearchHit(
                    id: id, lessonID: hit.lessonID, moduleID: hit.moduleID, blockID: hit.blockID,
                    title: hit.title, context: hit.context, excerpt: snippet))
            if results.count == limit { break }
        }
        return results
    }

    /// A whole matching line is more useful than the tail of the previous
    /// definition or phonetic transcription. Bound work on unbroken transcripts.
    package static func snippet(_ text: String, matching term: String) -> String {
        let hit =
            text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])?.lowerBound
            ?? text.startIndex
        let preceding = text[..<hit].suffix(42)
        let prefix: Substring
        let clipped: Bool
        if let breakAt = preceding.lastIndex(where: { $0.isNewline }) {
            prefix = preceding[preceding.index(after: breakAt)...]
            clipped = false
        } else if preceding.startIndex != text.startIndex {
            let boundary = preceding.prefix(16).firstIndex(where: { $0.isWhitespace })
            prefix = boundary.map { preceding[preceding.index(after: $0)...] } ?? preceding
            clipped = true
        } else {
            prefix = preceding
            clipped = false
        }
        let line = text[hit...].prefix(111 - prefix.count).prefix(while: { !$0.isNewline })
        let hasMore = line.endIndex < text.endIndex && !text[line.endIndex].isNewline
        var value = String(prefix) + String(line)
        if hasMore, let space = value.suffix(16).lastIndex(where: { $0.isWhitespace }), space > value.startIndex {
            value.removeSubrange(space...)
        }
        return (clipped ? "…" : "") + value.trimmingCharacters(in: .whitespaces) + (hasMore ? "…" : "")
    }
}
