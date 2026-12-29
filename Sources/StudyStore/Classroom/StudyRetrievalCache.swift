import Foundation
import StudyCore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// Window-local, disposable features. NSCache allows concurrent get/set and
/// evicts under memory pressure. All published entries are immutable. No
/// citation, document ID, title association or selected scope is cached. The
/// caller must still enumerate the current sources for every search.
public final class StudyRetrievalCache: @unchecked Sendable {
    final class Features: Sendable {
        let folded: String
        let terms: Set<String>
        private let hasNull: Bool

        init(_ value: String) {
            folded = SearchIndex.fold(value)
            terms = StudyCorpus.tokens(folded)
            hasNull = folded.utf8.contains(0)
        }

        func contains(_ query: String) -> Bool {
            // Search queries cannot contain NUL. Bodies and titles are
            // validated, but tolerate unvalidated previews without truncation.
            if hasNull { return folded.range(of: query, options: .literal) != nil }
            return query.withCString { needle in
                folded.withCString { text in strstr(text, needle) != nil }
            }
        }
    }

    private let rows = NSCache<NSString, Features>()
    #if canImport(NaturalLanguage)
    private final class Vector: Sendable {
        let data: [Double]
        init(_ data: [Double]) { self.data = data }
    }
    private let vectors = NSCache<NSString, Vector>()
    #endif

    public init() {
        rows.countLimit = 32_768
        rows.totalCostLimit = 24 << 20
        #if canImport(NaturalLanguage)
        vectors.countLimit = 1024
        vectors.totalCostLimit = 8 << 20
        #endif
    }

    func features(_ text: String) -> Features {
        guard text.utf8.count <= 2400 else { return Features(text) }
        let key = text as NSString
        if let hit = rows.object(forKey: key) { return hit }
        let entry = Features(text)
        let estimate = 128 + text.utf8.count * 2 + entry.folded.utf8.count + entry.terms.count * 80
        rows.setObject(entry, forKey: key, cost: estimate)
        return entry
    }

    #if canImport(NaturalLanguage)
    func vector(language: String, text: String, build: () -> [Double]?) -> [Double]? {
        guard text.utf8.count <= 4096 else { return build() }
        let key = (language + "\0" + text) as NSString
        if let hit = vectors.object(forKey: key) { return hit.data }
        guard let data = build(), !data.isEmpty, data.allSatisfy(\.isFinite) else { return nil }
        vectors.setObject(
            Vector(data), forKey: key, cost: 128 + text.utf8.count * 2 + data.count * MemoryLayout<Double>.stride)
        return data
    }
    #endif
}
