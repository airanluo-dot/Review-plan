import Foundation
import StudyCore

/// Local private archives use exactly the same typed event representation.
extension VaultReviewEvent: Codable {
    public init(from decoder: Decoder) throws {
        let fields = try VaultFields(from: decoder)
        guard case .review(let event) = try PortableRecord(fields: fields, category: "review-events").value else {
            throw VaultWire.error("review-events")
        }
        self = event
    }

    public func encode(to encoder: Encoder) throws {
        let record = PortableRecord(id: id, role: role, value: .review(self))
        try record.checkedFields().encode(to: encoder)
    }
}

extension Personal {
    mutating func mergeReviewEvents<S: Sequence>(_ incoming: S) throws where S.Element == VaultReviewEvent {
        for event in incoming {
            try Task.checkCancellation()
            guard event.id != event.subjectID, roles?[event.id] == nil, reviewEvents[event.subjectID] == nil,
                EventClock.valid(event.date), PortableRecord.roles.contains(event.role),
                reviewEvents[event.id] == nil || reviewEvents[event.id] == event
            else {
                throw ContentError("复习记录", "同一事件编号有不同的内容或身份，已保留原来的记录。")
            }
            try observe(event.subjectID, as: event.role)
            reviewEvents[event.id] = event
        }
    }

    /// No inverse exists for an immutable audit event. Keep a transaction
    /// until durable installation, without offering a misleading Undo later.
    func onlyAppendsReviews(to old: Personal) throws -> Bool {
        guard reviewEvents.count > old.reviewEvents.count else { return false }
        var expected = old
        try expected.mergeReviewEvents(reviewEvents.values)
        return expected == self
    }

    public func reviews(for id: UUID) -> [VaultReviewEvent] {
        reviewEvents.values.filter { $0.subjectID == id }.sorted(by: VaultReviewEvent.newestFirst)
    }
}

extension Library {
    /// Recording is an explicit user action. It neither changes the authored
    /// Markdown nor silently converts a favorite/mastery change into a review.
    @discardableResult
    public func recordReview(_ event: VaultReviewEvent) throws -> Personal {
        try privateChange { state in
            let current = try reload()
            guard event.role == current.catalog.roles[event.subjectID],
                current.catalog.identities[event.id] == nil, state.roles?[event.id] == nil,
                !current.learningArchive.identifiers.contains(event.id),
                state.boardCopies.allSatisfy({ $0.id != event.id })
            else {
                throw ContentError("复习记录", "复习对象已移除或编号与其他内容冲突，请重新选择。")
            }
            try state.mergeReviewEvents([event])
        }
    }

    /// Consult only the immutable, applied remote checkpoint. The working
    /// projection and an accepted-but-unverified publication are not receipts.
    /// Opened on demand for the visible event, never during a full-library scan.
    public func reviewReceipt(for event: VaultReviewEvent) throws -> ReviewReceipt? {
        try journal.locked {
            guard let binding = try cloud.binding(), binding.personal.progress,
                let checkpoint = try cloud.checkpoint(binding)
            else { return nil }
            let objects = DiskVaultObjects(home: home, namespace: binding.id)
            let record = PortableRecord(id: event.id, role: event.role, value: .review(event))
            let remote = try objects.snapshot(checkpoint.confirmed)
            guard let blob = remote.files[record.path(in: binding.manifest)],
                try VaultFormat(objects: objects).personalRecord(blob, category: "review-events") == record
            else { return nil }
            return ReviewReceipt(event: event, owner: binding.id, commit: checkpoint.commit)
        }
    }
}

public struct ReviewReceipt: Sendable {
    fileprivate let event: VaultReviewEvent
    fileprivate let owner: UUID
    fileprivate let commit: String
}

/// A single event and the library can be in different states. In particular,
/// the previous batch may have completed while this event is still queued.
public enum ReviewDelivery: Equatable, Sendable {
    case local, allowed, queued, unconfirmed, confirmed
}

extension CloudSummary {
    public func reviewDelivery(for event: VaultReviewEvent?, receipt: ReviewReceipt? = nil) -> ReviewDelivery {
        guard let binding, binding.personal.progress else { return .local }
        guard let event else { return .allowed }
        if pending.contains(where: { change in
            change.entries.contains { $0.path == Journal.state && $0.entities.contains(event.id) }
        }) {
            return .queued
        }
        guard let receipt, receipt.owner == binding.id, receipt.commit == binding.confirmedCommit,
            receipt.event == event
        else { return .unconfirmed }
        return .confirmed
    }
}
