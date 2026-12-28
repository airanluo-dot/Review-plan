import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct CloudConnectionRecoveryTests {
    @Test func reopensPendingCreationByUserAndAuthorityAndForgetsOnlyExactAttempt() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.loseCreation()
        await #expect(throws: CloudTransportError.creationUncertain) {
            try await lab.coordinator.create(name: "study")
        }
        let reads = await hub.authorizations
        let resumed = lab.reopen()
        let entry = try #require(try await resumed.unfinishedCreations().first)
        #expect(entry.request.isPrivate)
        #expect(entry.confirmedRepositoryID == nil && !entry.submittedManifest)
        #expect(await hub.authorizations == reads)
        await #expect(throws: CloudTransportError.identityChanged) {
            try await resumed.create(name: "study", isPrivate: false)
        }
        for (user, authority) in [(Int64(71), "different-broker"), (93, "test-scope")] {
            let untrusted = CloudCoordinator(
                library: lab.store, transport: hub, userID: user,
                credentialContext: authority)
            #expect(try await untrusted.unfinishedCreations().isEmpty)
            await #expect(throws: SyncIssue.stalePreview) { try await untrusted.forgetCreation(entry) }
        }
        let stale = IncompleteCreation(
            request: .init(name: "study"), confirmedRepositoryID: nil,
            submittedManifest: false)
        await #expect(throws: SyncIssue.stalePreview) { try await resumed.forgetCreation(stale) }
        #expect(try await resumed.unfinishedCreations().first?.request == entry.request)
        let prior = await hub.current
        let before = await hub.visible()
        try await resumed.forgetCreation(entry)
        #expect(try await resumed.unfinishedCreations().isEmpty)
        #expect(await hub.current == prior)
        #expect(await hub.visible() == before)
        #expect(await hub.authorizations == reads)
        #expect(await hub.accepted == 0)
        await #expect(throws: CloudTransportError.nameConflict) { try await resumed.create(name: "study") }
        #expect(try await resumed.unfinishedCreations().isEmpty)
        #expect(await hub.accepted == 0)
    }

    @Test func repoCreatedAndManifestReplyLostVerifiesOriginalSubmissionOnly() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.after { throw CloudTransportError.network }
        await #expect(throws: CloudTransportError.network) { try await lab.coordinator.create(name: "weekend") }
        let rerun = lab.reopen()
        let entry = try #require(try await rerun.unfinishedCreations().first)
        #expect(entry.confirmedRepositoryID == MemoryRemote.repo.id)
        #expect(entry.submittedManifest)
        let original = try #require(await hub.visible()[VaultManifest.path])
        let decoded = try VaultManifest.decode(original)
        let previous = await hub.current
        await hub.edit("README.md", Data("additional content".utf8))
        let next = await hub.current
        #expect(previous != next)
        let repository = try await rerun.create(name: entry.request.name)
        #expect(repository.isPrivate && repository.name == "weekend")
        #expect(await hub.accepted == 1)
        #expect(await hub.current == next)
        #expect(try await rerun.unfinishedCreations().isEmpty)
        let candidates = try await rerun.discover()
        #expect(candidates.repositories.first?.manifest?.vaultId == decoded.vaultId)
        #expect(try await lab.store.cloudSummary().binding == nil)
        await #expect(throws: SyncIssue.stalePreview) { try await rerun.forgetCreation(entry) }
    }

    @Test func newlyAddedFileDuringAutoInitializationIsNeverAdoptedByName() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.loseCreation()
        await #expect(throws: CloudTransportError.creationUncertain) {
            try await lab.coordinator.create(name: "weekend")
        }
        let stale = try #require(try await lab.coordinator.unfinishedCreations().first)
        await hub.edit("unrelated.txt", Data("A different writer".utf8))
        await #expect(throws: SyncIssue.notInitialized) { try await lab.reopen().create(name: "weekend") }
        let current = try #require(try await lab.coordinator.unfinishedCreations().first)
        #expect(current.id == stale.id && current.confirmedRepositoryID == MemoryRemote.repo.id)
        #expect(!current.submittedManifest)
        #expect(await hub.accepted == 0)
        await #expect(throws: SyncIssue.stalePreview) { try await lab.coordinator.forgetCreation(stale) }
        let external = try VaultManifest(displayName: "不属于此创建请求").encoded()
        await hub.edit(VaultManifest.path, external)
        await #expect(throws: CloudTransportError.creationUncertain) {
            try await lab.reopen().create(name: "weekend")
        }
        try await lab.coordinator.forgetCreation(current)
        #expect(await hub.visible()[VaultManifest.path] == external)
        #expect(try await lab.coordinator.unfinishedCreations().isEmpty)
    }

    @Test func editedLibraryOrChangedRemoteRequiresANewFirstPreview() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let item = try await lab.seed()
        let first = try await lab.coordinator.preview(hub.repository, branch: "main", options: .init())
        try await lab.edit(item, "saved after preview")
        await #expect(throws: SyncIssue.stalePreview) { try await lab.coordinator.connect(first) }
        let second = try await lab.coordinator.preview(hub.repository, branch: "main", options: .init())
        await hub.edit("inbox/late.txt", Data("after second preview".utf8))
        await #expect(throws: SyncIssue.stalePreview) { try await lab.coordinator.connect(second) }
        #expect(try await lab.store.cloudSummary().binding == nil)
        #expect(await hub.accepted == 0)
        try await lab.connect()
        #expect(try await lab.current().blocks.first?.text == "saved after preview")
        #expect(try await lab.store.cloudSummary().inbox.count == 1)
        #expect(await hub.accepted == 1)
    }

    @Test func repeatedHydrationAndControlChangesDoNotCreateDestructiveUndoActions() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await a.seed()
        let file = a.home.deletingLastPathComponent().appendingPathComponent("合成.txt")
        let data = Data(String(repeating: "material\n", count: 1400).utf8)
        try data.write(to: file)
        _ = try await a.store.attach([file], lesson: lesson.id)
        let options = SyncOptions(gitThreshold: 1024)
        try await a.connect(options: options)
        try await b.connect(options: options)
        let initial = try await b.store.history()
        let id = try #require(try await b.store.cloudSummary().assets.first?.id)
        let folder = b.home.appendingPathComponent("history")
        let existing = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        for _ in 0..<8 {
            let path = try await b.coordinator.hydrate(id)
            #expect(try Data(contentsOf: path) == data)
            try await b.store.evictOriginal(id)
            #expect(!FileManager.default.fileExists(atPath: path.path))
            _ = try await b.reopen().synchronize()
        }
        #expect(try await b.store.history() == initial)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == existing)
        #expect(await hub.accepted == 1)
        try await b.edit(b.current(), "new")
        let point = try #require(try await b.store.history().first)
        #expect(!initial.contains(point))
        _ = try await b.store.undo(point)
        #expect(try await b.current().blocks.first?.text == lesson.blocks.first?.text)
        #expect(try await b.store.cloudSummary().pending.count == 2)
    }
}
