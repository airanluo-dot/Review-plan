import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct ModuleTransferTests {
    private struct Materials {
        let receiver: Lab
        let sender: Lab
        let origin: Lesson
        let target: Lesson
        let doc: StudyModule
        let asset: CloudAsset
        let data: Data
    }

    private func setup(lfs: Bool, shared: Bool = false, large: Bool = false) async throws -> Materials {
        let hub = MemoryRemote(), lab = try Lab(hub), b = try Lab(hub)
        await hub.setup(try emptyVault())
        let origin = try await lab.seed("物理"), target = try await lab.seed("数学")
        let parent = lab.home.deletingLastPathComponent()
        let source = parent.appendingPathComponent("课堂 (一).txt")
        let bytes = Data(repeating: 68, count: large ? (4 << 20) + 463 : 4103)
        try bytes.write(to: source)
        _ = try await lab.store.attach([source], lesson: origin.id)
        try Data("不应覆盖".utf8).write(to: source, options: .atomic)
        let current = try await lab.store.attach([source], lesson: target.id)
        let lesson = try #require(current.catalog.lessons.first { $0.id == origin.id })
        let doc = try #require(lesson.modules.first { $0.header.kind == "attachment" })
        if shared {
            let normal = try #require(lesson.modules.first { $0.id != doc.id })
            _ = try await lab.store.edit(
                module: normal.id, block: normal.blocks[0].id,
                expected: normal.blocks[0].text, text: "也引用 [材料](附件/课堂 %28一%29.txt)")
        }
        var privateNote = ProgressEntry()
        privateNote.note = "只跟随原编号"
        _ = try await lab.store.record(doc.blocks[0].id, expected: .init(), value: privateNote)
        let options = SyncOptions(gitThreshold: lfs ? 1024 : 16 << 20)
        try await lab.connect(options: options)
        try await b.connect(options: options)
        let asset = try #require(
            try await lab.store.cloudSummary().assets.first(where: { $0.lessonID == origin.id }))
        return .init(receiver: b, sender: lab, origin: lesson, target: target, doc: doc, asset: asset, data: bytes)
    }

    @Test(arguments: [false, true], [false, true])
    func moduleMoveRetainsPrivateRecordsAndNeverReplacesSameNamedFiles(_ lfs: Bool, _ shared: Bool) async throws {
        let sample = try await setup(lfs: lfs, shared: shared)
        let writer = sample.sender, peer = sample.receiver
        let originalID = sample.asset.id, docID = sample.doc.id
        let plan = try await writer.store.planModuleTransfer(docID, to: sample.target.id, duplicating: false)
        let resource = try #require(plan.originals.first)
        #expect(resource.keepingSource == shared)
        #expect(resource.to.hasSuffix("课堂 (一) 2.txt"))
        #expect(plan.downloads.isEmpty)
        let before = try await writer.store.scan()
        let time = try #require(before.fileTimes[sample.asset.path])
        let custom = Date(timeIntervalSince1970: 1_760_001_400)
        _ = try await writer.store.setEventTime(path: sample.asset.path, expected: time, to: custom)
        _ = try await writer.coordinator.synchronize()
        _ = try await peer.coordinator.synchronize()
        let moved = try await writer.store.transferModule(plan)
        let document = try #require(
            moved.catalog.lessons.first { $0.id == sample.target.id }?.modules.first { $0.id == docID })
        #expect(document.blocks.map(\.id) == sample.doc.blocks.map(\.id))
        #expect(document.blocks.first?.attachments == [resource.to])
        #expect(moved.personal.entry(document.blocks[0].id).note == "只跟随原编号")
        #expect(try Data(contentsOf: writer.root.appendingPathComponent(resource.to)) == sample.data)
        let occupied = sample.target.path + "/附件/课堂 (一).txt"
        #expect(try Data(contentsOf: writer.root.appendingPathComponent(occupied)) == Data("不应覆盖".utf8))
        let live = try await writer.reopen().synchronize()
        #expect(live.phase == .synced)
        let asset = try #require(live.assets.first { $0.path == resource.to })
        #expect((asset.id != originalID) == shared)
        #expect(live.assets.count == (shared ? 3 : 2))
        #expect((moved.fileTimes[resource.to]?.source == .personal) == !shared)
        let received = try await peer.reopen().synchronize()
        let remote = try #require(received.assets.first { $0.id == asset.id })
        #expect(remote.path == resource.to && remote.lessonID == sample.target.id)
        #expect(remote.availability == .remoteOnly)
        let updated = try await peer.store.scan()
        #expect(updated.personal.entry(document.blocks[0].id).note == "只跟随原编号")
        if shared {
            #expect(updated.fileTimes[sample.asset.path]?.date == custom)
            #expect(updated.fileTimes[resource.to]?.source != .personal)
        } else {
            #expect(updated.fileTimes[resource.to]?.date == custom)
        }
        let file = try await peer.coordinator.hydrate(remote.id)
        #expect(try Data(contentsOf: file) == sample.data)
        let restored = try await writer.store.undo(try #require(moved.point))
        #expect(restored.catalog.identities[docID] == sample.doc.path)
        let again = try await writer.coordinator.synchronize()
        #expect(again.assets.first(where: { $0.path == sample.asset.path })?.id == originalID)
    }

    @Test func copyUsesIndependentIDsProtectsReferencesAndChecksTheReviewedSelection() async throws {
        let sample = try await setup(lfs: true, large: true)
        let lab = sample.receiver
        let plan = try await lab.store.planModuleTransfer(sample.doc.id, to: sample.origin.id, duplicating: true)
        #expect(plan.downloads == [sample.asset.path])
        await #expect(throws: SyncIssue.waitingForDownload(plan.downloads)) {
            try await lab.store.transferModule(plan)
        }
        _ = try await lab.coordinator.hydrate(sample.asset.id)
        let contents = try await lab.store.transferModule(plan)
        let copy = try #require(contents.catalog.lessons.flatMap(\.modules).first { $0.path == plan.destination })
        #expect(copy.id != sample.doc.id && copy.blocks[0].id != sample.doc.blocks[0].id)
        #expect(contents.personal.entry(copy.blocks[0].id) == .init())
        #expect(contents.personal.entry(sample.doc.blocks[0].id).note == "只跟随原编号")
        let path = try #require(copy.blocks.first?.attachments.first)
        #expect(path != sample.asset.path)
        #expect(try Data(contentsOf: lab.root.appendingPathComponent(path)) == sample.data)
        let result = try await lab.coordinator.synchronize()
        #expect(result.assets.first { $0.path == path }?.id != sample.asset.id)
        await #expect(throws: SyncIssue.stalePreview) { try await lab.store.transferModule(plan) }
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
    }

    @Test(arguments: [false, true])
    func duplicateCourseOrUnitMovesAllOfItsChildrenWithIndependentIDs(_ course: Bool) async throws {
        let entry = try await setup(lfs: true)
        let lab = entry.sender
        let id = course ? entry.origin.course.id : entry.origin.unit.id
        let old = try await lab.store.scan()
        let revision = try await lab.store.duplicate(id)
        let fresh = try #require(revision.catalog.lessons.first { old.catalog.identities[$0.id] == nil })
        #expect(fresh.id != entry.origin.id && fresh.unit.id != entry.origin.unit.id)
        #expect((fresh.course.id != entry.origin.course.id) == course)
        #expect(Set(fresh.blocks.map(\.id)).isDisjoint(with: old.catalog.identities.keys))
        #expect(fresh.blocks.allSatisfy { revision.personal.entry($0.id) == .init() })
        let live = try await lab.coordinator.synchronize()
        let clone = try #require(live.assets.first { $0.lessonID == fresh.id })
        #expect(clone.id != entry.asset.id && clone.attachment.contentHash == entry.asset.attachment.contentHash)
        _ = try await lab.store.moveUnit(fresh.unit.id, to: entry.target.course.id)
        _ = try await lab.coordinator.synchronize()
        let other = try await entry.receiver.coordinator.synchronize()
        #expect(other.assets.first { $0.id == clone.id }?.path.hasPrefix(entry.target.course.path + "/") == true)
        #expect(
            try await entry.receiver.store.scan().catalog.lessons.first { $0.id == fresh.id }?.course.id
                == entry.target.course.id)
    }
}
