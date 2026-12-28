import Foundation
import StudyCore
import Testing

@testable import StudyStore

private actor PreviewReads {
    let stopAfter: Int?
    private(set) var all = [String]()
    private(set) var blocked = 0
    private let barrier = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    init(stopAfter: Int? = nil) { self.stopAfter = stopAfter }

    func capture(_ oid: String) async throws {
        all.append(oid)
        guard let stopAfter, all.count > stopAfter else { return }
        blocked += 1
        if blocked == 4 {
            barrier.continuation.yield(())
            barrier.continuation.finish()
        }
        // Remain suspended until cancellation. A busy hosted runner can
        // spend tens of seconds preparing the disk-backed preview.
        try await Task.sleep(for: .seconds(120))
        throw CloudTransportError.network
    }

    func expectFourActive() async throws {
        let events = barrier.stream
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in events { return }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(90))
                throw CloudTransportError.network
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
        #expect(blocked == 4)
    }
}

@Suite struct PreviewCacheTests {
    private func fixture() async throws -> (MemoryRemote, Lab, VaultBlob) {
        let hub = MemoryRemote(), sender = try Lab(hub), reader = try Lab(hub)
        await hub.setup(try emptyVault())
        let first = try await sender.seed("远端讲义")
        for name in ["网络", "微积分", "三角形", "力学"] { _ = try await sender.seed(name) }
        try await sender.edit(first, "仅用于预览的合成课程")
        try await sender.connect()
        let data = try #require(await hub.visible()["content/" + first.modules[0].path])
        return (hub, reader, .init(oid: GitBlobHash.oid(data), size: Int64(data.count)))
    }

    @Test func interruptInitialPullAtFourActiveRequestsResumeAfterReopenAndProtectConnectedCache() async throws {
        let (hub, target, _) = try await fixture()
        let empty = try await target.coordinator.previewCache()
        #expect(empty.files == 0)
        let capture = PreviewReads(stopAfter: 9)
        await hub.observeDownloads { try await capture.capture($0) }
        let task = Task {
            try await target.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        }
        defer { task.cancel() }
        try await capture.expectFourActive()
        await #expect(throws: SyncIssue.busy) { try await target.reopen().clearPreviewCache(empty) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await target.store.cloudSummary().binding == nil)
        #expect(try await target.store.scan().catalog.lessons.isEmpty)
        let partial = try await target.reopen().previewCache()
        #expect(partial.repositories == 1 && partial.files == 8 && partial.bytes > 0)
        let durable = Set(await capture.all.prefix(9))
        let reopened = PreviewReads()
        await hub.observeDownloads { try await reopened.capture($0) }
        let coordinator = target.reopen()
        let review = try await coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        let requests = await reopened.all
        #expect(!requests.isEmpty && durable.isDisjoint(with: requests))
        #expect(durable.union(requests).count == (await hub.visible().count) - 1)
        let latest = try await coordinator.previewCache()
        #expect(latest.files > partial.files)
        await #expect(throws: SyncIssue.stalePreview) { try await coordinator.clearPreviewCache(partial) }
        try await coordinator.connect(review)
        await #expect(throws: SyncIssue.stalePreview) { try await coordinator.clearPreviewCache(latest) }
        #expect(try await coordinator.previewCache().files == 0)
        #expect(try await coordinator.synchronize().phase == .synced)
        #expect(try await target.store.scan().catalog.lessons.count == 5)
        #expect(await hub.accepted == 1)
        print(
            "PREVIEW_RESUME verified=\(durable.count) pausedRequests=4 reloaded=\(requests.count) duplicateRequests=0"
        )
    }

    @Test func cleanOnlyPreviouslyVerifiedIncomingFilesWithoutTouchingLocalProjectionOrParts() async throws {
        let (hub, target, sample) = try await fixture()
        let lesson = try await target.seed("本机独立资料")
        try await target.edit(lesson, "未发布的本机笔记")
        let actual = try await target.current()
        let input = target.home.deletingLastPathComponent().appendingPathComponent("大讲义.txt")
        let original = Data(repeating: 88, count: 8_674)
        try original.write(to: input)
        _ = try await target.store.attach([input], lesson: actual.id)
        let options = SyncOptions(gitThreshold: 512)
        let preview = try await target.coordinator.preview(MemoryRemote.repo, branch: "main", options: options)
        let namespace = preview.binding.id
        let objects = DiskVaultObjects(home: target.home, namespace: namespace)
        let local = try objects.snapshot(preview.local)
        let projected = try #require(local.files["content/" + lesson.modules[0].path])
        let localBefore = try objects.read(projected)
        let outbound = try objects.original(Digest.of(original))
        #expect(try Data(contentsOf: outbound) == original)
        let staged = try objects.temporary()
        try Data("unknown draft".utf8).write(to: staged)
        let receipt = try await target.coordinator.previewCache()
        #expect(try objects.has(sample))
        let foreign = CloudCoordinator(
            library: target.store, transport: hub, userID: 72, credentialContext: "test-scope")
        let wrongHost = CloudCoordinator(
            library: target.store, transport: hub, userID: 71, credentialContext: "elsewhere")
        for other in [foreign, wrongHost] {
            #expect(try await other.previewCache().bytes == 0)
            await #expect(throws: SyncIssue.stalePreview) { try await other.clearPreviewCache(receipt) }
        }
        let fresh = target.reopen()
        let reloaded = try await fresh.previewCache()
        #expect(reloaded == receipt)
        #expect(target.coordinator.home.path == fresh.home.path)
        let released = try await fresh.clearPreviewCache(receipt)
        #expect(released == receipt.bytes && released > 0)
        #expect(try !objects.has(sample))
        #expect(try objects.read(projected) == localBefore)
        #expect(try Data(contentsOf: outbound) == original)
        #expect(try Data(contentsOf: staged) == Data("unknown draft".utf8))
        #expect(try await target.store.cloudSummary().binding == nil)
        #expect(try await target.store.scan().catalog.lessons.count == 1)
        #expect(try await target.coordinator.previewCache().files == 0)
        let renewed = try await target.coordinator.preview(MemoryRemote.repo, branch: "main", options: options)
        #expect(renewed.binding.id == namespace && renewed.remote == preview.remote)
        #expect(try objects.has(sample))
    }

    @Test func newerFileAtACachedNameCannotBeDeletedEvenWithTheSameLength() async throws {
        let (_, target, original) = try await fixture()
        let preview = try await target.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        let objects = DiskVaultObjects(home: target.home, namespace: preview.binding.id)
        let old = try await target.coordinator.previewCache()
        let url = try objects.url(original)
        let replacement = Data(repeating: 72, count: Int(original.size))
        try replacement.write(to: url, options: .atomic)
        await #expect(throws: SyncIssue.stalePreview) { try await target.coordinator.clearPreviewCache(old) }
        let refreshed = try await target.coordinator.previewCache()
        #expect(refreshed.files == old.files - 1)
        _ = try await target.coordinator.clearPreviewCache(refreshed)
        #expect(try Data(contentsOf: url) == replacement)
        #expect(try await target.coordinator.previewCache().files == 0)
    }
}
