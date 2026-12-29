import Foundation
import StudyCore

/// One in-memory value for an atomic action, backed by independent local files.
/// In particular, adding a card does not rewrite the transcript or course ledger.
public struct LearningRecords: Equatable, Sendable {
    public var math = MathRecord()
    public var english = EnglishRecord()
    public var academics = AcademicRecord()
    public var classroom = ClassroomRecord()
    public var cards = [StudyCard]()
    public var media = [LearningMedia]()

    public init() {}

    @discardableResult
    public mutating func addCard(
        prompt: String, answer: String, sourceBlockID: UUID? = nil,
        relatedArea: LearningArea? = nil, relatedID: UUID? = nil
    ) throws -> UUID {
        let card = StudyCard(
            prompt: prompt, answer: answer, sourceBlockID: sourceBlockID, relatedArea: relatedArea,
            relatedID: relatedID)
        var ids = Set<UUID>()
        try card.validate(identities: &ids)
        cards.append(card)
        return card.id
    }

    public func cardMemory() throws -> [UUID: ReviewMemory] {
        try ReviewMemory.project(cards.flatMap(\.reviews))
    }

    public func firstCardDue() throws -> Date? {
        let schedule = try cardMemory()
        return cards.lazy.filter { !$0.suspended }.map { schedule[$0.id]?.due ?? $0.created }.min()
    }

    public var referencedMedia: Set<UUID> { english.mediaIDs.union(classroom.mediaIDs) }

    public mutating func removeUnreferencedMedia() {
        let keep = referencedMedia
        media.removeAll { !keep.contains($0.id) }
    }

    public func validate() throws { try validate(comparedTo: nil) }

    /// An unchanged domain already passed semantic validation. Identity and
    /// media ownership checks still run across the entire merged snapshot.
    func validate(comparedTo previous: LearningRecords?) throws {
        try Task.checkCancellation()
        if previous?.math != math { try math.validate() }
        if previous?.english != english { try english.validate(comparedTo: previous?.english) }
        if previous?.academics != academics { try academics.validate() }
        if previous?.classroom != classroom { try classroom.validate() }
        var ids = Set<UUID>()
        if previous?.cards == cards {
            for card in cards {
                ids.insert(card.id)
                ids.formUnion(card.reviews.map(\.id))
            }
        } else {
            for card in cards { try card.validate(identities: &ids) }
        }
        for domain in [math.recordIDs, english.recordIDs, academics.recordIDs, classroom.recordIDs, media.map(\.id)] {
            try Task.checkCancellation()
            for id in domain {
                guard ids.insert(id).inserted else {
                    throw ContentError("学习记录", "不同学习项目使用了同一编号，未合并或覆盖。")
                }
            }
        }
        guard Set(media.map(\.id)) == referencedMedia else {
            throw ContentError("私人原件", "文件与引用未能一一核对，请保留原件并重新检查。")
        }
        if previous?.media != media {
            for item in media { try item.check() }
        }
    }

    /// Return only a small neighborhood of the match, never an entire paper,
    /// journal or transcript in a result row. This runs outside the main actor.
    public func search(_ value: String, limit: Int = 60) throws -> [LearningSearchItem] {
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, limit > 0 else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        var result = [LearningSearchItem]()
        func add(_ item: LearningSearchItem) throws {
            try Task.checkCancellation()
            let match = item.detail.range(of: query, options: options)
            guard match != nil || item.title.range(of: query, options: options) != nil else { return }
            let start = match.flatMap {
                item.detail.index($0.lowerBound, offsetBy: -32, limitedBy: item.detail.startIndex)
            } ?? item.detail.startIndex
            result.append(.init(
                id: item.id, area: item.area, title: String(item.title.prefix(140)),
                detail: String(item.detail[start...].prefix(175)).replacingOccurrences(of: "\n", with: " "),
                isCard: item.isCard))
        }
        for group in [\LearningRecords.academics.searchItems, \.math.searchItems, \.english.searchItems] {
            for item in self[keyPath: group] {
                try add(item)
                if result.count >= limit { return result }
            }
        }
        for card in cards {
            try add(.init(id: card.id, area: card.relatedArea ?? .classroom, title: card.prompt, detail: card.answer, isCard: true))
            if result.count >= limit { return result }
        }
        for document in classroom.documents {
            let tag = document.tags.joined(separator: " ")
            let initial = result.count
            try add(.init(id: document.id, area: .classroom, title: document.title, detail: tag))
            if initial == result.count {
                for passage in document.passages {
                    try add(.init(id: passage.id, area: .classroom, title: document.title, detail: passage.text))
                    if initial != result.count { break }
                }
            }
            if result.count >= limit { return result }
        }
        for saved in classroom.results {
            let initial = result.count
            for item in saved.suggestions {
                try add(.init(
                    id: saved.id, area: .classroom, title: saved.title,
                    detail: [item.prompt, item.answer, item.explanation].joined(separator: " ")))
                if initial != result.count { break }
            }
            if result.count >= limit { return result }
        }
        return result
    }
}
