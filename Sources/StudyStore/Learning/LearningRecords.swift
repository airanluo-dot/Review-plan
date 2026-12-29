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

    public func validate() throws { _ = try validate(comparedTo: nil) }

    /// An unchanged domain already passed semantic validation. Identity and
    /// media ownership checks still run across the entire merged snapshot.
    @discardableResult
    func validate(comparedTo previous: LearningRecords?) throws -> Set<UUID> {
        try Task.checkCancellation()
        if previous?.math != math { try math.validate(comparedTo: previous?.math) }
        if previous?.english != english { try english.validate(comparedTo: previous?.english) }
        if previous?.academics != academics { try academics.validate(comparedTo: previous?.academics) }
        if previous?.classroom != classroom { try classroom.validate(comparedTo: previous?.classroom) }
        var ids = Set<UUID>()
        if previous?.cards == cards {
            for card in cards {
                ids.insert(card.id)
                ids.formUnion(card.reviews.map(\.id))
            }
        } else {
            for card in cards { try card.validate(identities: &ids) }
        }
        for domain in [
            math.recordIDs, english.recordIDs, academics.recordIDs, classroom.recordIDs, media.map(\.id),
        ] {
            try Task.checkCancellation()
            for id in domain {
                guard ids.insert(id).inserted else {
                    throw ContentError("学习记录", "不同学习项目使用了同一编号，未合并或覆盖。")
                }
            }
        }
        let audio = Set(media.lazy.filter(\.isAudio).map(\.id))
        guard Set(media.map(\.id)) == referencedMedia,
            english.mediaIDs.isSubset(of: audio),
            classroom.documents.allSatisfy({ doc in
                guard let id = doc.mediaID else { return doc.kind != .audio }
                return audio.contains(id) == (doc.kind == .audio)
            })
        else {
            throw ContentError("私人原件", "文件与引用未能一一核对，请保留原件并重新检查。")
        }
        if previous?.media != media {
            for item in media { try item.check() }
        }
        return ids
    }

    public func search(_ value: String, limit: Int = 60) throws -> [LearningSearchItem] {
        try LearningIndex(records: self).search(value, limit: limit)
    }
}
