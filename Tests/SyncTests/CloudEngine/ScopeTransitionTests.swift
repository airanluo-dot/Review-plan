import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct ScopeTransitionTests {
    private func change(_ lab: Lab, progress: Bool) async throws -> CloudSummary {
        let current = try #require(try await lab.store.cloudSummary().binding)
        var options = current.options
        options.personal.progress = progress
        let next = try await lab.coordinator.preview(
            current.repository, branch: current.key.branch,
            options: options, resetBaseline: true)
        try await lab.coordinator.connect(next)
        return try await lab.reopen().synchronize()
    }

    @Test func turningOffProgressDoesNotReviveAQueuedDeletionOrForgetASeparateEdit() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let whole = try await lab.seed("已移到回收站"), remaining = try await lab.seed("另一课次")
        try await lab.connect()
        try await lab.edit(remaining, "保留这处编辑")
        _ = try await lab.store.trash([whole.id])
        let pending = try await lab.store.cloudSummary()
        #expect(pending.pending.count == 2)
        let after = try await change(lab, progress: false)
        #expect(after.phase == .synced)
        let snapshot = try await lab.store.scan()
        #expect(snapshot.catalog.lessons.map(\.id) == [remaining.id])
        #expect(snapshot.catalog.lessons.first(where: { $0.id == remaining.id })?.blocks[0].text == "保留这处编辑")
        #expect(snapshot.personal.trash.count == 1)
        let remote = await hub.visible()
        #expect(!remote.keys.contains { $0 == "content/" + whole.modules[0].path })
        #expect(remote.keys.contains { $0.contains("tombstones/lesson/") })
        #expect(try await lab.reopen().synchronize().phase == .synced)
    }

    @Test func excludedLocalEditsStayPrivateAndPriorCloudValuesAreNeverRemoved() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        var shared = ProgressEntry()
        shared.note = "已公开给私库成员"
        _ = try await lab.store.record(lesson.id, expected: .init(), value: shared)
        try await lab.connect()
        let before = await hub.visible().filter { $0.key.hasPrefix("state/") }
        var newer = shared
        newer.note = "只放本机"
        _ = try await lab.store.record(lesson.id, expected: shared, value: newer)
        let step = VaultReviewEvent(subjectID: lesson.blocks[0].id, role: "block", date: .now, result: .easy)
        try await lab.store.recordReview(step)
        try await lab.edit(lesson, "正文可以公开")
        let closed = try await change(lab, progress: false)
        #expect(closed.binding?.personal.progress == false && closed.phase == .synced)
        for _ in 0..<2 { try await lab.reopen().synchronize() }
        let after = await hub.visible()
        #expect(after.filter { $0.key.hasPrefix("state/") } == before)
        #expect(!after.values.contains { $0.range(of: Data("只放本机".utf8)) != nil })
        #expect(try await lab.store.scan().personal.entry(lesson.id) == newer)
        #expect(try await lab.store.scan().personal.reviewEvents == [step.id: step])
        #expect(try await lab.current().blocks[0].text == "正文可以公开")
        let peer = try Lab(hub)
        try await peer.connect()
        #expect(try await peer.store.scan().personal.entry(lesson.id) == shared)
        #expect(try await peer.store.scan().personal.reviewEvents.isEmpty)
    }

    @Test func enablingProgressReadsPreviouslyExcludedRecordsWithoutInferredDeletion() async throws {
        let hub = MemoryRemote(), first = try Lab(hub), peer = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await first.seed()
        var value = ProgressEntry()
        value.note = "仅远端存在"
        _ = try await first.store.record(lesson.id, expected: .init(), value: value)
        let review = VaultReviewEvent(subjectID: lesson.blocks[0].id, role: "block", date: .now, result: .hard)
        try await first.store.recordReview(review)
        try await first.connect()
        try await peer.connect(options: .init(personal: .init(progress: false)))
        #expect(try await peer.store.scan().personal.entry(lesson.id) == .init())
        let before = await hub.current
        let result = try await change(peer, progress: true)
        #expect(result.phase == .synced)
        #expect(try await peer.store.scan().personal.entry(lesson.id) == value)
        #expect(try await peer.store.scan().personal.reviewEvents == [review.id: review])
        #expect(await hub.current == before)
    }

    @Test func simultaneousChangesToOneExcludedRecordMustBeReviewedWhenReenabled() async throws {
        let hub = MemoryRemote(), first = try Lab(hub), peer = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await first.seed()
        try await first.connect()
        try await peer.connect(options: .init(personal: .init(progress: false)))
        var a = ProgressEntry(), b = ProgressEntry()
        a.note = "电脑甲"
        b.note = "电脑乙"
        _ = try await first.store.record(lesson.id, expected: .init(), value: a)
        _ = try await peer.store.record(lesson.id, expected: .init(), value: b)
        _ = try await first.coordinator.synchronize()
        _ = try await peer.coordinator.synchronize()
        let active = await hub.current
        let result = try await change(peer, progress: true)
        let dispute = try #require(result.conflicts.first)
        let versions = try await peer.store.compareConflict(dispute)
        #expect(versions.local.contains("电脑乙") && versions.remote.contains("电脑甲"))
        #expect(try await peer.store.scan().personal.entry(lesson.id) == b)
        #expect(await hub.current == active)
    }
}

extension ScopeTransitionTests {
    @Test func realBranchRewindRequiresNewExplicitConsentBeforeResettingTheAnchor() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let seed = await hub.current
        let lesson = try await lab.seed()
        try await lab.connect()
        let earlier = try #require(try await lab.store.cloudSummary().binding?.confirmedCommit)
        try await lab.edit(lesson, "回退前保留的草稿")
        await hub.reset(to: seed)
        await #expect(throws: SyncIssue.historyRewritten) { try await lab.coordinator.synchronize() }
        let preview = try await lab.coordinator.preview(
            MemoryRemote.repo, branch: "main", options: .init(),
            resetBaseline: true)
        #expect(preview.needsNewBaseline && !preview.reviewOnly)
        await #expect(throws: SyncIssue.reviewRequired) { try await lab.coordinator.connect(preview) }
        #expect(try await lab.store.cloudSummary().binding?.confirmedCommit == earlier)
        #expect(await hub.current == seed)
        try await lab.coordinator.connect(preview, confirmNewBaseline: true)
        let applied = try await lab.coordinator.synchronize()
        #expect(applied.phase == .synced)
        let commit = try #require(applied.binding?.confirmedCommit)
        #expect(try await hub.locate(commit).parents == [seed])
        #expect(try await lab.current().blocks[0].text == "回退前保留的草稿")
    }

    @Test func exposedPrivateRepositoryFreezesEditsAndExplainsNewlyExcludedRecords() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        var value = ProgressEntry()
        value.note = "原私库的历史"
        _ = try await lab.store.record(lesson.id, expected: .init(), value: value)
        try await lab.connect()
        let inherited = await hub.visible().filter { $0.key.hasPrefix("state/") }
        #expect(inherited.count == 1)
        var changed = value
        changed.note = "绝不能随正文上传"
        _ = try await lab.store.record(lesson.id, expected: value, value: changed)
        let review = VaultReviewEvent(subjectID: lesson.blocks[0].id, role: "block", date: .now, result: .hard)
        try await lab.store.recordReview(review)
        try await lab.edit(lesson, "确认公开的内容")
        await hub.tweak(visibility: "public")
        await #expect(throws: CloudTransportError.visibilityChanged) { try await lab.coordinator.synchronize() }
        let summary = try await lab.store.cloudSummary()
        #expect(summary.phase == .paused && summary.pending.count == 3)
        let plan = try await lab.coordinator.preview(
            MemoryRemote.repo, branch: "main", options: .init(),
            resetBaseline: true)
        #expect(!plan.needsNewBaseline && plan.reducingScope)
        #expect(plan.excludedPendingCount == 2 && !plan.containsPrivateState)
        await #expect(throws: SyncIssue.reviewRequired) { try await lab.coordinator.connect(plan) }
        try await lab.coordinator.connect(plan, confirmPublic: true)
        let status = try await lab.coordinator.synchronize()
        #expect(status.phase == .synced && status.binding?.personal == PersonalScope.none)
        let remote = await hub.visible()
        #expect(remote.filter { $0.key.hasPrefix("state/") } == inherited)
        #expect(remote.values.allSatisfy { $0.range(of: Data(changed.note.utf8)) == nil })
        #expect(remote.keys.allSatisfy { !$0.contains("tombstones/personal") })
        let body = String(decoding: try #require(remote["content/" + lesson.modules[0].path]), as: UTF8.self)
        #expect(body.contains("确认公开的内容"))
        let retained = try await lab.store.scan().personal
        #expect(retained.entry(lesson.id) == changed && retained.reviewEvents == [review.id: review])
    }

    @Test func disablingSharingDuringANoteConflictRetainsBothVersionsAndKeepsCloudReadOnlyForNotes() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await a.seed()
        try await a.connect()
        try await b.connect()
        var left = ProgressEntry(), right = ProgressEntry()
        left.note = "这个窗口"
        right.note = "远端窗口"
        _ = try await a.store.record(lesson.id, expected: .init(), value: left)
        _ = try await b.store.record(lesson.id, expected: .init(), value: right)
        try await b.coordinator.synchronize()
        let pending = try await a.coordinator.synchronize()
        let compared = try #require(pending.conflicts.first)
        let pinned = await hub.current
        let updated = try await change(a, progress: false)
        #expect(updated.phase == .synced && updated.pending.isEmpty)
        #expect(await hub.current == pinned)
        #expect(try await a.store.scan().personal.entry(lesson.id) == left)
        #expect(try await b.store.scan().personal.entry(lesson.id) == right)
        let archived = try await a.store.retainedConflicts()
        #expect(archived.contains(compared))
        let variants = try await a.store.compareConflict(compared)
        #expect(variants.local.contains(left.note) && variants.remote.contains(right.note))
    }
}

extension ScopeTransitionTests {
    @Test func manualDraftsFollowSessionInstallationRepositoryAndExactBranchBytes() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let repo = MemoryRemote.repo
        var drafts = CloudConnectionDrafts()
        let scope = CloudConnectionDrafts.Owner(session: "one", authority: "direct", library: "a")
        let changed = SyncOptions(automatic: false, personal: .none, keepOffline: true)
        let defaults = SyncOptions(automatic: true)
        _ = drafts.select(repo, owner: scope, defaults: defaults)
        drafts.save(changed, for: repo, owner: scope, branch: "study/\u{e9}")
        let refreshed = try await lab.coordinator.discover()
        let restored = try #require(drafts.selected(in: refreshed, owner: scope))
        let again = drafts.select(restored.repository, owner: scope, defaults: defaults)
        #expect(again.branch == "study/\u{e9}" && again.options == changed)
        let new = drafts.select(repo, owner: scope, branch: "study/e\u{301}", defaults: defaults)
        #expect(new.options == changed)
        drafts.save(defaults, for: repo, owner: scope, branch: new.branch)
        #expect(drafts.select(repo, owner: scope, branch: again.branch, defaults: defaults).options == changed)
        for other in [
            CloudConnectionDrafts.Owner(session: "two", authority: "direct", library: "a"),
            .init(session: "one", authority: "custom", library: "a"),
            .init(session: "one", authority: "direct", library: "b"),
        ] {
            #expect(drafts.selected(in: refreshed, owner: other) == nil)
            #expect(drafts.select(repo, owner: other, defaults: defaults).options == defaults)
        }
        for (id, installation, user) in [(42, 7, 93), (42, 8, 71), (103, 7, 71)] {
            let other = GitHubVaultRepository(
                id: Int64(id), nodeID: repo.nodeID, installationID: Int64(installation), userID: Int64(user),
                owner: repo.owner, name: repo.name, defaultBranch: "main", visibility: "private", canWrite: false,
                hashAlgorithm: "sha1")
            #expect(drafts.select(other, owner: scope, defaults: defaults).options == defaults)
        }
    }

    @Test func previewSeparatesPersistentScopeFromChangedRecordsAndInvalidatesStalePermission() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        let manifest = VaultManifest(displayName: "Test")
        await hub.setup([VaultManifest.path: try manifest.encoded()])
        let repo = MemoryRemote.repo
        let row = try await lab.coordinator.inspect(repo, branch: "main")
        let empty = try await lab.coordinator.preview(repo, branch: "main", options: .init(), reviewed: row)
        #expect(empty.binding.personal.progress && empty.privateUploadCount == 0)
        let lesson = try await lab.seed()
        var progress = ProgressEntry()
        progress.favorite = true
        _ = try await lab.store.record(lesson.id, expected: .init(), value: progress)
        let reviewed = try await lab.coordinator.preview(repo, branch: "main", options: .init(), reviewed: row)
        #expect(reviewed.privateUploadCount == 1)
        await hub.tweak(canWrite: false)
        await #expect(throws: SyncIssue.stalePreview) { try await lab.coordinator.connect(reviewed) }
        let readonly = try await lab.coordinator.preview(repo, branch: "main", options: .init())
        #expect(readonly.binding.personal.progress && readonly.changedPrivateRecords == 1)
        #expect(!readonly.containsPrivateState && readonly.privateUploadCount == 0)
        await hub.tweak(visibility: "public")
        await #expect(throws: CloudTransportError.visibilityChanged) { try await lab.coordinator.connect(reviewed) }
        await hub.tweak()
        var changed = manifest
        changed.personalStatePolicy = "disabled"
        await hub.edit(VaultManifest.path, try changed.encoded())
        await #expect(throws: SyncIssue.stalePreview) {
            try await lab.coordinator.preview(repo, branch: "main", options: .init(), reviewed: row)
        }
        let disabled = try await lab.coordinator.preview(repo, branch: "main", options: .init())
        #expect(disabled.binding.personalAccess == .disabledByManifest && disabled.binding.personal == .none)
        #expect(disabled.privateUploadCount == 0)
        #expect(try await lab.store.scan().personal.entry(lesson.id) == progress)
        #expect(try await lab.store.cloudSummary().binding == nil)
        #expect(await hub.accepted == 0)
    }
}
