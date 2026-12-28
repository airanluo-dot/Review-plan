import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct LocalOriginalTests {
    private func localPair() async throws -> (Lab, URL, Data, Lesson) {
        let lab = try Lab(MemoryRemote())
        let item = try await lab.seed()
        let url = lab.home.deletingLastPathComponent().appendingPathComponent("课堂记录 (A).txt")
        let data = Data(repeating: 79, count: (4 << 20) + 127)
        try data.write(to: url)
        let snapshot = try await lab.store.attach([url], lesson: item.id)
        return (lab, url, data, try #require(snapshot.catalog.lessons.first))
    }

    @Test func localManagementNeedsNoNetworkAndFirstConnectionAppliesChosenThreshold() async throws {
        let (lab, url, data, lesson) = try await localPair()
        let initial = try await lab.store.history()
        let row = try #require(try await lab.store.localOriginals().first)
        #expect(row.isLocal && !row.cacheCopy && !row.canEvict)
        #expect(try await lab.reopen().library.localOriginals().first?.id == row.id)
        #expect(try await lab.store.history() == initial)
        let renamed = try await lab.store.renameOriginal(row.id, to: "独立资料 (乙).txt")
        let next = try #require(try await lab.store.localOriginals().first)
        #expect(next.id == row.id)
        #expect(renamed.catalog.lessons.first?.attachments.first?.hasSuffix("独立资料 (乙).txt") == true)
        _ = try await lab.store.undo(try #require(renamed.point))
        #expect(try await lab.store.localOriginals().first?.path == row.path)
        let removed = try await lab.store.deleteOriginal(row.id)
        let record = try #require(removed.personal.trash.first)
        #expect(!record.needsOriginal && record.kind == .attachment)
        #expect(try await lab.store.localOriginals().isEmpty)
        let restored = try await lab.store.recoverTrash(record.id)
        #expect(restored.catalog.lessons.first?.modules == lesson.modules)
        #expect(try await lab.store.localOriginals().first?.id == row.id)
        #expect(try Data(contentsOf: url) == data)
        #expect(try await lab.store.cloudSummary().binding == nil)
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        #expect(await lab.hub.authorizations == 0)
        #expect(await lab.hub.requests.isEmpty)
        await lab.hub.setup(try emptyVault())
        try await lab.connect(options: .init(gitThreshold: 1024))
        let sent = try #require(try await lab.store.cloudSummary().assets.first)
        #expect(sent.id == row.id && sent.isLFS && sent.confirmed)
        #expect(await lab.hub.lfsUploads == 1)
    }

    @Test func independentExportPreservesSourceAndCannotOverwriteAnyExistingCopy() async throws {
        let (lab, url, data, _) = try await localPair()
        let item = try #require(try await lab.store.localOriginals().first)
        let destination = lab.home.deletingLastPathComponent().appendingPathComponent("明确选择")
        try FileTree.ensure(destination)
        let clone = try await lab.store.exportOriginal(item, to: destination)
        let original = lab.root.appendingPathComponent(item.path)
        #expect(try Data(contentsOf: clone) == data)
        #expect(try Stamp.inspect(clone).inode != Stamp.inspect(original).inode)
        #expect(try Stamp.inspect(clone).moment == Stamp.inspect(original).moment)
        let independent = Data("已有副本修改".utf8)
        try independent.write(to: clone, options: .atomic)
        await #expect(throws: ContentError.self) { try await lab.store.exportOriginal(item, to: destination) }
        await #expect(throws: ContentError.self) { try await lab.store.exportOriginal(item, to: lab.root) }
        await #expect(throws: ContentError.self) { try await lab.store.exportOriginal(item, to: lab.home) }
        let other = try Lab(MemoryRemote())
        await #expect(throws: ContentError.self) {
            try await lab.store.exportOriginal(item, to: other.root, excluding: [other.root])
        }
        #expect(try Data(contentsOf: url) == data)
        #expect(try Data(contentsOf: original) == data)
        #expect(try Data(contentsOf: clone) == independent)
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        #expect(await lab.hub.authorizations == 0)
    }

    @Test func selectionCannotSilentlyFollowNewBytesOrAMovedFile() async throws {
        let (lab, _, _, _) = try await localPair()
        let row = try #require(try await lab.store.localOriginals().first)
        let output = lab.home.deletingLastPathComponent().appendingPathComponent("导出")
        try FileTree.ensure(output)
        let existing = lab.root.appendingPathComponent(row.path)
        try Data("另一个编辑器已经保存".utf8).write(to: existing, options: .atomic)
        await #expect(throws: CloudTransportError.invalidObject) {
            try await lab.store.exportOriginal(row, to: output)
        }
        let new = try #require(try await lab.store.localOriginals().first)
        #expect(new.blob != row.blob)
        await #expect(throws: SyncIssue.stalePreview) { try await lab.store.exportOriginal(row, to: output) }
        _ = try await lab.store.renameOriginal(new.id, to: "更名.txt")
        await #expect(throws: SyncIssue.stalePreview) { try await lab.store.exportOriginal(new, to: output) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
    }
}
