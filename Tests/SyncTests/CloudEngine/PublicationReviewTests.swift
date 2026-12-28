import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct PublicationReviewTests {
    @Test(arguments: [false, true])
    func provenAcceptedSubmissionCanBeAcknowledgedAfterWriteAccessBecomesReadOnly(_ fast: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub, fast: fast)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.edit(lesson, "发布后转为只读")
        await hub.after { throw CloudTransportError.network }
        await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }
        let accepted = await hub.current
        let review = try #require(try await lab.store.cloudSummary().publication)
        #expect(review.stage == .submitted && review.capturedChanges == 1 && !review.canReplan)
        #expect(review.fast == fast)
        await hub.tweak(canWrite: false)
        let before = await hub.requests
        let checked = try await lab.reopen(fast: fast).synchronize()
        #expect(checked.binding?.confirmedCommit == accepted)
        #expect(checked.binding?.repository.canWrite == false)
        #expect(checked.pending.isEmpty && !checked.pendingBatch)
        #expect(checked.phase == .synced)
        let after = await hub.requests
        #expect(after.filter { $0 == "updateRefs" } == before.filter { $0 == "updateRefs" })
        #expect(await hub.accepted == 2)
        try await lab.edit(lab.current(), "只读期间继续写")
        await #expect(throws: SyncIssue.readOnly) { try await lab.coordinator.synchronize() }
        #expect(try await lab.store.cloudSummary().pending.count == 1)
        #expect(await hub.current == accepted)
    }

    @Test(arguments: [false, true])
    func inspectionIsReadOnlyWhileTheResultIsUncertain(_ fast: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub, fast: fast)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.edit(lesson, "保留这一份")
        await hub.after { throw CloudTransportError.network }
        await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }
        let record = try #require(try await lab.store.cloudSummary().publication)
        let files = lab.coordinator.files
        let prior = try #require(try files.bytes(CloudPaths.batch))
        let snapshot = await hub.current
        let reopened = lab.reopen(fast: fast)
        #expect(throws: SyncIssue.stalePreview) { try reopened.deferUnsentPlan(record) }
        let view = try await reopened.preview(
            MemoryRemote.repo, branch: "main", options: .init(), resetBaseline: true)
        #expect(view.reviewOnly && view.rechecking && view.unfinishedPublication == record)
        #expect(view.commit == snapshot && view.remoteLessons == 1)
        await #expect(throws: SyncIssue.reviewRequired) { try await reopened.connect(view) }
        #expect(try files.bytes(CloudPaths.batch) == prior)
        #expect(try await lab.store.cloudSummary().pending.count == 1)
        #expect(try await reopened.synchronize().phase == .synced)
        #expect(await hub.current == snapshot)
        #expect(await hub.accepted == 2)
        #expect(throws: SyncIssue.stalePreview) { try reopened.deferUnsentPlan(record) }
        await #expect(throws: SyncIssue.reviewRequired) { try await reopened.connect(view) }
    }

    @Test(arguments: [false, true])
    func explicitReplanAfterDefinitiveRefusalKeepsQueueObjectsAndStopsAutomaticRetry(_ fast: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub, fast: fast)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect(options: .init(automatic: true))
        try await lab.edit(lesson, "仓库规则拒绝")
        await hub.before { throw CloudTransportError.rulesRejected }
        await #expect(throws: CloudTransportError.rulesRejected) { try await lab.coordinator.synchronize() }
        let prior = try await lab.store.cloudSummary()
        let review = try #require(prior.publication)
        #expect(review.stage == .preparing && review.canReplan && review.fast == fast)
        #expect((review.commit == nil) == fast)
        let wrong = CloudCoordinator(library: lab.store, transport: hub, userID: 72, credentialContext: "wrong")
        #expect(throws: SyncIssue.stalePreview) { try wrong.deferUnsentPlan(review) }
        let restart = lab.reopen(fast: fast)
        try restart.deferUnsentPlan(review)
        let updated = try await lab.store.cloudSummary()
        #expect(updated.binding?.paused == true && !updated.pendingBatch && updated.phase == .paused)
        #expect(updated.pending == prior.pending)
        #expect(updated.binding?.confirmedCommit == prior.binding?.confirmedCommit)
        #expect(try await lab.current().blocks.first?.text == "仓库规则拒绝")
        #expect(throws: SyncIssue.stalePreview) { try restart.deferUnsentPlan(review) }
        await #expect(throws: SyncIssue.paused) { try await restart.synchronize() }
        #expect(await hub.accepted == 1)
        try await restart.reconnect()
        #expect(try await restart.synchronize().phase == .synced)
        #expect(await hub.accepted == 2)
    }

    @Test func aFormerPreparationReviewCannotCancelASubmittedRetryOfThatVeryBatch() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.edit(lesson, "预览之后发布")
        await hub.before { throw CloudTransportError.rulesRejected }
        await #expect(throws: CloudTransportError.rulesRejected) { try await lab.coordinator.synchronize() }
        let earlier = try #require(try await lab.store.cloudSummary().publication)
        await hub.after { throw CloudTransportError.network }
        await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }
        let waiting = try #require(try await lab.store.cloudSummary().publication)
        #expect(earlier.id == waiting.id && earlier.canReplan && !waiting.canReplan)
        #expect(throws: SyncIssue.stalePreview) { try lab.reopen().deferUnsentPlan(earlier) }
        #expect(try await lab.store.cloudSummary().publication == waiting)
        #expect(try await lab.reopen().synchronize().phase == .synced)
        #expect(await hub.accepted == 2)
    }
}
