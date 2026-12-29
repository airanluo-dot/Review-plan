import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct ReviewEventTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_300.0123457)

    private func event(
        _ block: UUID, _ seconds: Double = 0, _ result: VaultReviewEvent.Result = .good,
        id: UUID = UUID()
    ) -> VaultReviewEvent {
        .init(id: id, subjectID: block, role: "block", date: start.addingTimeInterval(seconds), result: result)
    }

    @Test(arguments: [false, true])
    func sameAndDifferentIDsSurviveOfflineRetryAndReopen(fast: Bool) async throws {
        let hub = MemoryRemote(), a = try Lab(hub, fast: fast), b = try Lab(hub, fast: fast)
        await hub.setup(try emptyVault())
        let block = try #require(try await a.seed().blocks.first?.id)
        try await a.connect()
        try await b.connect()
        let shared = event(block), own = event(block, 30, .easy), other = event(block, 19, .hard)
        let historyBefore = try await a.store.history()
        await hub.connectivity(false)
        for item in [shared, shared, own] { try await a.store.recordReview(item) }
        for item in [other, shared, other] { try await b.store.recordReview(item) }
        #expect(try await a.store.history() == historyBefore)
        #expect(try await a.store.cloudSummary().pending.count == 2)
        #expect(try await b.store.cloudSummary().pending.count == 2)
        await #expect(throws: CloudTransportError.offline) { try await a.coordinator.synchronize() }
        await hub.connectivity(true)
        await hub.after {
            await hub.connectivity(false)
            throw CloudTransportError.network
        }
        await #expect(throws: CloudTransportError.network) { try await a.reopen(fast: fast).synchronize() }
        #expect(try await a.store.cloudSummary().pendingBatch)
        await hub.connectivity(true)
        #expect(try await b.coordinator.synchronize().phase == .synced)
        for _ in 0..<3 {
            for peer in [a, b] {
                let result = try await peer.reopen(fast: fast).synchronize()
                #expect(result.phase == .synced)
                #expect(result.pending.isEmpty && !result.pendingBatch)
                let fresh = Library(root: peer.root, home: peer.home)
                let records = try await fresh.scan().personal
                #expect(records.reviews(for: block) == [own, other, shared])
                #expect(records.entry(block) == ProgressEntry())
                let dates = try VaultReviewEvent.schedules(Array(records.reviewEvents.values))
                #expect(dates == [block: own.date.addingTimeInterval(6 * 86_400)])
            }
        }
        let events = await hub.visible().filter { $0.key.hasPrefix("state/review-events/") }
        #expect(events.count == 3)
        for item in [shared, own, other] {
            let path = "state/review-events/" + item.id.uuidString.lowercased() + ".json"
            let data = try #require(events[path])
            #expect(try JSONDecoder().decode(VaultReviewEvent.self, from: data) == item)
        }
        #expect(await hub.accepted == 3)
    }

    @Test(arguments: [false, true])
    func lostReplyOnlyConfirmsReviewsPresentInTheRecoveredBatch(fast: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub, fast: fast)
        await hub.setup(try emptyVault())
        let block = try #require(try await lab.seed().blocks.first?.id)
        try await lab.connect()
        let first = event(block), second = event(block, 1, .easy)
        let stale = try await lab.store.cloudSummary()
        try await lab.store.recordReview(first)
        #expect(stale.reviewDelivery(for: first) == .unconfirmed)
        await hub.before { try await lab.store.recordReview(second) }
        await hub.after { throw CloudTransportError.network }
        await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }

        let fresh = Library(root: lab.root, home: lab.home)
        let interrupted = try await fresh.cloudSummary()
        #expect(interrupted.pendingBatch && interrupted.reviewDelivery(for: first) == .queued)
        #expect(interrupted.reviewDelivery(for: second) == .queued)
        #expect(try await fresh.reviewReceipt(for: first) == nil)
        let retry = lab.reopen(fast: fast)
        let recovered = try await retry.synchronize()
        let receipt = try #require(try await fresh.reviewReceipt(for: first))
        #expect(recovered.pending.count == 1 && !recovered.pendingBatch)
        #expect(recovered.reviewDelivery(for: first, receipt: receipt) == .confirmed)
        #expect(recovered.reviewDelivery(for: second, receipt: receipt) == .queued)
        #expect(try await fresh.reviewReceipt(for: second) == nil)
        #expect(try await fresh.reviewReceipt(for: event(block, 3, .hard, id: first.id)) == nil)
        let final = try await retry.synchronize()
        #expect(final.phase == .synced && final.pending.isEmpty)
        #expect(final.reviewDelivery(for: first, receipt: receipt) == .unconfirmed)
        for review in [first, second] {
            let current = try #require(try await fresh.reviewReceipt(for: review))
            #expect(final.reviewDelivery(for: review, receipt: current) == .confirmed)
        }
        #expect(try await fresh.scan().personal.reviews(for: block) == [second, first])
        #expect(await hub.visible().keys.filter { $0.hasPrefix("state/review-events/") }.count == 2)
    }

    @Test(arguments: [false, true])
    func localRecordsNeverEnterPublicOrExcludedProgress(isPublic: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        if isPublic { await hub.tweak(visibility: "public") }
        let block = try #require(try await lab.seed().blocks.first?.id)
        let first = event(block), second = event(block, 10, .again)
        try await lab.store.recordReview(first)
        try await lab.connect(options: .init(personal: .init(progress: isPublic)), publicAllowed: isPublic)
        try await lab.store.recordReview(second)
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        #expect(try await lab.store.cloudSummary().reviewDelivery(for: second) == .local)
        #expect(try await lab.store.reviewReceipt(for: second) == nil)
        #expect(try await lab.reopen().synchronize().phase == .synced)
        let files = await hub.visible()
        #expect(!files.keys.contains { $0.hasPrefix("state/review-events/") })
        for review in [first, second] {
            let token = Data(review.id.uuidString.lowercased().utf8)
            #expect(!files.values.contains { $0.range(of: token) != nil })
        }
        #expect(try await lab.store.scan().personal.reviews(for: block) == [second, first])
    }

    @Test func privateBackupIsAdditivePublicExportIsCleanAndIDCollisionsFailClosed() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        let lesson = try await lab.seed()
        let block = try #require(lesson.blocks.first?.id)
        let first = event(block), latest = event(block, 50, .again)
        let base = lab.home.deletingLastPathComponent()
        let old = base.appendingPathComponent("含私人记录"), published = base.appendingPathComponent("分享")
        try await lab.store.recordReview(first)
        try await lab.store.export(to: old, includePersonal: true)
        try await lab.store.export(to: published, includePersonal: false)
        let publicFiles = try FileTree.read(published)
        #expect(!publicFiles.values.contains { $0.range(of: Data(first.id.uuidString.lowercased().utf8)) != nil })
        let payload = try Data(contentsOf: old.appendingPathComponent(Journal.state))
        #expect(try Personal.decode(payload).reviewEvents == [first.id: first])
        try await lab.store.recordReview(latest)
        try await lab.edit(lesson, "修改正文")
        let plan = try await lab.store.previewRestore(from: old)
        #expect(plan.reviewCount == 1 && plan.retainedReviews == 1)
        let restored = try await lab.store.restore(plan)
        #expect(restored.personal.reviews(for: block) == [latest, first])
        #expect(restored.catalog.lessons.first?.blocks.first?.text == lesson.blocks.first?.text)
        let before = try await lab.store.scan().personal
        for invalid in [
            event(block, 4, id: first.id), event(block, 4, id: lesson.id), event(first.id),
            event(lesson.id), event(UUID()), event(block, 5, id: block),
        ] {
            await #expect(throws: (any Error).self) { try await lab.store.recordReview(invalid) }
        }
        #expect(try await lab.store.scan().personal == before)
        let prior = try #require(restored.point)
        let undone = try await lab.store.undo(prior)
        #expect(undone.personal.reviews(for: block) == [latest, first])
        #expect(undone.catalog.lessons.first?.blocks.first?.text == "修改正文")
    }

    @Test func stableRecordIdentityCannotBeReassignedByArchiveOrAnotherDevice() async throws {
        let hub = MemoryRemote(), one = try Lab(hub), two = try Lab(hub)
        await hub.setup(try emptyVault())
        let block = try #require(try await one.seed().blocks.first?.id)
        try await one.connect()
        try await two.connect()
        let item = event(block), changed = event(block, 1, .again, id: item.id)
        let stored = try await one.store.recordReview(item)
        try await two.store.recordReview(changed)
        try await one.coordinator.synchronize()
        let before = await hub.visible()
        do {
            let summary = try await two.coordinator.synchronize()
            #expect(summary.phase != .synced)
        } catch { /* Invalid immutable identity must stop application. */  }
        #expect(await hub.visible() == before)
        #expect(try await two.store.scan().personal.reviewEvents == [changed.id: changed])
        #expect(try await two.store.cloudSummary().pending.count == 1)

        var raw = try #require(try JSONSerialization.jsonObject(with: stored.encoded()) as? [String: Any])
        let wrong = try JSONSerialization.jsonObject(with: JSONEncoder().encode(changed))
        let original = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
        raw["reviewEvents"] = [original, wrong]
        #expect(throws: (any Error).self) { try Personal.decode(JSONSerialization.data(withJSONObject: raw)) }
        raw["reviewEvents"] = [original, original]
        #expect(try Personal.decode(JSONSerialization.data(withJSONObject: raw)) == stored)
    }
}
