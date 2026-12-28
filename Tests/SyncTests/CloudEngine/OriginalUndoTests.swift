import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct OriginalUndoTests {
    private func sample(_ local: Bool) async throws -> (Lab, CloudAsset, Data) {
        let hub = MemoryRemote(), a = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await a.seed()
        let file = a.home.deletingLastPathComponent().appendingPathComponent("练习材料.txt")
        let bytes = Data(String(repeating: "练习", count: 499).utf8)
        try bytes.write(to: file)
        _ = try await a.store.attach([file], lesson: lesson.id)
        try await a.connect()
        let target = local ? a : try Lab(hub)
        if !local { try await target.connect() }
        let row = try #require(try await target.store.cloudSummary().assets.first)
        return (target, row, bytes)
    }

    @Test(arguments: [false, true], [false, true])
    func renameInverseNeverChangesAttachmentIdentity(_ local: Bool, _ publishBeforeUndo: Bool) async throws {
        let (lab, row, original) = try await sample(local)
        let prior = try await lab.current()
        let action = try await lab.store.renameOriginal(row.id, to: "修订练习.txt")
        let renamed = try #require(action.point)
        if publishBeforeUndo { _ = try await lab.coordinator.synchronize() }
        let restored = try await lab.store.undo(renamed)
        #expect(restored.catalog.lessons.first?.modules == prior.modules)
        let result = try await lab.coordinator.synchronize()
        #expect(result.assets.count == 1)
        #expect(result.assets.first?.id == row.id)
        #expect(result.assets.first?.path == row.path)
        #expect(result.assets.first?.isLocal == local)
        #expect(await lab.hub.visible()["content/" + row.path] == original)
        let reference = try #require(restored.point)
        let redo = try await lab.store.undo(reference)
        #expect(redo.catalog.lessons.first?.attachments.first?.hasSuffix("修订练习.txt") == true)
        let final = try await lab.reopen().synchronize()
        #expect(final.assets.first?.id == row.id)
    }

    @Test(arguments: [false, true])
    func removalUndoAfterServerConfirmationRestoresIDAndLink(_ local: Bool) async throws {
        let (lab, row, original) = try await sample(local)
        let prior = try await lab.current()
        let action = try await lab.store.deleteOriginal(row.id)
        let removal = try #require(action.point)
        _ = try await lab.coordinator.synchronize()
        let undo = try await lab.store.undo(removal)
        #expect(undo.catalog.lessons.first?.modules == prior.modules)
        let status = try await lab.reopen().synchronize()
        #expect(status.pending.isEmpty && status.conflicts.isEmpty)
        let item = try #require(status.assets.first)
        #expect(item.id == row.id)
        #expect(await lab.hub.visible()["content/" + row.path] == original)
        #expect(try await lab.store.scan().personal.trash.isEmpty)
        if !item.isLocal {
            let fetched = try await lab.coordinator.hydrate(item.id)
            #expect(try Data(contentsOf: fetched) == original)
        }
    }

    @Test func fileAcquiredAfterLogicalRenameFollowsItsIdentityOnUndo() async throws {
        let (lab, row, original) = try await sample(false)
        let change = try await lab.store.renameOriginal(row.id, to: "第二周.txt")
        let point = try #require(change.point)
        _ = try await lab.coordinator.synchronize()
        let output = try await lab.coordinator.hydrate(row.id)
        #expect(try Data(contentsOf: output) == original)
        _ = try await lab.store.undo(point)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try Data(contentsOf: lab.root.appendingPathComponent(row.path)) == original)
        #expect(try await lab.reopen().synchronize().assets.first?.id == row.id)
    }
}
