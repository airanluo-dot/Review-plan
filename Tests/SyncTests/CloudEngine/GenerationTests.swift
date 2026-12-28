import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct StableGenerationTests {
    @Test func fastRecheckRequiresExactNamesBytesAndStampsEvenForLargeFiles() async throws {
        let lab = try Lab(MemoryRemote())
        let lesson = try await lab.seed()
        let path = lesson.modules[0].path
        let file = lab.root.appendingPathComponent(path)
        let baseline = try FileTree.list(lab.root, streaming: true)
        #expect(try FileTree.matchesGeneration(lab.root, expected: baseline.stamps))
        let bytes = try Data(contentsOf: file)
        let previous = try Stamp.inspect(file).moment
        try bytes.write(to: file, options: .atomic)
        try previous.install(on: file)
        #expect(try !FileTree.matchesGeneration(lab.root, expected: baseline.stamps))
        let fresh = try FileTree.list(lab.root, streaming: true)
        try FileMoment(date: previous.date.addingTimeInterval(100)).install(on: file)
        #expect(try !FileTree.matchesGeneration(lab.root, expected: fresh.stamps))
        let another = try FileTree.list(lab.root, streaming: true)
        let handout = lab.root.appendingPathComponent(lesson.path + "/附件/新 📝.txt")
        try FileTree.ensure(handout.deletingLastPathComponent())
        try Data(repeating: 65, count: (4 << 20) + 1).write(to: handout)
        #expect(try !FileTree.matchesGeneration(lab.root, expected: another.stamps))
        let stream = try FileTree.list(lab.root, streaming: true)
        #expect(try FileTree.matchesGeneration(lab.root, expected: stream.stamps))
        try FileManager.default.removeItem(at: handout)
        #expect(try !FileTree.matchesGeneration(lab.root, expected: stream.stamps))
        try FileManager.default.createSymbolicLink(at: handout, withDestinationURL: file)
        #expect(throws: ContentError.self) { try FileTree.matchesGeneration(lab.root, expected: stream.stamps) }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func inPlaceRewriteKeepingLengthAndModificationTimeCannotPass() async throws {
        let a = try Lab(MemoryRemote())
        let lesson = try await a.seed()
        try await a.edit(lesson, "one")
        let path = lesson.modules[0].path, url = a.root.appendingPathComponent(lesson.modules[0].path)
        let snapshot = try FileTree.list(a.root, streaming: true)
        let prior = try #require(snapshot.stamps[path])
        let bytes = try Data(contentsOf: url)
        let range = try #require(bytes.range(of: Data("one".utf8), options: .backwards))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(range.lowerBound))
        try handle.write(contentsOf: Data("two".utf8))
        try handle.synchronize()
        try handle.close()
        try prior.moment.install(on: url)
        let now = try Stamp.inspect(url)
        #expect(now.size == prior.size && now.inode == prior.inode && now.moment == prior.moment)
        #expect(try !FileTree.matchesGeneration(a.root, expected: snapshot.stamps))
    }

    @Test func unchangedHeadCannotMaskUnannouncedExternalChangesOrMissingFiles() async throws {
        let hub = MemoryRemote(), a = try Lab(hub)
        await hub.setup(try emptyVault())
        let item = try await a.seed()
        try await a.connect()
        let binding = try #require(try await a.store.cloudSummary().binding)
        let service = a.coordinator
        let exact = try await a.store.capture(binding)
        let loader = service.reader(binding)
        let fixed = try await loader.read(.init(oid: try #require(binding.confirmedCommit)), binding: binding)
        #expect(try exact.matchesConfirmed(fixed))
        let before = await hub.accepted
        let doc = item.modules[0]
        let url = a.root.appendingPathComponent(doc.path)
        let edited = try doc.replacing(doc.blocks[0].id, with: "未触发文件监听的外部更改")
        try Data(edited.source.utf8).write(to: url, options: .atomic)
        let dirty = try await a.store.capture(binding)
        #expect(try !dirty.matchesConfirmed(fixed))
        #expect(throws: SyncIssue.changed) {
            try service.confirmUnchanged(exact, remote: fixed, repository: binding.repository)
        }
        let complete = try await service.synchronize()
        #expect(complete.phase == .synced)
        #expect(await hub.accepted == before + 1)
        #expect(await hub.visible()["content/" + doc.path] == Data(edited.source.utf8))
        try FileManager.default.removeItem(at: url)
        await #expect(throws: SyncIssue.missing("content/" + doc.path)) { try await service.synchronize() }
        #expect(await hub.accepted == before + 1)
        #expect(try await a.store.cloudSummary().binding?.confirmedCommit == complete.binding?.confirmedCommit)
    }

    @Test func corruptConfirmedSnapshotIsNotAcknowledgedEvenWith304() async throws {
        let hub = MemoryRemote(), a = try Lab(hub)
        await hub.setup(try emptyVault())
        try await a.seed()
        try await a.connect()
        let service = a.coordinator
        _ = try await service.synchronize()
        let previous = try #require(try await a.store.cloudSummary().binding)
        let checkpoint = try #require(try service.files.checkpoint(previous))
        #expect(checkpoint.etag != nil)
        let depot = DiskVaultObjects(home: a.home, namespace: previous.id)
        let root = try depot.url(checkpoint.confirmed)
        let saved = try Data(contentsOf: root)
        var altered = saved
        altered[0] ^= 1
        try altered.write(to: root, options: .atomic)
        await #expect(throws: CloudTransportError.invalidObject) { try await service.synchronize() }
        #expect(try service.files.binding()?.lastSync == previous.lastSync)
        #expect(await hub.accepted == 1)
        try saved.write(to: root, options: .atomic)
        #expect(try await service.synchronize().phase == .synced)
    }
}
