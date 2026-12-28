#if SWIFT_PACKAGE && canImport(StudyCanvas)
import Foundation
import StudyCanvas
import StudyCore
import Testing

@testable import StudyStore

/// The full package supplies the native canvas and CloudEngine's fixed-commit
/// transport. No application, external account or test repository is opened.
struct NativeVaultRoundTripTests {
    @Test func competingNativeBoardsCanSwitchVersionsOnEitherMac() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let a = try Lab(hub), b = try Lab(hub)
        let lesson = try await a.seed()
        let block = try #require(lesson.blocks.first?.id)
        var start = CanvasLayout()
        start.include([CanvasItem(id: block, title: "示例", text: "不会写进白板")])
        let added = start.addNote("原始版本", centeredAt: CGPoint(x: 64, y: 28))
        let note = try #require(added)
        let bytes = try JSONEncoder().encode(start)
        _ = try await a.store.saveBoard(lesson.id, expected: nil, value: bytes)
        try await a.connect()
        try await b.connect()
        let beforeA = try #require(try await a.store.scan().personal.boards[lesson.id])
        let beforeB = try #require(try await b.store.scan().personal.boards[lesson.id])
        var left = try JSONDecoder().decode(CanvasLayout.self, from: beforeA)
        var right = try JSONDecoder().decode(CanvasLayout.self, from: beforeB)
        left.editNote(note, text: "左边的推演")
        left.move([note], by: CGSize(width: 901.25, height: 87))
        right.editNote(note, text: "右边的推演")
        right.move([note], by: CGSize(width: -58, height: 201.34375))
        _ = try await a.store.saveBoard(lesson.id, expected: beforeA, value: JSONEncoder().encode(left))
        _ = try await b.store.saveBoard(lesson.id, expected: beforeB, value: JSONEncoder().encode(right))
        _ = try await a.coordinator.synchronize()
        let conflicted = try await b.coordinator.synchronize()
        let problem = try #require(conflicted.conflicts.first)
        #expect(problem.localPath?.contains("/boards/") == true)
        try await b.store.chooseConflict(problem, choice: .both)
        let complete = try await b.reopen().synchronize()
        #expect(complete.conflicts.isEmpty)
        _ = try await a.reopen().synchronize()
        let received = try await a.store.scan().personal
        let selected = try #require(received.boards[lesson.id])
        let backup = try #require(received.boardCopies.first)
        let active = try JSONDecoder().decode(CanvasLayout.self, from: selected)
        let alternate = try JSONDecoder().decode(CanvasLayout.self, from: backup.data)
        #expect(active.nodes == left.nodes)
        #expect(alternate.nodes == right.nodes)
        #expect(active.referencedIDs == [block] && alternate.referencedIDs == [block])
        let raw = try #require(await hub.visible()["state/boards/" + lesson.id.vaultString + ".json"])
        #expect(!String(decoding: raw, as: UTF8.self).contains("viewport"))
        #expect(!String(decoding: raw, as: UTF8.self).contains("不会写进白板"))
        _ = try await a.store.exchangeBoard(backup, expected: selected)
        _ = try await a.coordinator.synchronize()
        _ = try await b.reopen().synchronize()
        let after = try await b.store.scan().personal
        let promoted = try #require(after.boards[lesson.id])
        let retained = try #require(after.boardCopies.first?.data)
        #expect(try JSONDecoder().decode(CanvasLayout.self, from: promoted).nodes == right.nodes)
        #expect(try JSONDecoder().decode(CanvasLayout.self, from: retained).nodes == left.nodes)
        #expect(after.boardCopies.count == 1)
        #expect(try await b.store.retainedConflicts().contains(problem))
    }

    @Test func reuploadedStructuredDocumentSurvivesLostPromotionResponseWithoutCopyingOldNotes() async throws {
        let module = UUID(), block = UUID()
        let original = try Markdown.make(
            header: Header(id: module, title: "带编号的文档"),
            blocks: [(block, "原始单元格")])
        let path = "inbox/已有编号.md", bytes = Data(original.utf8)
        var raw = try emptyVault()
        raw[path] = bytes
        let hub = MemoryRemote()
        await hub.setup(raw)
        let a = try Lab(hub), b = try Lab(hub)
        try await a.connect()
        let initial = try await a.store.cloudSummary()
        let claimed = try await a.coordinator.claim(initial.inbox)
        let first = try #require(claimed.claims.first)
        _ = try await a.coordinator.promote(first, to: .newCourse(course: "示例课程", unit: "单元", lesson: "课次"))
        let lesson = try await a.current()
        #expect(lesson.blocks.first?.id == block)
        var note = ProgressEntry()
        note.note = "只属于第一次的实体"
        _ = try await a.store.record(block, expected: .init(), value: note)
        _ = try await a.coordinator.synchronize()
        await hub.edit(path, bytes)
        let arrival = try await a.coordinator.synchronize()
        let again = try await a.coordinator.claim(arrival.inbox)
        let second = try #require(again.claims.first)
        #expect(second.id != first.id)
        await hub.after { throw CloudTransportError.network }
        await #expect(throws: CloudTransportError.network) {
            try await a.coordinator.promote(second, to: .lesson(lesson.id))
        }
        let count = await hub.accepted
        let recovered = try await a.reopen().synchronize()
        #expect(recovered.claims.isEmpty && !recovered.pendingOperation && recovered.conflicts.isEmpty)
        #expect(await hub.accepted == count)
        try await b.connect()
        let state = try await b.store.scan()
        let unique = Set(state.catalog.lessons.flatMap(\.blocks).map(\.id))
        #expect(unique.count == 2 && unique.contains(block))
        #expect(state.personal.entry(block) == note)
        let other = try #require(unique.first(where: { $0 != block }))
        #expect(state.personal.entry(other) == ProgressEntry())
        #expect(state.catalog.lessons.flatMap(\.blocks).allSatisfy({ $0.text == "原始单元格" }))
        let cloud = await hub.visible()
        #expect(cloud.keys.filter({ $0.hasPrefix("sync/intake/") }).count == 2)
        let originals = cloud.filter { $0.key.contains("/附件/") }.map(\.value)
        #expect(originals.count == 2 && originals.allSatisfy({ $0 == bytes }))
    }

    @Test(arguments: [false, true])
    func chooseLocalBinaryEditAfterTheOtherMacRenamesTheSameOriginal(lfs: Bool) async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let a = try Lab(hub), b = try Lab(hub)
        let lesson = try await a.seed()
        let source = a.root.deletingLastPathComponent().appendingPathComponent("原件.txt")
        try Data("最初的原件".utf8).write(to: source)
        _ = try await a.store.attach([source], lesson: lesson.id)
        var options = SyncOptions()
        if lfs { options.gitThreshold = 2 }
        try await a.connect(options: options)
        try await b.connect(options: options)
        let before = try #require(try await a.store.cloudSummary().assets.first)
        #expect(before.isLFS == lfs)
        let fileB = try await b.coordinator.hydrate(before.id)
        let renamed = try await a.store.renameOriginal(before.id, to: "新名字.txt")
        let name = try #require(renamed.catalog.lessons.first?.attachments.first)
        let fileA = a.root.appendingPathComponent(name)
        try Data("第一台电脑的内容".utf8).write(to: fileA, options: .atomic)
        let chosen = Data("第二台电脑的内容".utf8)
        try chosen.write(to: fileB, options: .atomic)
        _ = try await a.store.queueStableExternalChanges()
        _ = try await b.store.queueStableExternalChanges()
        _ = try await a.coordinator.synchronize()
        let overlap = try await b.coordinator.synchronize()
        let issue = try #require(overlap.conflicts.first)
        #expect(issue.originals?.count == 3)
        try await b.store.chooseConflict(issue, choice: .local)
        let selected = try await b.reopen().synchronize()
        #expect(selected.conflicts.isEmpty)
        let result = try #require(selected.assets.first)
        #expect(result.id == before.id && result.path == name && result.isLFS == lfs)
        #expect(result.attachment.contentHash.hex == Digest.of(chosen))
        let other = try await a.reopen().synchronize()
        #expect(other.assets.count == 1 && other.conflicts.isEmpty)
        let installed = try await a.coordinator.hydrate(before.id)
        #expect(try Data(contentsOf: installed) == chosen)
        let cloud = await hub.visible()
        #expect(cloud["content/" + before.path] == nil)
        #expect(cloud["content/" + name] != nil)
        let lessonAfter = try await a.current()
        #expect(lessonAfter.blocks.flatMap(\.attachments) == [name])
        if lfs {
            let rules = String(decoding: try #require(cloud[".gitattributes"]), as: UTF8.self)
            #expect(rules.contains("新名字.txt") && !rules.contains("原件.txt"))
        }
    }
}
#endif
