import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct UndoPreviewTests {
    @Test func incomingFirstPullShowsOnlineRemovalsWithoutDownloadingOrPublishing() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try FileTree.read(SyncFixtures.vault))
        try await lab.connect(options: .init(automatic: true))
        let point = try #require(try await lab.store.history().first)
        let before = try await lab.store.cloudSummary()
        let asset = try #require(before.assets.first)
        #expect(!asset.isLocal)
        let requests = await hub.requests
        let revision = await hub.current
        let listing = try await lab.store.history()
        let preview = try await lab.store.previewUndo(point)
        #expect(preview.files.contains { $0.action == .remove && $0.referenceOnly && $0.path == asset.path })
        #expect(preview.files.contains { $0.action == .remove && $0.path.hasSuffix(".md") })
        #expect(!preview.files.contains { $0.path.contains("private/") || $0.path.contains("Cloud/") })
        #expect(preview.willQueue && preview.destination?.automatic == true)
        #expect(preview.destination?.repository == MemoryRemote.repo.fullName)
        #expect(await hub.requests == requests)
        #expect(await hub.current == revision)
        #expect(try await lab.store.history() == listing)
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: lab.root.appendingPathComponent(asset.path).path))
        #expect(try await lab.store.scan().catalog.lessons.count == 1)
    }

    @Test func confirmedInverseBecomesAnIndependentRevisionInsteadOfMovingHistory() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.edit(lesson, "上传前的修改")
        let point = try #require(try await lab.store.history().first)
        let accepted = try #require(try await lab.coordinator.synchronize().binding?.confirmedCommit)
        let plan = try await lab.store.previewUndo(point)
        #expect(plan.willQueue && !plan.personalWillQueue)
        #expect(plan.files.count == 1 && plan.files[0].action == .replace)
        let event = VaultReviewEvent(subjectID: lesson.blocks[0].id, role: "block", date: .now, result: .good)
        try await lab.store.recordReview(event)
        let inverse = try await lab.store.undo(plan)
        #expect(inverse.catalog.lessons.first?.blocks.first?.text == lesson.blocks[0].text)
        #expect(inverse.personal.reviewEvents == [event.id: event])
        #expect(await hub.current == accepted)
        let status = try await lab.store.cloudSummary()
        #expect(status.binding?.confirmedCommit == accepted)
        #expect(status.pending.map(\.kind) == [.privateEdit, .restore])
        let confirmed = try #require(try await lab.coordinator.synchronize().binding?.confirmedCommit)
        #expect(try await hub.locate(confirmed).parents == [accepted])
        #expect(await hub.accepted == 3)
    }

    @Test func laterRemoteChangeOrProfileChangeInvalidatesReview() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.edit(lesson, "当前内容")
        try await lab.coordinator.synchronize()
        let point = try #require(try await lab.store.history().first)
        let prior = try await lab.store.previewUndo(point)
        try await lab.store.pauseCloud(true)
        await #expect(throws: (any Error).self) { try await lab.store.undo(prior) }
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        let paused = try await lab.store.previewUndo(point)
        #expect(paused.destination?.paused == true)
        try await lab.store.pauseCloud(false)
        let current = try await lab.store.previewUndo(point)
        let path = "content/" + lesson.modules[0].path
        try await hub.editBlock(path, from: "当前内容", to: "另一台设备的修改")
        try await lab.coordinator.synchronize()
        await #expect(throws: (any Error).self) { try await lab.store.undo(current) }
        await #expect(throws: (any Error).self) { try await lab.store.previewUndo(point) }
        #expect(try await lab.current().blocks.first?.text == "另一台设备的修改")
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
    }

    @Test func changedManifestOrDamagedPreimageNeverAppliesEvenWhenPointIDMatches() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        let lesson = try await lab.seed()
        try await lab.edit(lesson, "这行要保留")
        let point = try #require(try await lab.store.history().first)
        let preview = try await lab.store.previewUndo(point)
        #expect(!preview.willQueue && preview.destination == nil)
        let folder = lab.home.appendingPathComponent("history/" + point.id.uuidString)
        let manifest = folder.appendingPathComponent("transaction.json")
        let valid = try Data(contentsOf: manifest)
        try (valid + Data([32])).write(to: manifest, options: .atomic)
        await #expect(throws: (any Error).self) { try await lab.store.undo(preview) }
        try valid.write(to: manifest, options: .atomic)
        let before = folder.appendingPathComponent("before/content/" + lesson.modules[0].path)
        try Data("不完整".utf8).write(to: before, options: .atomic)
        await #expect(throws: (any Error).self) { try await lab.store.previewUndo(point) }
        await #expect(throws: (any Error).self) { try await lab.store.undo(preview) }
        #expect(try await lab.current().blocks.first?.text == "这行要保留")
    }

    @Test func privatePreviewReportsCountsWithoutTransmittingSensitiveText() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        var note = ProgressEntry()
        note.note = "synthetic-sensitive-private-lesson"
        _ = try await lab.store.record(lesson.id, expected: .init(), value: note)
        let point = try #require(try await lab.store.history().first)
        let plan = try await lab.store.previewUndo(point)
        #expect(plan.files.isEmpty && plan.progressCount == 1 && plan.personalWillQueue)
        #expect(!String(reflecting: plan).contains(note.note))
        #expect(await hub.accepted == 1)
        let undo = try await lab.store.undo(plan)
        #expect(undo.personal.entry(lesson.id) == ProgressEntry())
    }
}
