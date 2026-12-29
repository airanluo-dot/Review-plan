#if DEBUG && REVIEWPLAN_SYNC_UI
import Foundation
import StudyCore
import StudyStore

/// Compiled only for script/test_sync_ui.sh. No credentials, callback or
/// network requests. The same on-disk implementation and native views are used.
@MainActor enum CloudFixture {
    static let remote = MemoryRemote()
    private static var installed = false
    private static var pendingSecond: LibraryLocation?
    private static var editedDuringComposition = false
    static func takeInitialLibrary() -> LibraryLocation {
        if installed, let next = pendingSecond {
            pendingSecond = nil
            return next
        }
        return .personal
    }

    static func didBeginComposition(_ model: CloudModel) {
        guard mode == "ime", !editedDuringComposition else { return }
        editedDuringComposition = true
        Task {
            do {
                try await remote.editBlock(
                    "content/示例课程/示例单元/示例课次/同步测试文档.md",
                    from: "第二版", to: "另一台设备的")
                model.signal(.event)
            } catch { model.problem = error.localizedDescription }
        }
    }
    static let connectorModes: Set<String> = [
        "connect", "create", "uninstalled", "unselected", "fork", "public", "creationLost",
    ]

    static var mode: String? {
        guard LibraryLocation.profile.hasPrefix("Tests-"),
            let value = ProcessInfo.processInfo.environment["REVIEW_PLAN_CLOUD_FIXTURE"],
            connectorModes.contains(value)
                || ["ready", "conflict", "ime", "paired", "offline", "revoked", "quitDelay"].contains(value)
        else { return nil }
        return value
    }
    static func service(_ library: Library, progress: @escaping CloudProgressHandler = { _ in }) -> CloudCoordinator
    {
        CloudCoordinator(
            library: library, transport: remote, userID: MemoryRemote.repo.userID,
            credentialContext: "isolated-ui", progress: progress)
    }

    static func install(_ mode: String) async throws {
        guard !installed else { return }
        installed = true
        guard mode != "create" else { return }
        let installation = CloudInstallation(
            id: 7, account: "student", selection: "selected", suspended: false,
            contents: "write")
        if mode == "uninstalled" || mode == "unselected" {
            await remote.offer(.init(installations: mode == "uninstalled" ? [] : [installation], repositories: []))
            return
        }
        if mode == "creationLost" {
            await remote.loseCreation()
            let target = try LibraryLocation.personal.open()
            do {
                _ = try await service(target.library).create(name: "resume-course"); throw SyncIssue.changed
            } catch CloudTransportError.creationUncertain { return }
        }
        let course = UUID(), unit = UUID(), lesson = UUID(), block = UUID(), module = UUID()
        let manifest = VaultManifest(displayName: "学习资料库")
        let path = "content/示例课程/示例单元/示例课次/"
        let text = try Markdown.make(
            header: Header(id: module, title: "同步测试文档", kind: "text"),
            blocks: [(block, "第一版课堂笔记\n\n[查看原件](附件/示例原件.txt)")])
        let original = Data("这是本机验收用的合成原件。".utf8)
        let asset = VaultAttachment(
            attachmentId: UUID(), relativePath: "附件/示例原件.txt", byteLength: Int64(original.count),
            mediaType: "text/plain", sha256: Digest.of(original), storage: .git(GitBlobHash.oid(original)))
        let doc = path + "同步测试文档.md"
        try await remote.setup([
            VaultManifest.path: manifest.encoded(),
            "README.md": Data("Unmanaged".utf8),
            "content/示例课程/review.json": Header(id: course).encoded(),
            "content/示例课程/示例单元/review.json": Header(id: unit).encoded(),
            path + "review.json": Header(id: lesson).encoded(),
            doc: Data(text.utf8),
            path + asset.relativePath: original,
            manifest.registryPath(lesson): VaultRegistry(lessonId: lesson, attachments: [asset]).encoded(),
            "inbox/网页上传.txt": Data("合成转录。绝不上传真实课堂资料。".utf8),
        ])
        try await remote.editBlock(doc, from: "第一版课堂笔记", to: "第二版课堂笔记")
        if mode == "connect" {
            var restricted = manifest
            restricted.personalStatePolicy = "disabled"
            try await remote.addPreviewBranch("lessons-only", manifest: restricted)
        }
        if mode == "public" { await remote.tweak(visibility: "public") }
        if mode == "fork" {
            let duplicate = GitHubVaultRepository(
                id: 75, nodeID: "R_second", installationID: 7, userID: 71,
                owner: "student", name: "course-copy", defaultBranch: "main", visibility: "private",
                canWrite: true, hashAlgorithm: "sha1")
            await remote.offer(.init(installations: [installation], repositories: [MemoryRemote.repo, duplicate]))
        }
        guard !connectorModes.contains(mode) else { return }
        let access = try LibraryLocation.personal.open()
        let engine = service(access.library)
        let policy = SyncOptions(automatic: mode == "paired" || mode == "ime", events: false)
        let plan = try await engine.preview(MemoryRemote.repo, branch: "main", options: policy)
        try await engine.connect(plan)
        try await engine.synchronize()
        if mode == "paired" {
            let secondary = LibraryLocation.newManaged(named: "同步验收乙")
            let second = try secondary.open()
            try secondary.persist(root: second.library.root)
            let other = service(second.library)
            let preview = try await other.preview(MemoryRemote.repo, branch: "main", options: policy)
            try await other.connect(preview)
            try await other.synchronize()
            pendingSecond = secondary
            _ = CloudCenter.shared.attach(second)
        }
        if mode == "offline" || mode == "revoked" || mode == "quitDelay" {
            var note = ProgressEntry()
            note.note = "离线测试备注"
            _ = try await access.library.record(lesson, expected: .init(), value: note)
            if mode == "quitDelay" {
                await remote.before { try await Task.sleep(for: .seconds(75)) }
            } else if mode == "offline" {
                await remote.connectivity(false)
            } else {
                await remote.hidden(true)
            }
        }
        if mode == "conflict" {
            let value = try await access.library.scan()
            guard let current = value.catalog.lessons.first?.blocks.first else { throw SyncIssue.changed }
            _ = try await access.library.edit(
                module: module, block: block, expected: current.text,
                text: current.text.replacingOccurrences(of: "第二版", with: "本机"))
            try await remote.editBlock(doc, from: "第二版", to: "云端")
            try await engine.synchronize()
        }
    }
}
#endif
