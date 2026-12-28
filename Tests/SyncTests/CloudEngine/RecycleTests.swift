import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct RecycleTests {
    private func library(lfs: Bool = false, size: Int = 4097) async throws -> (
        MemoryRemote, Lab, Lesson, CloudAsset, Data
    ) {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.edit(lesson, "不要丢掉我的课堂笔记")
        let original = lab.home.deletingLastPathComponent().appendingPathComponent("课堂资料.txt")
        let bytes = Data(repeating: 55, count: size)
        try bytes.write(to: original)
        _ = try await lab.store.attach([original], lesson: lesson.id)
        var privateEntry = ProgressEntry()
        privateEntry.note = "原来的私人备注"
        _ = try await lab.store.record(lesson.blocks[0].id, expected: .init(), value: privateEntry)
        try await lab.connect(options: .init(gitThreshold: lfs ? 1024 : 16 << 20))
        let current = try await lab.current()
        let asset = try #require(try await lab.store.cloudSummary().assets.first)
        return (hub, lab, current, asset, bytes)
    }

    @Test(arguments: [TrashKind.course, .unit, .lesson, .module])
    func nestedTombstonesRestoreExactIDsAcrossTwoDisks(_ role: TrashKind) async throws {
        let (hub, lab, lesson, asset, bytes) = try await library()
        let peer = try Lab(hub)
        try await peer.connect()
        let original = try await lab.store.scan()
        let doc = try #require(lesson.modules.first { $0.header.kind != "attachment" })
        let id: UUID
        switch role {
        case .course: id = lesson.course.id
        case .unit: id = lesson.unit.id
        case .lesson: id = lesson.id
        case .module: id = doc.id
        case .attachment: throw SyncIssue.changed
        }
        let before = try await lab.store.cloudSummary().binding?.confirmedCommit
        let archived = try await lab.store.trash([id])
        let entry = try #require(archived.personal.trash.first)
        #expect(entry.kind == role && entry.subject == id && !entry.needsOriginal)
        #expect(archived.catalog.identities[id] == nil)
        #expect(archived.personal.entry(doc.blocks[0].id).note == "原来的私人备注")
        let saved = try await lab.reopen().synchronize()
        #expect(saved.binding?.confirmedCommit != before)
        let removed = await hub.visible()
        let tombstones = removed.keys.filter { $0.hasPrefix("sync/tombstones/") }
        #expect(tombstones.contains { $0.contains("/\(role.rawValue)/\(id.uuidString.lowercased())/") })
        #expect(!removed.keys.contains { $0.contains("private/trash/") })
        _ = try await peer.coordinator.synchronize()
        #expect(try await peer.store.scan().catalog.identities[id] == nil)
        let local = try await lab.store.recoverTrash(entry.id)
        #expect(local.personal.trash.isEmpty)
        #expect(local.catalog.identities == original.catalog.identities)
        #expect(local.personal.entry(doc.blocks[0].id).note == "原来的私人备注")
        let visible = try await lab.reopen().synchronize()
        #expect(visible.phase == .synced)
        #expect(visible.assets.first?.id == asset.id)
        #expect(try Data(contentsOf: lab.root.appendingPathComponent(asset.path)) == bytes)
        let branch = await hub.visible()
        #expect(branch.keys.filter { $0.hasPrefix("sync/restores/") }.count == tombstones.count)
        #expect(tombstones.allSatisfy { branch[$0] == removed[$0] })
        try await peer.coordinator.synchronize()
        let value = try await peer.store.scan()
        #expect(value.catalog.identities == original.catalog.identities)
        #expect(value.personal.entry(doc.blocks[0].id).note == "原来的私人备注")
        #expect(try await peer.store.cloudSummary().assets.first?.id == asset.id)
    }

    @Test(arguments: [false, true])
    func unhydratedDeletionHasRecoverableOriginalAndNoFalseBackup(_ lfs: Bool) async throws {
        let (hub, _, _, item, original) = try await library(lfs: lfs)
        let a = try Lab(hub)
        try await a.connect(options: .init(gitThreshold: lfs ? 1024 : 16 << 20))
        let prior = try await a.current()
        let target = a.root.appendingPathComponent(item.path)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        let offline = try await a.store.deleteOriginal(item.id)
        let trash = try #require(offline.personal.trash.first)
        #expect(trash.kind == .attachment && trash.subject == item.id)
        #expect(trash.hasReferences && trash.needsOriginal)
        #expect(offline.catalog.lessons.first?.attachments.isEmpty == true)
        let removed = try await a.reopen().synchronize()
        #expect(removed.assets.isEmpty)
        #expect(await hub.visible()["content/" + item.path] == nil)
        let complete = a.home.deletingLastPathComponent().appendingPathComponent("私人.reviewbackup")
        let published = await hub.accepted
        await #expect(throws: SyncIssue.waitingForDownload([item.path])) {
            try await a.store.export(to: complete, includePersonal: true)
        }
        #expect(!FileManager.default.fileExists(atPath: complete.path))
        let content = a.home.deletingLastPathComponent().appendingPathComponent("公开")
        try await a.store.export(to: content, includePersonal: false)
        #expect(try !FileTree.read(content).values.contains(original))
        await hub.connectivity(false)
        await #expect(throws: CloudTransportError.offline) {
            try await a.coordinator.materializeTrash([trash.id])
        }
        #expect(try await a.store.scan().personal.trash.first?.needsOriginal == true)
        await hub.connectivity(true)
        try await a.reopen().materializeTrash([trash.id])
        let fulfilled = try await a.store.scan()
        #expect(!fulfilled.personal.trash.isEmpty && fulfilled.personal.pendingTrashDownloads.isEmpty)
        #expect(try await a.store.cloudSummary().pending.isEmpty)
        #expect(await hub.accepted == published)
        try await a.store.export(to: complete, includePersonal: true)
        let fresh = try Lab(MemoryRemote())
        let checked = try await fresh.store.previewRestore(from: complete)
        _ = try await fresh.store.restore(checked)
        let recovered = try await fresh.store.recoverTrash(trash.id)
        #expect(recovered.catalog.lessons.first?.modules == prior.modules)
        #expect(try Data(contentsOf: fresh.root.appendingPathComponent(item.path)) == original)
        let next = try await a.store.recoverTrash(trash.id)
        #expect(next.catalog.lessons.first?.modules == prior.modules)
        let live = try await a.coordinator.synchronize()
        #expect(live.assets.first?.id == item.id)
        #expect(live.assets.first?.isLFS == lfs)
        #expect(live.pending.isEmpty && live.conflicts.isEmpty)
        #expect(await hub.accepted == published + 1)
        #expect(try Data(contentsOf: target) == original)
    }

    @Test func neverOverwriteAnotherEditWhenRestoringAttachmentLinks() async throws {
        let (hub, lab, _, asset, bytes) = try await library()
        let target = lab.root.appendingPathComponent(asset.path)
        let removal = try await lab.store.deleteOriginal(asset.id)
        let entry = try #require(removal.personal.trash.first)
        let doc = try #require(removal.catalog.lessons.first?.modules.first { $0.header.kind == "attachment" })
        let label = doc.blocks[0]
        _ = try await lab.store.edit(module: doc.id, block: label.id, expected: label.text, text: "更新的正文")
        _ = try await lab.coordinator.synchronize()
        await #expect(throws: ContentError.self) { try await lab.store.recoverTrash(entry.id) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(try await lab.store.scan().personal.trash.count == 1)
        let result = try await lab.store.recoverTrash(entry.id, restoreReferences: false)
        #expect(result.catalog.lessons.first?.modules.first { $0.id == doc.id }?.blocks.first?.text == "更新的正文")
        #expect(try Data(contentsOf: target) == bytes)
        let status = try await lab.coordinator.synchronize()
        #expect(status.assets.first?.id == asset.id)
        #expect(await hub.accepted == 3)
    }

    @Test func streamedCourseRestorationUsesParentIDAndProtectsTheActiveReader() async throws {
        let (_, lab, lesson, item, bytes) = try await library(lfs: true, size: (4 << 20) + 357)
        var lease = try await lab.store.leaseOriginal(path: item.path)
        #expect(lease != nil)
        await #expect(throws: SyncIssue.protected) { try await lab.store.trash([lesson.unit.id]) }
        await #expect(throws: SyncIssue.protected) { try await lab.store.deleteOriginal(item.id) }
        withExtendedLifetime(lease) {}
        lease = nil
        let move = try await lab.store.trash([lesson.unit.id])
        let archive = try #require(move.personal.trash.first)
        #expect(archive.kind == .unit)
        let backup = lab.home.deletingLastPathComponent().appendingPathComponent("原件.reviewbackup")
        try await lab.store.export(to: backup, includePersonal: true)
        _ = try await lab.store.rename([lesson.course.id], to: "改名后的课程")
        let restored = try await lab.store.recoverTrash(archive.id)
        let path = try #require(restored.catalog.lessons.first?.attachments.first)
        #expect(path.hasPrefix("改名后的课程/"))
        #expect(try Data(contentsOf: lab.root.appendingPathComponent(path)) == bytes)
        #expect(try await lab.store.cloudSummary().assets.first?.id == item.id)
        let fresh = try Lab(MemoryRemote())
        _ = try await fresh.store.restore(fresh.store.previewRestore(from: backup))
        let result = try await fresh.store.recoverTrash(archive.id)
        #expect(result.catalog.lessons.first?.id == lesson.id)
        #expect(try Data(contentsOf: fresh.root.appendingPathComponent(item.path)) == bytes)
    }
}
