import Foundation
import StudyCore

public struct StudyCard: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var prompt: String
    public var answer: String
    public let created: Date
    public let sourceBlockID: UUID?
    public let relatedArea: LearningArea?
    public let relatedID: UUID?
    public var suspended: Bool
    public private(set) var reviews: [VaultReviewEvent]

    public init(
        id: UUID = UUID(), prompt: String, answer: String, created: Date = .now,
        sourceBlockID: UUID? = nil, relatedArea: LearningArea? = nil, relatedID: UUID? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.answer = answer
        self.created = created
        self.sourceBlockID = sourceBlockID
        self.relatedArea = relatedArea
        self.relatedID = relatedID
        suspended = false
        reviews = []
    }

    public mutating func review(_ result: VaultReviewEvent.Result, at date: Date = .now, id eventID: UUID = UUID())
        throws
    {
        guard !suspended, EventClock.valid(date), eventID != id else {
            throw ContentError("复习卡片", "请先恢复卡片并检查时间。")
        }
        let event = VaultReviewEvent(id: eventID, subjectID: id, role: "block", date: date, result: result)
        if let previous = reviews.first(where: { $0.id == eventID }) {
            guard previous == event else { throw ContentError("复习卡片", "反馈编号已被使用。") }
            return
        }
        reviews.append(event)
    }

    func validate(identities: inout Set<UUID>) throws {
        guard identities.insert(id).inserted, EventClock.valid(created),
            (relatedArea == nil) == (relatedID == nil), sourceBlockID != id, relatedID != id,
            [prompt, answer].allSatisfy({
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 256 * 1024
            })
        else { throw ContentError("复习卡片", "请检查卡片编号、关联来源，填写问题和答案。") }
        for event in reviews {
            guard event.subjectID == id, event.role == "block", EventClock.valid(event.date),
                identities.insert(event.id).inserted
            else { throw ContentError("复习卡片", "反馈编号重复或所属卡片不符。") }
        }
    }
}
