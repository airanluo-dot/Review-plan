#if os(macOS)
import Foundation
import StudyCore
import Testing
@testable import StudyStore

/// These tests run the real store and provider client against the Git CLI.
/// The only simulated layer is the GitHub service and its external LFS store.
/// They never use a credential or network connection.
@Suite(.serialized)
struct RealGitTests {
    private func attach(
        _ lab: Lab, _ wire: LocalGitHubWire, fast: Bool = false,
        options: SyncOptions = .init()
    ) async throws -> CloudCoordinator {
        let coordinator = wire.engine(lab.store, fast: fast)
        let preview = try await coordinator.preview(wire.git.remote, branch: "course-notes", options: options)
        try await coordinator.connect(preview)
        _ = try await coordinator.synchronize()
        return coordinator
    }

    private func reopen(_ lab: Lab, _ wire: LocalGitHubWire, fast: Bool) -> CloudCoordinator {
        wire.engine(Library(root: lab.root, home: lab.home), fast: fast)
    }

    private func audit(_ git: IsolatedGit) throws {
        #expect(try git.read("unmanaged/untouched.txt") == Data("unmanaged original\n".utf8))
        #expect(try git.read("README.md") == Data("Documentation only.\n".utf8))
        #expect(try git.read(VaultManifest.path) == git.vault.encoded())
        try git.run(["fsck", "--strict", "--no-dangling"])
    }

    @Test(arguments: [false, true])
    func differentDevicesDownloadOnlyTheEditedModuleAndItsOriginalTime(_ fast: Bool) async throws {
        let git = try IsolatedGit()
        let wire = LocalGitHubWire(git)
        let a = try Lab(MemoryRemote()), b = try Lab(MemoryRemote())
        let initial = try git.head()
        let lesson = try await a.seed("物理 • 三角函数 🧮")
        try await a.edit(lesson, "初稿")
        var note = ProgressEntry()
        note.favorite = true
        note.note = "独立的合成测试备注"
        _ = try await a.store.record(lesson.id, expected: .init(), value: note)
        let writer = try await attach(a, wire, fast: fast)
        #expect(try git.string(["rev-parse", "HEAD^"]) == initial)
        #expect(try git.head() != initial)
        #expect(await wire.pushes == 1)
        #expect(await wire.smallPushes == (fast ? 1 : 0))
        await wire.cutTree()
        let reader = try await attach(b, wire, fast: fast)
        #expect(await wire.events.contains("truncated"))
        #expect(try await b.current().id == lesson.id)
        #expect(try await b.current().blocks.first?.text == "初稿")
        #expect(try await b.store.scan().personal.entry(lesson.id) == note)
        let before = await wire.gitObjects
        _ = try await reader.synchronize()
        #expect(await wire.gitObjects == before)
        #expect(await wire.events.contains("304"))
        try await a.edit(a.current(), "课后修订")
        let written = try await writer.synchronize()
        let change = try git.head()
        #expect(written.binding?.confirmedCommit == change)
        let path = "content/" + lesson.modules[0].path
        #expect(try git.read(path) == Data(contentsOf: a.root.appendingPathComponent(lesson.modules[0].path)))
        #expect(try git.string(["rev-parse", "HEAD:" + path]) == GitBlobHash.oid(git.read(path)))
        let previous = await wire.gitObjects
        let received = try await reader.synchronize()
        #expect(received.binding?.confirmedCommit == change)
        #expect(try await b.current().blocks.first?.text == "课后修订")
        let times = "sync/file-times/" + lesson.modules[0].id.uuidString.lowercased() + ".json"
        let delta = try git.run(["diff", "--name-only", "-z", "HEAD^", "HEAD"])
        #expect(Set(delta.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }) == [path, times])
        #expect(await wire.gitObjects == previous + 2)
        let sourceTime = try Stamp.inspect(a.root.appendingPathComponent(lesson.modules[0].path)).moment
        #expect(try Stamp.inspect(b.root.appendingPathComponent(lesson.modules[0].path)).moment == sourceTime)
        #expect(await wire.pushes == 2)
        #expect(await wire.smallPushes == (fast ? 2 : 0))
        try audit(git)
    }

    @Test(arguments: [false, true])
    func staleRequestMustRebaseAndPreserveOtherWriter(_ fast: Bool) async throws {
        let git = try IsolatedGit(), lab = try Lab(MemoryRemote())
        let wire = LocalGitHubWire(git)
        let lesson = try await lab.seed()
        let service = try await attach(lab, wire, fast: fast)
        let initial = try git.head()
        try await lab.edit(lesson, "与另一台电脑同时写入")
        await wire.arm(.competingCommit)
        let final = try await service.synchronize()
        #expect(final.phase == .synced)
        #expect(try git.string(["rev-parse", "HEAD^^"]) == initial)
        #expect(try git.read("unmanaged/manual.txt") == Data("concurrent".utf8))
        #expect(
            try git.read("content/" + lesson.modules[0].path)
                == Data(contentsOf: lab.root.appendingPathComponent(lesson.modules[0].path)))
        #expect(await wire.stale == 1)
        #expect(await wire.pushes == 2)
        #expect(await wire.smallPushes == (fast ? 2 : 0))
        #expect((await wire.events.filter { $0 == "graph" }).count == 3)
        try audit(git)
    }

    @Test(arguments: [false, true], [false, true])
    func acceptsOnlyProvenCommitOnRestart(_ fast: Bool, _ anotherWriter: Bool) async throws {
        let git = try IsolatedGit(), lab = try Lab(MemoryRemote())
        let wire = LocalGitHubWire(git)
        let lesson = try await lab.seed()
        let service = try await attach(lab, wire, fast: fast)
        try await lab.edit(lesson, "没有收到回执")
        let previous = try git.head()
        await wire.arm(anotherWriter ? .advanceThenLose : .loseResponse)
        await #expect(throws: CloudTransportError.network) { try await service.synchronize() }
        let proof = try #require(await wire.lostOID)
        let current = try git.head()
        #expect((current != proof) == anotherWriter)
        let unconfirmed = try await lab.store.cloudSummary()
        #expect(unconfirmed.binding?.confirmedCommit == previous)
        #expect(unconfirmed.pending.count == 1 && unconfirmed.pendingBatch)
        let applied = try await reopen(lab, wire, fast: fast).synchronize()
        #expect(applied.pending.isEmpty && !applied.pendingBatch)
        #expect(applied.binding?.confirmedCommit == current)
        #expect(applied.inbox.count == (anotherWriter ? 1 : 0))
        #expect(try git.head() == current)
        #expect(try await lab.current().blocks.first?.text == "没有收到回执")
        #expect(await wire.pushes == 2)
        #expect(await wire.smallPushes == (fast ? 2 : 0))
        #expect((await wire.events.filter { $0 == "graph" }).count == 2)
        try audit(git)
    }

    @Test(arguments: [false, true])
    func rollbackToAncestorDuringPublishPausesWork(_ fast: Bool) async throws {
        let git = try IsolatedGit(), lab = try Lab(MemoryRemote())
        let wire = LocalGitHubWire(git)
        let original = try git.head()
        let lesson = try await lab.seed()
        let service = try await attach(lab, wire, fast: fast)
        let lastApplied = try git.head()
        try await lab.edit(lesson, "必须保留本机改动")
        await wire.arm(.nonFastForward)
        await #expect(throws: SyncIssue.historyRewritten) { try await service.synchronize() }
        #expect(try git.head() == original)
        #expect(await wire.stale == 1)
        #expect(await wire.pushes == 1)
        let recovered = try await reopen(lab, wire, fast: fast).library.cloudSummary()
        #expect(recovered.binding?.paused == true)
        #expect(recovered.pending.count == 1)
        #expect(recovered.binding?.confirmedCommit == lastApplied)
        #expect(try await lab.current().blocks.first?.text == "必须保留本机改动")
        await #expect(throws: SyncIssue.paused) { try await service.synchronize() }
        try audit(git)
    }

    @Test(arguments: [false, true])
    func branchProtectionAndRevokedAccessCannotEraseLocalState(_ fast: Bool) async throws {
        let git = try IsolatedGit(), lab = try Lab(MemoryRemote())
        let wire = LocalGitHubWire(git)
        let lesson = try await lab.seed()
        let service = try await attach(lab, wire, fast: fast)
        let previous = try git.head()
        try await lab.edit(lesson, "保留规则拒绝的变更")
        await wire.arm(.rejectRule)
        await #expect(throws: CloudTransportError.rulesRejected) { try await service.synchronize() }
        #expect(try git.head() == previous)
        #expect(try await lab.store.cloudSummary().pending.count == 1)
        await wire.revokeAfterPush()
        await #expect(throws: CloudTransportError.network) { try await service.synchronize() }
        let accepted = try git.head()
        #expect(accepted != previous)
        await #expect(throws: CloudTransportError.notFound) {
            try await reopen(lab, wire, fast: fast).synchronize()
        }
        let afterRevoke = try await lab.store.cloudSummary()
        #expect(afterRevoke.binding?.confirmedCommit == previous)
        #expect(afterRevoke.pending.count == 1 && afterRevoke.pendingBatch)
        #expect(try await lab.current().blocks.first?.text == "保留规则拒绝的变更")
        await wire.allow(true)
        let confirmed = try await reopen(lab, wire, fast: fast).synchronize()
        #expect(confirmed.binding?.confirmedCommit == accepted)
        #expect(confirmed.pending.isEmpty && !confirmed.pendingBatch)
        #expect(await wire.pushes == 2)
        try audit(git)
    }

    @Test func originalsAndLFSVerificationPrecedeRefAndSurviveConcurrentCommit() async throws {
        let git = try IsolatedGit()
        let wire = LocalGitHubWire(git)
        let a = try Lab(MemoryRemote()), b = try Lab(MemoryRemote())
        let lesson = try await a.seed()
        let file = a.home.deletingLastPathComponent().appendingPathComponent("讲义 01.txt")
        let bytes = Data(String(repeating: "作业材料 abc\r\n", count: 421).utf8)
        try bytes.write(to: file)
        _ = try await a.store.attach([file], lesson: lesson.id)
        let options = SyncOptions(gitThreshold: 1024)
        await wire.arm(.competingCommit)
        let writer = try await attach(a, wire, fast: true, options: options)
        let upload = await wire.events
        let put = try #require(upload.firstIndex(of: "storage-PUT"))
        let verify = try #require(upload.firstIndex(of: "storage-POST"))
        let commit = try #require(upload.firstIndex(of: "commit"))
        let branch = try #require(upload.firstIndex(of: "graph"))
        #expect(put < verify && verify < commit && commit < branch)
        #expect(upload.filter { $0 == "storage-PUT" }.count == 1)
        #expect(await wire.stale == 1)
        #expect(await wire.smallPushes == 0)
        let sent = try #require(try await a.store.cloudSummary().assets.first)
        let previous = try git.head()
        let originalPath = "content/" + sent.path
        let pointer = try LFSPointer(data: git.read(originalPath))
        #expect(pointer.oid == Digest.of(bytes))
        #expect(pointer.size == Int64(bytes.count))
        #expect(String(decoding: try git.read(".gitattributes"), as: UTF8.self).contains("filter=lfs"))
        let reader = try await attach(b, wire, fast: true, options: options)
        let entry = try #require(try await b.store.cloudSummary().assets.first)
        #expect(entry.id == sent.id)
        #expect(entry.availability == .remoteOnly)
        #expect(!(await wire.events.contains("storage-GET")))
        let path = try await reader.hydrate(entry.id)
        #expect(try Data(contentsOf: path) == bytes)
        #expect((await wire.events.filter { $0 == "storage-GET" }).count == 1)
        try await b.store.evictOriginal(entry.id)
        #expect(try await reader.synchronize().pending.isEmpty)
        #expect(try git.head() == previous)
        _ = try await reader.hydrate(entry.id)
        try await b.store.convertOriginal(entry.id, useLFS: false)
        _ = try await reader.synchronize()
        #expect(try git.read(originalPath) == bytes)
        #expect(try git.head() != previous)
        let after = try await writer.synchronize()
        #expect(after.assets.first?.id == entry.id)
        #expect(after.assets.first?.isLFS == false)
        #expect(try Data(contentsOf: a.root.appendingPathComponent(sent.path)) == bytes)
        try audit(git)
    }

    @Test func inboxPromotionWithLostReplyAndForwardHistoryRestore() async throws {
        let git = try IsolatedGit()
        let wire = LocalGitHubWire(git)
        let lab = try Lab(MemoryRemote())
        let coordinator = try await attach(lab, wire, fast: true)
        let origin = "inbox/练习材料.md"
        let input = Data("练习 1\n\n先自己尝试。".utf8)
        let arrival = try git.append(origin, bytes: input)
        let ready = try await coordinator.synchronize()
        #expect(ready.inbox.count == 1 && ready.binding?.confirmedCommit == arrival)
        let blob = try #require(ready.inbox[origin])
        let preview = try await coordinator.previewInbox(path: origin, version: blob)
        #expect(try Data(contentsOf: preview.url) == input)
        let claimed = try await coordinator.claim(ready.inbox)
        let claim = try #require(claimed.claims.first)
        #expect(claimed.inbox.isEmpty && claim.sourceCommit == arrival)
        await wire.arm(.loseResponse)
        await #expect(throws: CloudTransportError.network) {
            try await coordinator.promote(claim, to: .newCourse(course: "新课", unit: "第一章", lesson: "练习"))
        }
        let accepted = try git.head()
        let resumed = reopen(lab, wire, fast: true)
        let done = try await resumed.synchronize()
        #expect(done.claims.isEmpty && done.inbox.isEmpty)
        #expect(try git.head() == accepted)
        #expect(await wire.pushes == 2)
        let receipt = try git.string(["ls-tree", "-r", "--name-only", "HEAD", "sync/intake"])
        #expect(receipt.split(separator: "\n").count == 1)
        let lesson = try await lab.current()
        #expect(try await lab.store.scan().catalog.lessons.count == 1)
        // Like the native confirmation action, materialize the one required
        // source before moving a restorable lesson to the local trash.
        let original = try #require(done.assets.first)
        #expect(original.availability == .remoteOnly)
        await #expect(throws: SyncIssue.waitingForDownload([original.path])) {
            try await lab.store.trash([lesson.id])
        }
        #expect(try git.head() == accepted)
        let file = try await resumed.hydrate(original.id)
        #expect(try Data(contentsOf: file) == input)
        _ = try await lab.store.trash([lesson.id])
        _ = try await resumed.synchronize()
        let deleted = try git.head()
        #expect(try await lab.store.scan().catalog.lessons.isEmpty)
        let history = try await resumed.previewHistory(accepted)
        let entry = try #require(history.versions.first { $0.id == lesson.id })
        _ = try await resumed.restore(history, version: entry)
        #expect(try git.string(["rev-parse", "HEAD^"]) == deleted)
        #expect(try await lab.current().id == lesson.id)
        #expect(try git.string(["ls-tree", "-r", "--name-only", "HEAD", "sync/intake"]) == receipt)
        let second = try git.append(origin, bytes: input)
        let repeated = try await resumed.synchronize()
        let next = try await resumed.claim(repeated.inbox)
        #expect(next.claims.first?.sourceCommit == second)
        #expect(next.claims.first?.id != claim.id)
        try audit(git)
    }
}
#endif
