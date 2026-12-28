import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct ExternalRevisionTests {
    @Test func queueNeverAcceptsAGenerationThatChangedAgain() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        let doc = lesson.modules[0], block = lesson.blocks[0]
        let file = lab.root.appendingPathComponent(doc.path)
        let first = try doc.replacing(block.id, with: "intermediate")
        let final = try doc.replacing(block.id, with: "complete")
        try Data(first.source.utf8).write(to: file, options: .atomic)
        let generation = try await lab.store.scan().generation
        try Data(final.source.utf8).write(to: file, options: .atomic)
        await #expect(throws: SyncIssue.changed) {
            try await lab.store.queueStableExternalChanges(expectedGeneration: generation)
        }
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        #expect(try await lab.store.queueStableExternalChanges())
        #expect(try await !lab.store.queueStableExternalChanges())
        let pending = try #require(try await lab.store.cloudSummary().pending.first)
        #expect(pending.entries.first?.after == Digest.of(Data(final.source.utf8)))
        #expect(pending.entries.first?.entities.contains(block.id) == true)
        try await lab.reopen().synchronize()
        #expect(await hub.visible()["content/" + doc.path] == Data(final.source.utf8))
    }

    @Test(arguments: [false, true])
    func sizeChangesCannotSilentlyChangeTheStoragePolicy(_ lfs: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        let options = SyncOptions(gitThreshold: 1024)
        try await lab.connect(options: options)
        let location = lab.root.appendingPathComponent(lesson.path + "/附件")
        try FileTree.ensure(location)
        let file = location.appendingPathComponent("增加的原件.txt")
        let original = Data(repeating: 97, count: lfs ? 3587 : 799)
        try original.write(to: file, options: .withoutOverwriting)
        #expect(try await lab.store.queueStableExternalChanges())
        let pending = try await lab.store.cloudSummary()
        let ref = try #require(pending.assets.first)
        let entry = try #require(pending.pending.first?.entries.first)
        #expect(entry.entities == [ref.id])
        #expect(entry.object == ref.blob)
        #expect(ref.attachment.contentHash.hex == Digest.of(original))
        #expect(ref.isLFS == lfs)
        let first = try await lab.reopen().synchronize()
        #expect(first.assets.first?.id == ref.id)
        let newer = Data(repeating: 105, count: lfs ? 704 : (4 << 20) + 8)
        try newer.write(to: file, options: .atomic)
        #expect(try await lab.store.queueStableExternalChanges())
        #expect(try await !lab.store.queueStableExternalChanges())
        let changed = try await lab.store.cloudSummary()
        let item = try #require(changed.assets.first)
        #expect(item.id == ref.id)
        #expect(item.isLFS == lfs)
        #expect(item.attachment.contentHash.hex == Digest.of(newer))
        #expect(item.size == newer.count)
        #expect(changed.pending.first?.entries.first?.object == item.blob)
        #expect(!item.confirmed && !item.canEvict)
        _ = try await lab.store.clearVerifiedCache()
        #expect(try Data(contentsOf: file) == newer)
        let depot = DiskVaultObjects(home: lab.home, namespace: try #require(first.binding?.id))
        if lfs {
            let gitOriginal = VaultBlob(oid: GitBlobHash.oid(newer), size: Int64(newer.count))
            #expect(try !depot.has(gitOriginal))
            #expect(try Data(contentsOf: depot.original(Digest.of(newer))) == newer)
        } else {
            #expect(try depot.read(item.blob) == newer)
        }
        let end = try await lab.reopen().synchronize()
        let body = try #require(await hub.visible()["content/" + item.path])
        if lfs { #expect(try LFSPointer(data: body).oid == Digest.of(newer)) } else { #expect(body == newer) }
        #expect(end.phase == .synced && end.assets.first?.id == ref.id)
        try await lab.store.convertOriginal(ref.id, useLFS: !lfs)
        #expect(try await !lab.store.queueStableExternalChanges())
        let converted = try await lab.coordinator.synchronize()
        #expect(converted.assets.first?.id == ref.id)
        #expect(converted.assets.first?.isLFS == !lfs)
    }

    @Test func samePathEditedWhileSubmittedStillGetsANewDurableRevision() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        let originalSync = try await lab.store.cloudSummary().binding?.lastSync
        let doc = lesson.modules[0]
        let url = lab.root.appendingPathComponent(doc.path)
        try await lab.edit(lesson, "L1")
        let newer = try doc.replacing(doc.blocks[0].id, with: "L2 from another editor")
        await hub.before {
            try Data(newer.source.utf8).write(to: url, options: .atomic)
            #expect(try await lab.store.queueStableExternalChanges())
        }
        let result = try await lab.coordinator.synchronize()
        #expect(result.pending.count == 1)
        #expect(result.pending.first?.kind == .external)
        #expect(result.binding?.lastSync == originalSync)
        #expect(try await lab.current().blocks[0].text == "L2 from another editor")
        #expect(try await lab.reopen().synchronize().pending.isEmpty)
        #expect(await hub.visible()["content/" + doc.path] == Data(newer.source.utf8))
    }
}

extension ExternalRevisionTests {
    @Test func canonicallyEquivalentUnicodeIsStillAnExactDocumentAndNoteEdit() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub), peer = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        let composed = "历史笔记 café", decomposed = "历史笔记 cafe\u{301}"
        #expect(composed == decomposed)
        #expect(Data(composed.utf8) != Data(decomposed.utf8))
        try await lab.edit(lesson, composed)
        var first = ProgressEntry()
        first.note = composed
        _ = try await lab.store.record(lesson.id, expected: .init(), value: first)
        try await lab.connect()
        try await peer.connect()
        let stale = try await lab.current()
        try await lab.edit(stale, decomposed)
        var second = first
        second.note = decomposed
        _ = try await lab.store.record(lesson.id, expected: first, value: second)
        #expect(try await lab.store.cloudSummary().pending.count == 2)
        await #expect(throws: ContentError.self) { try await lab.edit(stale, "不应覆盖") }
        let oldNote = first
        await #expect(throws: ContentError.self) {
            try await lab.store.record(lesson.id, expected: oldNote, value: .init())
        }
        _ = try await lab.reopen().synchronize()
        _ = try await peer.coordinator.synchronize()
        let value = try await peer.store.scan(rebuild: true)
        let body = try #require(value.catalog.lessons.first?.blocks.first?.text)
        #expect(body.utf8.elementsEqual(decomposed.utf8))
        #expect(value.personal.entry(lesson.id).note.utf8.elementsEqual(decomposed.utf8))
        #expect(try await lab.store.scan().personal.entry(lesson.id) == second)
    }
}
