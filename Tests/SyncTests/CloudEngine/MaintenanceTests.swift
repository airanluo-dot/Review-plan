import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct MaintenanceTests {
    private func depots(_ lab: Lab) async throws -> DiskVaultObjects {
        let id = try #require(try await lab.store.cloudSummary().binding?.id)
        return .init(home: lab.home, namespace: id)
    }

    private func age(_ target: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-86_420)], ofItemAtPath: target.path)
    }

    @Test func onlyConfirmedPublishedOriginalWithSecondVerifiedCopyCanBeReclaimed() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect(options: .init(gitThreshold: 512))
        let file = lab.home.deletingLastPathComponent().appendingPathComponent("合成原件.txt")
        let data = Data(repeating: 96, count: (4 << 20) + 900)
        try data.write(to: file)
        _ = try await lab.store.attach([file], lesson: lesson.id)
        let depot = try await depots(lab)
        let table = try await lab.store.cloudSummary()
        let row = try #require(table.assets.first)
        let live = lab.root.appendingPathComponent(row.path)
        let stage = try depot.original(Digest.of(data))
        #expect(try Data(contentsOf: stage) == data)
        await hub.skipPublishOnce()
        await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }
        #expect(try await lab.store.cloudSummary().pendingBatch)
        #expect(try await lab.store.clearVerifiedCache() == 0)
        #expect(try Data(contentsOf: stage) == data)
        #expect(await hub.lfsUploads == 1)
        await hub.before {
            await #expect(throws: SyncIssue.busy) { try await lab.store.clearVerifiedCache() }
        }
        let confirmed = try await lab.reopen().synchronize()
        #expect(confirmed.phase == .synced)
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try Data(contentsOf: live) == data)
        #expect(try Data(contentsOf: file) == data)
        #expect(await hub.lfsUploads == 1)
        // Recreate a staging copy with no matching resident original.
        try data.write(to: stage)
        try Data("new and unique local work".utf8).write(to: live, options: .atomic)
        _ = try await lab.store.clearVerifiedCache()
        #expect(try Data(contentsOf: stage) == data)
        #expect(try Data(contentsOf: live) == Data("new and unique local work".utf8))
    }

    @Test func cleanupProtectsTheDirtyLessonAndCanReclaimAnIndependentCachedFile() async throws {
        let hub = MemoryRemote(), sender = try Lab(hub), reader = try Lab(hub)
        await hub.setup(try emptyVault())
        let a = try await sender.seed("需要保持"), b = try await sender.seed("独立课程")
        for (i, lesson) in [a, b].enumerated() {
            let file = sender.home.deletingLastPathComponent().appendingPathComponent("材料\(i + 1).txt")
            try Data(repeating: UInt8(65 + i), count: (i + 1) * 4096).write(to: file)
            _ = try await sender.store.attach([file], lesson: lesson.id)
        }
        try await sender.connect()
        try await reader.connect()
        let assets = try await reader.store.cloudSummary().assets
        let downloads = try await reader.coordinator.hydrateOriginals(assets.map(\.id))
        let active = try #require(assets.first(where: { $0.lessonID == a.id }))
        let disposable = try #require(assets.first(where: { $0.lessonID == b.id }))
        try await reader.edit(a, "本机新正文")
        let prior = try await reader.store.cloudSummary()
        let released = try await reader.store.clearVerifiedCache()
        #expect(released == disposable.size)
        #expect(FileManager.default.fileExists(atPath: try #require(downloads[active.id]).path))
        #expect(!FileManager.default.fileExists(atPath: try #require(downloads[disposable.id]).path))
        let retained = try await reader.reopen().library.cloudSummary()
        #expect(retained.pending.map(\.id) == prior.pending.map(\.id))
        #expect(retained.binding?.confirmedCommit == prior.binding?.confirmedCommit)
        #expect(retained.assets.first(where: { $0.id == disposable.id })?.availability == .evicted)
        _ = try await reader.coordinator.synchronize()
        #expect(await hub.visible().keys.allSatisfy { !$0.contains("tombstones/attachment") })
    }

    @Test func ageAloneCannotReleaseActiveOrUnverifiedObjects() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        let depot = try await depots(lab)
        let binding = try #require(try await lab.store.cloudSummary().binding)
        let checkpoint = try #require(try lab.coordinator.files.checkpoint(binding))
        let baseline = try depot.snapshot(checkpoint.confirmed)
        let document = try #require(baseline.files["content/" + lesson.modules[0].path])
        let old = try depot.store(Data("old fixture blob".utf8))
        let recent = try depot.store(Data("recent fixture blob".utf8))
        let wrong = try depot.store(Data("corrupt fixture blob".utf8))
        let path = try depot.url(wrong)
        try Data("not an owned version".utf8).write(to: path, options: .atomic)
        for ref in [old, wrong, document, checkpoint.confirmed] { try age(depot.url(ref)) }
        let other = DiskVaultObjects(home: lab.home, namespace: UUID())
        let unrelated = try other.store(Data("other library".utf8))
        try age(other.url(unrelated))
        let history = try await lab.store.history()
        let removed = try await lab.store.clearVerifiedCache()
        #expect(removed == old.size)
        #expect(try !depot.has(old))
        #expect(try depot.has(recent))
        #expect(try depot.has(document))
        #expect(try depot.has(checkpoint.confirmed))
        #expect(try other.has(unrelated))
        #expect(try Data(contentsOf: path) == Data("not an owned version".utf8))
        #expect(try await lab.store.history() == history)
        #expect(try await lab.reopen().synchronize().phase == .synced)
    }

    @Test func retainedConflictStillHasBothBytesAfterUserAndAutomaticSweep() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await a.seed()
        try await a.connect()
        try await b.connect()
        try await a.edit(lesson, "保留本机字节")
        try await b.edit(lesson, "保留远端字节")
        _ = try await b.coordinator.synchronize()
        let disputed = try #require(try await a.coordinator.synchronize().conflicts.first)
        try await a.store.chooseConflict(disputed, choice: .remote)
        _ = try await a.coordinator.synchronize()
        let settled = try #require(try await a.store.retainedConflicts().first)
        let depot = try await depots(a)
        for ref in [settled.primaryFile.base, settled.primaryFile.local, settled.primaryFile.remote].compactMap({
            $0
        }) {
            try age(depot.url(ref))
        }
        _ = try await a.store.clearVerifiedCache()
        let comparison = try await a.reopen().library.compareConflict(settled)
        #expect(comparison.local.contains("保留本机字节"))
        #expect(comparison.remote.contains("保留远端字节"))
        let schedule = MaintenanceSchedule(), now = ContinuousClock.now, other = UUID()
        #expect(await schedule.due(depot.namespace, now: now))
        #expect(await !schedule.due(depot.namespace, now: now.advanced(by: .seconds(86399))))
        #expect(await schedule.due(other, now: now))
        #expect(await schedule.due(depot.namespace, now: now.advanced(by: .seconds(86400))))
    }
}
