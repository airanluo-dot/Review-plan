import Foundation
import StudyCore

/// Read-only evidence for the queue window. It deliberately cannot contain
/// URLs, bearer headers, user documents, notes, file paths or token material.
public struct PublicationReview: Identifiable, Equatable, Sendable {
    public enum Stage: Sendable { case preparing, submitted, accepted, incoming }
    public let id: UUID
    public let stage: Stage
    public let previousHead: String
    public let commit: String?
    public let capturedChanges: Int
    public let preparedOriginals: Int
    public let hasChoice: Bool
    public let fast: Bool
    public var canReplan: Bool { stage == .preparing || stage == .incoming }
    private let revision: UInt64
    private let phase: CloudBatch.Phase
    private let owner: UUID
    private let connectionRevision: UUID?

    init(_ batch: CloudBatch, binding: CloudBinding) {
        switch batch.phase {
        case .submitted: stage = .submitted
        case .published: stage = .accepted
        case .pull: stage = .incoming
        default: stage = .preparing
        }
        id = batch.id
        previousHead = batch.expectedHead
        commit = batch.commit
        capturedChanges = batch.capturedIDs.count
        preparedOriginals = batch.prepared.count
        hasChoice = batch.intent != nil
        fast = batch.fast
        revision = batch.capturedRevision
        phase = batch.phase
        owner = binding.id
        connectionRevision = binding.connectionRevision
    }
}

extension CloudCoordinator {
    /// Stop a blocked pre-publication plan (e.g. a definitive rules refusal).
    /// Never forget a ref request with an unknown result. The operation and
    /// exact outbox bytes remain intact and automatic publishing is paused.
    public func deferUnsentPlan(_ review: PublicationReview) throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try journal.locked {
            try Task.checkCancellation()
            guard var current = try files.binding(), current.key.userID == userID,
                current.credentialContext == context, let batch = try files.batch(current),
                review.canReplan, review == PublicationReview(batch, binding: current)
            else {
                throw SyncIssue.stalePreview
            }
            var before = Files()
            before[CloudPaths.binding] = try files.bytes(CloudPaths.binding)
            before[CloudPaths.batch] = try files.bytes(CloudPaths.batch)
            current.paused = true
            current.connectionRevision = UUID()
            try journal.commit(
                title: "暂停并重新准备未发布的更改", before: before,
                after: [CloudPaths.binding: try CloudFiles.encode(current)], recordSync: false)
        }
    }
}
