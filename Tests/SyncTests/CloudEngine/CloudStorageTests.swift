import Foundation
import StudyCore
import Testing

@testable import StudyStore

private func boardSnapshot(_ note: String, id: UUID, pan: Int) throws -> Data {
    try JSONSerialization.data(
        withJSONObject: [
            "version": 1,
            "nodes": [
                ["id": id.uuidString, "frame": [[90, 120], [280, 160]], "privateText": note] as [String: Any]
            ], "hiddenIDs": [], "viewport": ["translation": [pan, 10], "scale": 1.2] as [String: Any],
        ], options: [.sortedKeys])
}

@Suite struct CloudStorageTests {
    @Test func selectedPrivateRevisionsNeverEnterTheGitDepot() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        let block = lesson.blocks[0]
        var localEntry = ProgressEntry()
        localEntry.note = "reserved-local-note"
        _ = try await lab.store.record(block.id, expected: .init(), value: localEntry)
        _ = try await lab.store.remember(.init(lesson: lesson.id, block: block.id, canvas: true))
        try await lab.connect()
        var edited = ProgressEntry()
        edited.note = "private-after"
        _ = try await lab.store.record(lesson.id, expected: .init(), value: edited)
        let summary = try await lab.store.cloudSummary()
        let binding = try #require(summary.binding)
        let entry = try #require(summary.pending.first?.entries.first)
        #expect(entry.object == nil)
        let ref = try #require(entry.privateRevision)
        let control = CloudFiles(home: lab.home)
        let delta = try control.privateRevision(ref)
        let typed = try JSONDecoder().decode(LocalStudyRevision.self, from: delta)
        #expect(Set(typed.entries.keys) == [lesson.id])
        #expect(typed.entries[lesson.id] == edited)
        #expect(!String(decoding: delta, as: UTF8.self).contains("reserved-local-note"))
        let onDisk = try #require(try FileTree.value("personal.json", root: lab.home))
        let store = DiskVaultObjects(home: lab.home, namespace: binding.id)
        #expect(try !store.has(.init(oid: GitBlobHash.oid(onDisk), size: Int64(onDisk.count))))
        _ = try await lab.store.clearVerifiedCache()
        #expect(try control.privateRevision(ref) == delta)
        try await lab.coordinator.synchronize()
        #expect(throws: ContentError.self) { try control.privateRevision(ref) }
        let published = await hub.visible()
        #expect(!published.values.contains(onDisk))
        for key in ["imports", "recent", "trash", "sources", "private/", "viewport", "file://", "authorization"] {
            #expect(!published.values.contains { $0.range(of: Data("\"\(key)\"".utf8)) != nil })
        }
    }

    @Test func scrollingOrPanningDoesNotCreateACloudWrite() async throws {
        let hub = MemoryRemote(), a = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await a.seed()
        let note = UUID()
        let old = try boardSnapshot("first", id: note, pan: -10)
        _ = try await a.store.saveBoard(lesson.id, expected: nil, value: old)
        try await a.connect()
        let previous = await hub.accepted
        let moved = try boardSnapshot("first", id: note, pan: 95)
        _ = try await a.store.saveBoard(lesson.id, expected: old, value: moved)
        _ = try await a.store.remember(.init(lesson: lesson.id, block: lesson.blocks[0].id, fraction: 0.6))
        #expect(try await a.store.cloudSummary().pending.isEmpty)
        try await a.coordinator.synchronize()
        #expect(await hub.accepted == previous)
        #expect(try await a.store.scan().personal.boards[lesson.id] == moved)
        let other = try Lab(hub)
        try await other.connect()
        let theirs = try #require(try await other.store.scan().personal.boards[lesson.id])
        let right = try boardSnapshot("right", id: note, pan: 110)
        let left = try boardSnapshot("left", id: note, pan: 98)
        _ = try await other.store.saveBoard(lesson.id, expected: theirs, value: right)
        _ = try await a.store.saveBoard(lesson.id, expected: moved, value: left)
        try await other.coordinator.synchronize()
        let conflict = try #require(try await a.coordinator.synchronize().conflicts.first)
        try await a.store.chooseConflict(conflict, choice: .both)
        let result = try await a.reopen().synchronize()
        #expect(result.conflicts.isEmpty)
        let restored = try await a.store.scan().personal
        let visible = try #require(restored.boards[lesson.id])
        let retained = try #require(restored.boardCopies.first)
        let contents = [visible, retained.data].map { String(decoding: $0, as: UTF8.self) }
        #expect(contents.contains(where: { $0.contains("left") }))
        #expect(contents.contains(where: { $0.contains("right") }))
        #expect(try VaultWire.fields(visible)["viewport"] == VaultWire.fields(left)["viewport"])
    }

    @Test func accumulatedPrivateStateRespectsPerDeviceOptIn() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await a.seed()
        let option = SyncOptions(personal: .init(reading: true))
        let first = ReadingPosition(
            lesson: lesson.id, module: lesson.modules.first?.id,
            block: lesson.blocks.first?.id, fraction: 0.42)
        _ = try await a.store.remember(first)
        try await a.connect(options: option)
        try await b.connect(options: option)
        let next = ReadingPosition(
            lesson: lesson.id, module: lesson.modules.first?.id,
            block: lesson.blocks.first?.id, fraction: 0.92)
        _ = try await b.store.remember(next)
        try await b.coordinator.synchronize()
        try await a.coordinator.synchronize()
        #expect(try await a.store.scan().personal.last == first)
        #expect(try await b.store.scan().personal.last == next)
        #expect(try await a.store.cloudReadingPositions().values.first?[lesson.id] == next)
        #expect(try await b.store.cloudReadingPositions().values.first?[lesson.id] == first)
    }

    @Test func localAttachmentIDExistsAtSaveAndSurvivesTrashAndRestore() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect(options: .init(gitThreshold: 1024))
        let source = lab.home.deletingLastPathComponent().appendingPathComponent("handout.txt")
        let data = Data(repeating: 66, count: (4 << 20) + 12)
        try data.write(to: source)
        let added = try await lab.store.attach([source], lesson: lesson.id)
        let pending = try await lab.store.cloudSummary()
        let id = try #require(pending.assets.first?.id)
        let path = try #require(added.catalog.lessons.first?.attachments.first)
        #expect(pending.assets.first?.availability == .locallyModified)
        #expect(pending.pending.flatMap(\.entries).contains { $0.entities == [id] })
        #expect(try await lab.store.clearVerifiedCache() == 0)
        #expect(try await lab.reopen().synchronize().assets.first?.id == id)
        let usage = try #require(try await lab.store.syncStorage())
        #expect(usage.gitObjects > 0)
        _ = try await lab.store.clearVerifiedCache()
        #expect(try GitBlobHash.sha256(file: lab.root.appendingPathComponent(path)) == Digest.of(data))
        #expect(try GitBlobHash.sha256(file: source) == Digest.of(data))
        let trash = try await lab.store.trash([lesson.id])
        try await lab.coordinator.synchronize()
        let token = try #require(trash.personal.trash.first?.id)
        _ = try await lab.store.recoverTrash(token)
        let restored = try await lab.reopen().synchronize()
        #expect(restored.assets.first?.id == id)
        #expect(try GitBlobHash.sha256(file: lab.root.appendingPathComponent(path)) == Digest.of(data))
    }

    @Test func pendingChangesStaleHistoryPreviewAndCAS() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let item = try await lab.seed()
        try await lab.connect()
        let before = await hub.current
        try await lab.edit(item, "published")
        try await lab.coordinator.synchronize()
        let past = try await lab.coordinator.previewHistory(before)
        let target = try #require(past.versions.first(where: { $0.id == item.id }))
        #expect(target.changed)
        _ = try await lab.coordinator.compareHistory(past, version: target)
        try await lab.edit(lab.current(), "after preview")
        await #expect(throws: SyncIssue.stalePreview) { try await lab.coordinator.restore(past, version: target) }
        #expect(try await lab.current().blocks[0].text == "after preview")
        #expect(try await !lab.store.cloudSummary().pendingOperation)
        #expect(await hub.accepted == 2)
    }

    @Test func logicalRenameChangeAfterEvictionAndCacheBudget() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try FileTree.read(SyncFixtures.vault))
        try await lab.connect()
        let status = try await lab.store.cloudSummary()
        let asset = try #require(status.assets.first)
        let old = asset.id
        _ = try await lab.store.renameOriginal(old, to: "新名称.txt")
        let next = try await lab.coordinator.synchronize()
        #expect(next.assets.first?.id == old)
        let newName = try #require(next.assets.first?.path)
        #expect(newName.hasSuffix("新名称.txt"))
        var options = try #require(status.binding?.options)
        options.cacheLimit = 4
        try await lab.store.updateSyncOptions(options)
        await #expect(throws: CloudTransportError.disk) { try await lab.coordinator.hydrate(old) }
        #expect(try await lab.store.cloudSummary().assets.first?.availability == .remoteOnly)
        options.cacheLimit = 4096
        try await lab.store.updateSyncOptions(options)
        let file = try await lab.coordinator.hydrate(old)
        let expected = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        await #expect(throws: SyncIssue.missing(newName)) { try await lab.store.queueStableExternalChanges() }
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        #expect(await hub.visible()["content/" + newName] == expected)
        let restored = try await lab.coordinator.hydrate(old)
        #expect(try Data(contentsOf: restored) == expected)
    }
}
