import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct SourceTimeTests {
    @Test func noSyntheticFileDatesOnInitialPullHydrationOrPrivateBackup() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try FileTree.read(SyncFixtures.vault))
        try await a.connect()
        let initial = try await a.store.scan()
        let lesson = try #require(initial.catalog.lessons.first)
        let doc = try #require(lesson.modules.first)
        let asset = try #require(try await a.store.cloudSummary().assets.first)
        #expect(initial.undated == [asset.path, doc.path])
        #expect(initial.fileTimes[doc.path] == nil && initial.fileTimes[asset.path] == nil)
        _ = try await a.coordinator.hydrate(asset.id)
        let downloaded = try await a.store.scan()
        #expect(downloaded.undated == initial.undated)
        #expect(downloaded.onlineAttachments.isEmpty)
        _ = try await a.reopen().synchronize()
        #expect(await hub.accepted == 0)
        #expect(try await a.reopen().library.scan().undated == initial.undated)
        let directory = a.home.deletingLastPathComponent().appendingPathComponent("资料.reviewbackup")
        try await a.store.export(to: directory, includePersonal: true)
        _ = try await b.store.restore(b.store.previewRestore(from: directory))
        let restored = try await b.reopen().library.scan()
        #expect(restored.undated == initial.undated && restored.fileTimes.isEmpty)
        #expect(try await b.store.cloudSummary().binding == nil)
        let renamed = try await a.store.renameOriginal(asset.id, to: "新名字.txt")
        #expect(renamed.undated.contains(doc.path))
        #expect(renamed.undated.count == 2)
        let latest = try await a.coordinator.synchronize()
        #expect(latest.phase == .synced)
        #expect(try await a.store.scan().undated == renamed.undated)
        #expect(await hub.visible().keys.allSatisfy { !$0.hasPrefix("sync/file-times/") })
    }

    @Test(arguments: [false, true])
    func explicitTimeAndResetOnUnplacedFilePropagateWithoutMaterialization(_ attachment: Bool) async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try FileTree.read(SyncFixtures.vault))
        try await a.connect()
        try await b.connect()
        let initial = try await a.store.scan()
        let item = try #require(initial.catalog.lessons.first)
        let path = attachment ? item.attachments[0] : item.modules[0].path
        let chosen = Date(timeIntervalSince1970: 1_700_060_061)
        let after = try await a.store.assignMissingTime(path: path, generation: initial.generation, to: chosen)
        #expect(after.fileTimes[path]?.source == .personal && after.fileTimes[path]?.date == chosen)
        #expect(!after.undated.contains(path))
        await #expect(throws: ContentError.self) {
            try await a.store.assignMissingTime(path: path, generation: initial.generation, to: chosen)
        }
        try await a.coordinator.synchronize()
        try await b.coordinator.synchronize()
        let received = try await b.store.scan()
        let time = try #require(received.fileTimes[path])
        #expect(time.date == chosen && time.source == .personal)
        #expect(received.onlineAttachments == initial.onlineAttachments)
        _ = try await b.store.setEventTime(path: path, expected: time, to: nil)
        try await b.coordinator.synchronize()
        try await a.reopen().synchronize()
        #expect(try await a.store.scan().undated == initial.undated)
        #expect(try await b.store.scan().undated == initial.undated)
        #expect(await hub.visible().keys.allSatisfy { !$0.hasPrefix("sync/file-times/") })
    }

    @Test func actualBodyEditTimeTravelsAndDoesNotInvalidateUndo() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try emptyVault())
        let initial = try await a.seed()
        let doc = initial.modules[0], block = doc.blocks[0]
        let prior = FileMoment(date: Date(timeIntervalSince1970: 1600000025))
        let url = a.root.appendingPathComponent(doc.path)
        try prior.install(on: url)
        try await a.connect()
        try await b.connect()
        let saved = try await a.store.edit(module: doc.id, block: block.id, expected: block.text, text: "真正的新编辑")
        let actual = try Stamp.inspect(url).moment
        #expect(actual != prior)
        _ = try await a.coordinator.synchronize()
        _ = try await b.coordinator.synchronize()
        #expect(try Stamp.inspect(url).moment == actual)
        #expect(try Stamp.inspect(b.root.appendingPathComponent(doc.path)).moment == actual)
        let point = try #require(saved.point)
        let inverse = try await a.store.undo(point)
        #expect(inverse.catalog.lessons.first?.blocks.first?.text == block.text)
        _ = try await a.coordinator.synchronize()
        _ = try await b.coordinator.synchronize()
        #expect(try Stamp.inspect(url).moment == prior)
        #expect(try Stamp.inspect(b.root.appendingPathComponent(doc.path)).moment == prior)
    }

    @Test func oldUndatedSelectionCannotEditAReplacement() async throws {
        let hub = MemoryRemote(), a = try Lab(hub)
        await hub.setup(try FileTree.read(SyncFixtures.vault))
        try await a.connect()
        let snapshot = try await a.store.scan()
        let lesson = try #require(snapshot.catalog.lessons.first)
        let doc = try #require(lesson.modules.first)
        let block = doc.blocks[0]
        let key = "content/" + doc.path
        let changed = try doc.replacing(block.id, with: "另一份原始内容")
        await hub.edit(key, Data(changed.source.utf8))
        try await a.coordinator.synchronize()
        await #expect(throws: ContentError.self) {
            try await a.store.assignMissingTime(path: doc.path, generation: snapshot.generation, to: Date())
        }
        #expect(try await a.store.scan().undated.contains(doc.path))
        #expect(try await a.store.cloudSummary().pending.isEmpty)
    }
}

extension SourceTimeTests {
    @Test func legacyReadOnlyImportPreservesMissingTimeUntilActualLocalEdit() async throws {
        let lab = try Lab(MemoryRemote())
        let web = try GitHubSource(repository: "fixture/lessons")
        let incoming = try FileTree.read(SyncFixtures.vault.appendingPathComponent("content"))
        let plan = try await lab.store.check(
            files: incoming, source: web.key, revision: String(repeating: "a", count: 40))
        let installed = try await lab.store.apply(plan)
        let lesson = try #require(installed.catalog.lessons.first)
        #expect(installed.undated == [lesson.modules[0].path, lesson.attachments[0]])
        #expect(installed.fileTimes.isEmpty)
        #expect(try await lab.store.cloudSummary().binding == nil)
        #expect(try await lab.reopen().library.scan().undated == installed.undated)
        let doc = lesson.modules[0]
        let edit = try await lab.store.edit(
            module: doc.id, block: doc.blocks[0].id,
            expected: doc.blocks[0].text, text: "真实的本机更改")
        #expect(edit.fileTimes[doc.path]?.source == .file)
        #expect(edit.undated == [lesson.attachments[0]])
        let undone = try await lab.store.undo(try #require(edit.point))
        #expect(undone.undated == installed.undated)
        #expect(undone.fileTimes.isEmpty)
    }

    @Test func trashRetainsUnknownDatesAfterRemoteAcknowledgementAndPrivateExport() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try FileTree.read(SyncFixtures.vault))
        try await a.connect()
        let item = try #require(try await a.store.cloudSummary().assets.first)
        _ = try await a.coordinator.hydrate(item.id)
        let initial = try await a.store.scan()
        let deleted = try await a.store.trash([item.lessonID])
        let token = try #require(deleted.personal.trash.first?.id)
        _ = try await a.coordinator.synchronize()
        let location = a.home.deletingLastPathComponent().appendingPathComponent("已移除.reviewbackup")
        try await a.store.export(to: location, includePersonal: true)
        _ = try await b.store.restore(b.store.previewRestore(from: location))
        let imported = try await b.store.recoverTrash(token)
        #expect(imported.undated == initial.undated)
        let restored = try await a.store.recoverTrash(token)
        #expect(restored.undated == initial.undated)
        _ = try await a.coordinator.synchronize()
        #expect(try await a.reopen().library.scan().undated == initial.undated)
        #expect(await hub.visible().keys.allSatisfy { !$0.hasPrefix("sync/file-times/") })
    }
}
