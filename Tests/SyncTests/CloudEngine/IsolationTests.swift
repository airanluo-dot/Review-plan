import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct IsolationTests {
    @Test func quotaFailureReleasesIndependentLessonOnly() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let a = try await lab.seed("附件课程"), b = try await lab.seed("独立课程")
        try await lab.connect(options: .init(gitThreshold: 512))
        let url = lab.home.deletingLastPathComponent().appendingPathComponent("资料.txt")
        let bytes = Data(repeating: 42, count: 4000)
        try bytes.write(to: url)
        _ = try await lab.store.attach([url], lesson: a.id)
        try await lab.edit(b, "已单独保存")
        await hub.rejectLFS(true)
        await #expect(throws: CloudTransportError.lfsQuota) { try await lab.coordinator.synchronize() }
        let branch = await hub.visible()
        #expect(String(decoding: branch["content/" + b.modules[0].path] ?? Data(), as: UTF8.self).contains("已单独保存"))
        #expect(!branch.keys.contains { $0.hasSuffix("资料.txt") || $0.contains("/assets/") })
        let held = try await lab.store.cloudSummary()
        #expect(held.pending.count == 1)
        #expect(!held.pendingBatch && held.phase != .synced)
        #expect(try Data(contentsOf: url) == bytes)
        let subject = try #require(held.assets.first?.id)
        await hub.rejectLFS(false)
        let final = try await lab.reopen().synchronize()
        #expect(final.phase == .synced)
        #expect(final.assets.first?.id == subject)
        #expect(await hub.lfsUploads == 1)
        #expect(await hub.accepted == 3)
    }

    @Test func logicalRemovalOfUnhydratedOriginalPublishesIdentifiedDelete() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        let sample = try FileTree.read(SyncFixtures.vault)
        await hub.setup(sample)
        try await lab.connect()
        let asset = try #require(try await lab.store.cloudSummary().assets.first)
        #expect(!asset.isLocal)
        _ = try await lab.store.deleteOriginal(asset.id)
        #expect(try await lab.current().attachments.isEmpty)
        let updated = try await lab.coordinator.synchronize()
        #expect(updated.assets.isEmpty)
        let files = await hub.visible()
        #expect(!files.keys.contains { $0.hasSuffix("/示例原件.txt") })
        #expect(
            files.keys.contains { $0.hasPrefix("sync/tombstones/attachment/\(asset.id.uuidString.lowercased())/") })
        #expect(try await lab.reopen().synchronize().phase == .synced)
    }

    @Test func acceptedPrivateToPublicSwitchNeedsExplicitNewPreview() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        var entry = ProgressEntry()
        entry.note = "private only"
        _ = try await lab.store.record(lesson.id, expected: .init(), value: entry)
        await hub.tweak(visibility: "public")
        await #expect(throws: CloudTransportError.visibilityChanged) { try await lab.coordinator.synchronize() }
        let preview = try await lab.coordinator.preview(
            MemoryRemote.repo, branch: "main", options: .init(), resetBaseline: true)
        #expect(!preview.containsPrivateState && preview.binding.personal == .none)
        await #expect(throws: SyncIssue.reviewRequired) { try await lab.coordinator.connect(preview) }
        try await lab.coordinator.connect(preview, confirmPublic: true)
        try await lab.coordinator.synchronize()
        #expect(try await lab.store.scan().personal.entry(lesson.id) == entry)
        #expect(await hub.visible().keys.allSatisfy { !$0.hasPrefix("state/") })
    }

    @Test func sameNameRebuildRename404AndUntrustedAlgorithm() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        try await lab.seed()
        try await lab.connect()
        await hub.tweak(name: "renamed")
        #expect(try await lab.coordinator.synchronize().binding?.repository.name == "renamed")
        await hub.hidden(true)
        await #expect(throws: CloudTransportError.notFound) { try await lab.coordinator.synchronize() }
        await hub.hidden(false)
        await hub.tweak(id: 555, name: "renamed")
        await #expect(throws: CloudTransportError.identityChanged) { try await lab.coordinator.synchronize() }
        #expect(try await lab.store.scan().catalog.lessons.count == 1)
        #expect(await hub.accepted == 1)
    }

    @Test func commitAfterPreviewIsNeverSilentlyAdopted() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let stale = try await lab.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        await hub.edit("README.md", Data("changed outside".utf8))
        await #expect(throws: SyncIssue.stalePreview) { try await lab.coordinator.connect(stale) }
        let other = try await lab.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        try await lab.seed()
        await #expect(throws: SyncIssue.stalePreview) { try await lab.coordinator.connect(other) }
        #expect(try await lab.store.cloudSummary().binding == nil)
        #expect(await hub.accepted == 0)
    }

    @Test func neverTreatMalformedPointerTextAsOriginal() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        var files = try emptyVault()
        let path = "inbox/invalid.txt"
        files[path] = Data("version https://git-lfs.github.com/spec/v1\noid invalid\nsize 100\n".utf8)
        await hub.setup(files)
        try await lab.connect()
        let ref = try #require(try await lab.store.cloudSummary().inbox[path])
        await #expect(throws: CloudTransportError.invalidPointer) {
            try await lab.coordinator.previewInbox(path: path, version: ref)
        }
        #expect(await hub.visible()[path] == files[path])
    }
}

extension IsolationTests {
    @Test(arguments: [CloudTransportError.unauthorized, .forbidden, .organizationPolicy])
    func accessDeniedOnlyByLFSMustNotBlockIndependentDocuments(_ failure: CloudTransportError) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let attachmentLesson = try await lab.seed("附件目录"), other = try await lab.seed("独立正文")
        try await lab.connect(options: .init(gitThreshold: 512))
        let source = lab.home.deletingLastPathComponent().appendingPathComponent("待确认讲义.txt")
        let bytes = Data(repeating: 68, count: 2857)
        try bytes.write(to: source)
        _ = try await lab.store.attach([source], lesson: attachmentLesson.id)
        try await lab.edit(other, "不能漏传的独立正文")
        let before = await hub.authorizations
        await hub.refuseLFS(failure)
        await #expect(throws: SyncIssue.lfsAccessDenied(uploading: true)) {
            try await lab.coordinator.synchronize()
        }
        #expect(await hub.authorizations >= before + 2)
        let visible = await hub.visible()
        #expect(
            String(decoding: visible["content/" + other.modules[0].path] ?? Data(), as: UTF8.self)
                .contains("不能漏传的独立正文"))
        #expect(visible.keys.allSatisfy { !$0.hasSuffix("待确认讲义.txt") && !$0.contains("/assets/") })
        let state = try await lab.store.cloudSummary()
        #expect(state.pending.count == 1 && !state.pendingBatch)
        #expect(state.binding?.paused == false && state.binding?.disconnected == false)
        #expect(state.assets.first?.isLocal == true)
        #expect(state.assets.first?.error?.contains("Git LFS") == true)
        #expect(state.phase == .blocked)
        let reopened = try await lab.reopen().library.cloudSummary()
        #expect(reopened.assets.first?.error == state.assets.first?.error)
        #expect(try Data(contentsOf: source) == bytes)
        await hub.refuseLFS(nil)
        let end = try await lab.reopen().synchronize()
        #expect(end.phase == .synced && end.pending.isEmpty)
        #expect(await hub.accepted == 3)
        #expect(await hub.lfsUploads == 1)
    }

    @Test(arguments: [
        CloudTransportError.unauthorized, .installationRequired, .identityChanged, .visibilityChanged,
    ])
    func broaderAuthorizationFailureIsNeverPresentedAsOnlyLFS(_ failure: CloudTransportError) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let a = try await lab.seed("包含附件"), b = try await lab.seed("另一课")
        try await lab.connect(options: .init(gitThreshold: 512))
        let key = await hub.current
        let source = lab.home.deletingLastPathComponent().appendingPathComponent("课件.txt")
        let bytes = Data(repeating: 66, count: 7000)
        try bytes.write(to: source)
        _ = try await lab.store.attach([source], lesson: a.id)
        try await lab.edit(b, "仍保留在本机")
        await hub.refuseLFS(.unauthorized, ordinaryGit: failure)
        await #expect(throws: failure) { try await lab.coordinator.synchronize() }
        #expect(await hub.current == key)
        let offline = try await lab.reopen().library.cloudSummary()
        #expect(offline.pending.count == 2 && offline.pendingBatch)
        #expect(offline.binding?.confirmedCommit == key)
        if failure == .identityChanged || failure == .visibilityChanged {
            #expect(offline.binding?.paused == true)
        }
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test func downloadAuthorizationFailureCanBeLimitedToOneLFSAsset() async throws {
        let hub = MemoryRemote(), writer = try Lab(hub), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await writer.seed()
        let source = writer.home.deletingLastPathComponent().appendingPathComponent("讲义.txt")
        let data = Data(repeating: 70, count: 5010)
        try data.write(to: source)
        _ = try await writer.store.attach([source], lesson: lesson.id)
        try await writer.connect(options: .init(gitThreshold: 1024))
        try await lab.connect(options: .init(gitThreshold: 1024))
        let original = try #require(try await lab.store.cloudSummary().assets.first)
        await hub.refuseLFS(.forbidden)
        await #expect(throws: SyncIssue.lfsAccessDenied(uploading: false)) {
            try await lab.coordinator.hydrate(original.id)
        }
        let state = try await lab.store.cloudSummary()
        #expect(state.assets.first?.availability == .failed)
        #expect(state.assets.first?.error?.contains("拒绝下载") == true)
        #expect(state.binding?.paused == false && state.pending.isEmpty)
        try await lab.edit(lesson, "附件受阻时继续写")
        _ = try await lab.coordinator.synchronize()
        let published = await hub.visible()
        #expect(
            String(decoding: published["content/" + lesson.modules[0].path] ?? Data(), as: UTF8.self)
                .contains("附件受阻时继续写"))
        await hub.refuseLFS(nil)
        let result = try await lab.coordinator.hydrate(original.id)
        #expect(try Data(contentsOf: result) == data)
        #expect(try await lab.store.cloudSummary().phase == .synced)
    }
}
