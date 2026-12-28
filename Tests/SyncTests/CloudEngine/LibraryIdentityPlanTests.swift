import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct LibraryIdentityPlanTests {
    private func substitute(_ url: URL) throws {
        let previous = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: url, to: previous)
        try FileManager.default.copyItem(at: previous, to: url)
    }

    @Test(arguments: [true, false])
    func sameNamedReplacementOfEitherDirectoryCannotReceiveAReviewedInitialImport(_ replaceHome: Bool) async throws
    {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let local = try await lab.store.check(files: ["文本.txt": Data("本机资料".utf8)])
        let remote = try await lab.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        let reads = await hub.authorizations
        try substitute(replaceHome ? lab.home : lab.root)
        await #expect(throws: ContentError.self) { try await lab.store.apply(local) }
        await #expect(throws: SyncIssue.stalePreview) { try await lab.reopen().connect(remote) }
        #expect(await hub.authorizations == reads)
        #expect(try await lab.store.scan().catalog.lessons.isEmpty)
        #expect(try await lab.store.cloudSummary().binding == nil)
        let reviewed = try await lab.store.check(files: ["当前资料.txt": Data("重新预览".utf8)])
        _ = try await lab.reopen().library.apply(reviewed)
        #expect(try await lab.store.scan().catalog.lessons.count == 1)
    }

    @Test func replacementOfPrivateHistoryWithAnExactCopyStillRequiresANewDecision() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        let lesson = try await lab.seed()
        let backup = lab.home.deletingLastPathComponent().appendingPathComponent("私人备份")
        try await lab.store.export(to: backup, includePersonal: true)
        try await lab.edit(lesson, "变更后的版本")
        let point = try #require(try await lab.store.history().first)
        let restore = try await lab.store.previewRestore(from: backup)
        let undo = try await lab.store.previewUndo(point)
        try substitute(lab.home)
        await #expect(throws: ContentError.self) { try await lab.store.restore(restore) }
        await #expect(throws: ContentError.self) { try await lab.store.undo(undo) }
        #expect(try await lab.current().blocks[0].text == "变更后的版本")
        let reviewed = try await lab.reopen().library.previewUndo(point)
        #expect(try await lab.store.undo(reviewed).catalog.lessons.first?.blocks[0].text == lesson.blocks[0].text)
    }

    @Test func directoryHintsAndReopeningCannotInvalidateAReviewedIdenticalDirectory() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        let lesson = try await lab.seed()
        let backup = lab.home.deletingLastPathComponent().appendingPathComponent("存档")
        try await lab.store.export(to: backup, includePersonal: true)
        try await lab.edit(lesson, "第二份")
        let plan = try await lab.store.previewRestore(from: backup)
        let reopened = Library(
            root: URL(fileURLWithPath: lab.root.path, isDirectory: true),
            home: URL(fileURLWithPath: lab.home.path, isDirectory: true))
        let restored = try await reopened.restore(plan)
        #expect(restored.catalog.lessons.first?.blocks.first?.text == lesson.blocks.first?.text)
    }
}
