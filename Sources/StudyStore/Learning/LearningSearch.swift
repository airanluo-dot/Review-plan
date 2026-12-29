import Foundation
import StudyCore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// A navigation hint is never a storage key. A hit is resolved again against
/// the active library and may be stale if another window deleted its owner.
public enum LearningArea: String, CaseIterable, Codable, Identifiable, Sendable {
    case math, english, academics, classroom

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .math: "数学"
        case .english: "英语"
        case .academics: "课程与学业"
        case .classroom: "课堂资料"
        }
    }
}

public struct LearningSearchItem: Sendable, Identifiable, Equatable {
    public enum Target: Equatable, Sendable {
        case workspace(LearningArea), card, note
    }

    public let id: UUID
    public let target: Target
    public let title: String
    public let detail: String

    public init(id: UUID, area: LearningArea, title: String, detail: String) {
        self.init(id: id, target: .workspace(area), title: title, detail: detail)
    }

    init(id: UUID, target: Target, title: String, detail: String) {
        self.id = id
        self.target = target
        self.title = title
        self.detail = detail
    }

    public func matches(_ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return title.range(of: query, options: options) != nil
            || detail.range(of: query, options: options) != nil
    }
}

/// A disposable per-window index. Immutable passage strings are retained by
/// value. The extra folded text cache has a separate 16 MiB budget. Neither
/// search terms nor folded source material enter the private archive.
struct LearningIndex: Sendable {
    private struct Row: Sendable {
        let item: LearningSearchItem
        let folded: String?
    }

    private var rows = [Row]()

    init(records: LearningRecords) throws {
        var available = 16 << 20
        func append(_ item: LearningSearchItem) throws {
            try Task.checkCancellation()
            var cached: String?
            if item.title.utf8.count + item.detail.utf8.count <= min(available, 4096) {
                let value = SearchIndex.fold(item.title + "\n" + item.detail)
                if value.utf8.count <= available, !value.utf8.contains(0) {
                    cached = value
                    available -= value.utf8.count
                }
            }
            rows.append(Row(item: item, folded: cached))
        }
        for domain in [\LearningRecords.academics.searchItems, \.math.searchItems, \.english.searchItems] {
            for item in records[keyPath: domain] { try append(item) }
        }
        for card in records.cards {
            try append(.init(id: card.id, target: .card, title: card.prompt, detail: card.answer))
        }
        for document in records.classroom.documents {
            try append(
                .init(
                    id: document.id, area: .classroom, title: document.title,
                    detail: document.tags.joined(separator: " ")))
            for passage in document.passages {
                try append(.init(id: passage.id, area: .classroom, title: "", detail: passage.text))
                passageOwners[passage.id] = document.title
            }
        }
        for saved in records.classroom.results {
            for suggestion in saved.suggestions {
                try append(
                    .init(
                        id: saved.id, area: .classroom, title: saved.title,
                        detail: [suggestion.prompt, suggestion.answer, suggestion.explanation].joined(
                            separator: " ")))
            }
        }
    }

    private var passageOwners = [UUID: String]()

    func search(_ query: String, limit: Int) throws -> [LearningSearchItem] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = SearchIndex.fold(value)
        guard limit > 0, !folded.isEmpty, !folded.utf8.contains(0) else { return [] }
        return try folded.withCString { needle in
            try matching(needle, value: value, folded: folded, limit: limit)
        }
    }

    /// The cache contains normalized NUL-free UTF-8. Use the same byte
    /// comparison as the public course index instead of repeatedly invoking
    /// Unicode collation on thousands of already-normalized terms.
    private func matching(
        _ needle: UnsafePointer<CChar>, value: String, folded: String, limit: Int
    ) throws -> [LearningSearchItem] {
        var exact = [LearningSearchItem](), partial = [LearningSearchItem]()
        var seen = Set<UUID>()
        for row in rows {
            try Task.checkCancellation()
            let item = row.item
            if let cache = row.folded {
                guard cache.withCString({ strstr($0, needle) != nil }) else { continue }
            } else if !item.matches(value) {
                continue
            }
            let complete = SearchIndex.fold(item.title) == folded
            if !complete && partial.count >= limit { continue }
            guard seen.insert(item.id).inserted else { continue }
            let hit = LearningSearchItem(
                id: item.id, target: item.target,
                title: String((passageOwners[item.id] ?? item.title).prefix(140)),
                detail: SearchIndex.snippet(item.detail, matching: value))
            if complete {
                exact.append(hit)
                if exact.count == limit { return exact }
            } else {
                partial.append(hit)
            }
        }
        return exact + partial.prefix(limit - exact.count)
    }
}

public actor LearningSearchCache {
    private var revision: UUID?
    private var index: LearningIndex?
    private var scope: LibraryScope?

    public init() {}

    /// Personal notes are looked up in the newest independent profile. They
    /// are never added to the material eligible for AI retrieval.
    public func search(
        _ query: String, in snapshot: Snapshot, personal: Personal, limit: Int = 60
    ) throws -> [LearningSearchItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !text.isEmpty, !text.utf8.contains(0) else { return [] }
        try Task.checkCancellation()
        if index == nil || snapshot.learningRevision != revision || scope != snapshot.libraryScope {
            let fresh = try LearningIndex(records: snapshot.learning)
            try Task.checkCancellation()
            index = fresh
            revision = snapshot.learningRevision
            scope = snapshot.libraryScope
        }
        var notes = [LearningSearchItem]()
        for (id, entry) in personal.entries where !entry.note.isEmpty {
            try Task.checkCancellation()
            guard snapshot.catalog.roles[id] == "block", let title = snapshot.catalog.identities[id],
                entry.note.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
                    != nil
            else { continue }
            let name = (title as NSString).lastPathComponent
            notes.append(
                .init(id: id, target: .note, title: name, detail: SearchIndex.snippet(entry.note, matching: text)))
            if notes.count == max(1, limit / 3) { break }
        }
        notes.sort { $0.id.uuidString < $1.id.uuidString }
        return try notes + (index?.search(text, limit: limit - notes.count) ?? [])
    }
}
