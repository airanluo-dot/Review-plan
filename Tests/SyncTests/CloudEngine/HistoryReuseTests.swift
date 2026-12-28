import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct HistoryReuseTests {
    @Test func unchangedOperationsOnAFreshDescendantNeedOnlyTheNewTree() async throws {
        let hub = MemoryRemote(), source = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await source.seed()
        try await source.connect()
        for _ in 0..<6 {
            let old = try await source.store.trash([lesson.id])
            _ = try await source.coordinator.synchronize()
            let token = try #require(old.personal.trash.first?.id)
            _ = try await source.store.recoverTrash(token)
            _ = try await source.coordinator.synchronize()
        }
        let previous = await hub.current
        let target = try Lab(hub)
        let beginning = await hub.requestedTrees.count
        try await target.connect()
        let firstRead = await hub.requestedTrees.count - beginning
        #expect(firstRead == 13)
        let start = await hub.requestedTrees.count
        let priorComparisons = await hub.ancestryCalls
        await hub.edit("README.md", Data("unmanaged".utf8))
        let change = await hub.current
        let updated = try await target.reopen().synchronize()
        #expect(updated.binding?.confirmedCommit == change && change != previous)
        #expect(updated.phase == .synced && updated.pending.isEmpty)
        let delta = await hub.requestedTrees.count - start
        let comparisons = await hub.ancestryCalls - priorComparisons
        print(
            "HISTORY_REUSE sourceCommits=12 initialTreeRequests=\(firstRead) deltaTrees=\(delta) deltaAncestry=\(comparisons)"
        )
        #expect(delta == 1 && comparisons == 1)
        let requests = await hub.requestedTrees.count
        try await target.edit(target.current(), "普通正文修改")
        #expect(try await target.reopen().synchronize().phase == .synced)
        let unchanged = await hub.requestedTrees.count - requests
        print("HISTORY_REUSE sameHeadFollowupTrees=\(unchanged)")
        #expect(unchanged == 0)
        #expect(try await target.current().blocks[0].text == "普通正文修改")
    }
}

extension HistoryReuseTests {
    @Test func olderCheckpointMustBeReverifiedAndBranchRewindIsNeverInherited() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        let before = await hub.current
        let archived = try await lab.store.trash([lesson.id])
        try await lab.coordinator.synchronize()
        let id = try #require(archived.personal.trash.first?.id)
        _ = try await lab.store.recoverTrash(id)
        try await lab.coordinator.synchronize()
        let accepted = await hub.current
        let files = lab.coordinator.files
        let binding = try #require(try files.binding())
        var old = try #require(try files.checkpoint(binding))
        old.historyProof = nil
        try files.put(old, CloudPaths.checkpoint)
        let first = await hub.requestedTrees.count
        #expect(try await lab.reopen().synchronize().phase == .synced)
        #expect(await hub.requestedTrees.count - first == 2)
        #expect(try files.checkpoint(binding)?.verifiedHistory == old.confirmed)
        let next = await hub.requestedTrees.count
        try await lab.reopen().synchronize()
        #expect(await hub.requestedTrees.count == next)
        await hub.reset(to: before)
        await #expect(throws: SyncIssue.historyRewritten) { try await lab.reopen().synchronize() }
        let blocked = try await lab.store.cloudSummary()
        #expect(blocked.binding?.paused == true)
        #expect(blocked.binding?.confirmedCommit == accepted)
        #expect(try await lab.current().id == lesson.id)
    }
}

extension HistoryReuseTests {
    @Test(arguments: ["missing", "damaged", "newHead", "sameHead"])
    func firstReadRechecksAuthorityAndNeverTrustsAChangedOrMissingPreview(_ condition: String) async throws {
        let hub = MemoryRemote(), source = try Lab(hub), target = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await source.seed()
        try await source.edit(lesson, "首次预览")
        try await source.connect()
        let preview = try await target.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        try await target.coordinator.connect(preview)
        let prior = try await target.store.cloudSummary()
        #expect(prior.binding?.confirmedCommit == nil && prior.phase == .pending)
        #expect(try await target.store.scan().catalog.lessons.isEmpty)
        let observed = try #require(prior.binding?.reviewedRemote)
        #expect(observed.commit == preview.commit && observed.reference == preview.remote)
        let objects = DiskVaultObjects(home: target.home, namespace: preview.binding.id)
        let cached = try objects.url(observed.reference)
        switch condition {
        case "missing": try FileManager.default.removeItem(at: cached)
        case "damaged": try Data("unverified".utf8).write(to: cached, options: .atomic)
        case "newHead":
            try await hub.editBlock("content/" + lesson.modules[0].path, from: "首次预览", to: "稍后更新")
        default: break
        }
        let initialCalls = await hub.authorizations
        let initialTrees = await hub.requestedTrees.count
        let current = await hub.current
        let result = try await target.reopen().synchronize()
        #expect(await hub.authorizations > initialCalls)
        #expect(await hub.requestedTrees.count - initialTrees == (condition == "sameHead" ? 0 : 1))
        #expect(result.phase == .synced && result.binding?.confirmedCommit == current)
        #expect(result.binding?.reviewedRemote == nil)
        let actual = try await target.current().blocks[0].text
        #expect(actual == (condition == "newHead" ? "稍后更新" : "首次预览"))
        #expect(await hub.accepted == 1)
    }

    @Test func aCachedPreviewDoesNotPermitReadingAfterRepositoryAccessIsRemoved() async throws {
        let hub = MemoryRemote(), sender = try Lab(hub), receiver = try Lab(hub)
        await hub.setup(try emptyVault())
        _ = try await sender.seed()
        try await sender.connect()
        let preview = try await receiver.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        try await receiver.coordinator.connect(preview)
        await hub.hidden(true)
        await #expect(throws: CloudTransportError.notFound) { try await receiver.reopen().synchronize() }
        #expect(try await receiver.store.scan().catalog.lessons.isEmpty)
        let frozen = try await receiver.store.cloudSummary()
        #expect(frozen.binding?.confirmedCommit == nil && frozen.pending.count == 1)
        let otherAuthority = CloudCoordinator(
            library: receiver.store, transport: hub, userID: 71,
            credentialContext: "second authority")
        let before = await hub.authorizations
        await #expect(throws: SyncIssue.changed) {
            try await otherAuthority.preview(
                MemoryRemote.repo, branch: "main", options: .init(), resetBaseline: true)
        }
        #expect(await hub.authorizations == before)
        await hub.hidden(false)
        #expect(try await receiver.reopen().synchronize().phase == .synced)
    }
}
