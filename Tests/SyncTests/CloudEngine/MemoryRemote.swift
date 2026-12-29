#if SWIFT_PACKAGE || (DEBUG && REVIEWPLAN_SYNC_UI)
import Foundation
import StudyCore
#if SWIFT_PACKAGE && !REVIEWPLAN_SYNC_UI
import Testing
@testable import StudyStore
#else
import StudyStore
#endif

/// Two independent disk libraries talk to a shared, deterministic object graph.
/// Branch writes reject stale parents even when the expected commit is ahead.
actor MemoryRemote: CloudTransport {
    static let repo = GitHubVaultRepository(
        id: 42, nodeID: "R_fixture", installationID: 7, userID: 71,
        owner: "student", name: "review", defaultBranch: "main", visibility: "private", canWrite: true,
        hashAlgorithm: "sha1")
    var repository = repo
    private var discovered: CloudDiscovery?
    func offer(_ result: CloudDiscovery) { discovered = result }
    var objects = [String: Data]()
    var generated = [String: @Sendable () -> Data]()
    var revisions = [String: CloudCommit]()
    var listings = [String: [String: VaultBlob]]()
    var lfs = [String: Data]()
    var current = ""
    var accepted = 0, rejected = 0, reads = 0, fast = 0, uploaded = 0, lfsUploads = 0, authorizations = 0
    var requests = [String]()
    var beforeSubmit: (@Sendable () async throws -> Void)?
    var afterSubmit: (@Sendable () async throws -> Void)?
    var beforeDownload: (@Sendable (String) async throws -> Void)?
    private var authorizationHook: (@Sendable () async throws -> Void)?
    func onAuthorize(_ hook: @escaping @Sendable () async throws -> Void) { authorizationHook = hook }
    var failingRead: String?
    var simulateCreationLoss = false
    var creation: CloudCreation?
    private(set) var creationPosts = 0
    private var refuseCreation = false
    func denyNextCreation() { refuseCreation = true }
    var failingLFS = false
    var lfsDenial: CloudTransportError?
    var afterLFSDenial: CloudTransportError?
    private var authorizationError: CloudTransportError?

    func refuseLFS(_ issue: CloudTransportError?, ordinaryGit: CloudTransportError? = nil) {
        lfsDenial = issue
        afterLFSDenial = ordinaryGit
        authorizationError = nil
    }
    var respondWithBadOriginal = false
    var abortCommit = false
    var offline = false
    var invisible = false
    var updateSequence = [String]()
    private(set) var requestedTrees = [String]()
    private(set) var ancestryCalls = 0

    func setup(_ files: Files, repo: GitHubVaultRepository = MemoryRemote.repo) {
        repository = repo
        move(files)
    }

    func tweak(visibility: String = "private", id: Int64 = 42, name: String = "review", canWrite: Bool = true) {
        repository = .init(
            id: id, nodeID: id == 42 ? "R_fixture" : "R_other", installationID: 7, userID: 71,
            owner: "student", name: name, defaultBranch: "main", visibility: visibility, canWrite: canWrite,
            hashAlgorithm: "sha1")
    }
    func before(_ hook: (@Sendable () async throws -> Void)?) { beforeSubmit = hook }
    func after(_ hook: (@Sendable () async throws -> Void)?) { afterSubmit = hook }
    func observeDownloads(_ hook: (@Sendable (String) async throws -> Void)?) { beforeDownload = hook }
    func failRead(_ value: String?) { failingRead = value }
    func loseCreation() { simulateCreationLoss = true }
    func rejectLFS(_ value: Bool) { failingLFS = value }
    func corrupt(_ value: Bool) { respondWithBadOriginal = value }
    func skipPublishOnce() { abortCommit = true }
    func connectivity(_ online: Bool) { offline = !online }
    func hidden(_ hide: Bool) { invisible = hide }
    func reset(to oid: String) { current = oid }

    func visible() -> Files {
        guard let commit = revisions[current] else { return [:] }
        return listings[commit.tree]?.compactMapValues { objects[$0.oid] } ?? [:]
    }
    func move(_ files: Files) {
        let entries = files.mapValues { bytes -> VaultBlob in
            let oid = GitBlobHash.oid(bytes)
            objects[oid] = bytes
            return VaultBlob(oid: oid, size: Int64(bytes.count))
        }
        let tree = GitBlobHash.oid(Data("tree \(listings.count)".utf8))
        listings[tree] = entries
        let oid = GitBlobHash.oid(Data("commit \(revisions.count)".utf8))
        revisions[oid] = .init(oid: oid, tree: tree, parents: current.isEmpty ? [] : [current], message: "web")
        current = oid
    }
    func edit(_ path: String, _ data: Data?) {
        var files = visible()
        files[path] = data
        move(files)
    }
    func editBlock(_ path: String, from: String, to: String) throws {
        guard let bytes = visible()[path], let original = String(data: bytes, encoding: .utf8),
            original.contains(from)
        else { throw CloudTransportError.invalidObject }
        edit(path, Data(original.replacingOccurrences(of: from, with: to).utf8))
    }
    func locate(_ oid: String) throws -> CloudCommit {
        guard let result = revisions[oid] else { throw CloudTransportError.notFound }
        return result
    }
    func discover() throws -> CloudDiscovery {
        if offline { throw CloudTransportError.offline }
        if let discovered { return discovered }
        return .init(
            installations: [
                .init(
                    id: 7, account: "student", selection: "selected", suspended: false,
                    contents: "write")
            ], repositories: [repository])
    }
    func authorize(_ repo: GitHubVaultRepository) async throws -> GitHubVaultRepository {
        authorizations += 1
        let hook = authorizationHook
        authorizationHook = nil
        try await hook?()
        if let authorizationError { throw authorizationError }
        if offline { throw CloudTransportError.offline }
        if invisible { throw CloudTransportError.notFound }
        return repository
    }
    func create(_ request: CloudCreation) throws -> GitHubVaultRepository {
        creationPosts += 1
        guard creation == nil else { throw CloudTransportError.nameConflict }
        creation = request
        tweak(visibility: request.isPrivate ? "private" : "public", name: request.name)
        move(["README.md": Data("test".utf8)])
        if simulateCreationLoss { throw CloudTransportError.creationUncertain }
        return repository
    }
    func create(
        _ request: CloudCreation, recording: @escaping @Sendable (CloudCreationEvent) throws -> Void
    ) throws -> GitHubVaultRepository {
        try recording(.submitting)
        if refuseCreation {
            creationPosts += 1
            refuseCreation = false
            try recording(.rejected(.permission))
            throw CloudTransportError.creationPermission
        }
        return try create(request)
    }
    func recoverCreation(_ request: CloudCreation) -> GitHubVaultRepository? {
        request == creation ? repository : nil
    }
    func hasOnlyInitialBranch(_ repo: GitHubVaultRepository, head: String?) -> Bool {
        repo == repository && (head == nil ? current.isEmpty : head == current)
    }
    func publishFirstManifest(_ repo: GitHubVaultRepository, manifest: VaultManifest) throws -> String {
        guard repo == repository, current.isEmpty, repository.canWrite else { throw SyncIssue.stalePreview }
        move([VaultManifest.path: try manifest.encoded()])
        accepted += 1
        return current
    }
    #if REVIEWPLAN_SYNC_UI
    private var previewBranches = [String: String]()
    func addPreviewBranch(_ name: String, manifest: VaultManifest) throws {
        let primary = current
        defer { current = primary }
        edit(VaultManifest.path, try manifest.encoded())
        previewBranches[name] = current
    }
    #endif

    func head(_ repo: GitHubVaultRepository, branch: String, etag: String?) throws -> CloudHead? {
        #if REVIEWPLAN_SYNC_UI
        if !offline, let head = previewBranches[branch] {
            requests.append("HEAD")
            return etag == head ? nil : CloudHead(oid: head, etag: head)
        }
        #endif
        guard !offline, !current.isEmpty, branch == "main" else { throw CloudTransportError.notFound }
        requests.append("HEAD")
        return etag == current ? nil : CloudHead(oid: current, etag: current)
    }
    func commit(_ repo: GitHubVaultRepository, oid: String) throws -> CloudCommit { try locate(oid) }
    func history(_ repo: GitHubVaultRepository, branch: String, page: Int) throws -> [CloudCommit] {
        var history = [CloudCommit]()
        var cursor: String? = current
        while let oid = cursor {
            let value = try locate(oid)
            history.append(value)
            cursor = value.parents.first
        }
        return Array(history.dropFirst((page - 1) * 100).prefix(100))
    }
    func tree(_ repo: GitHubVaultRepository, oid: String) throws -> [CloudFile] {
        requestedTrees.append(oid)
        guard let refs = listings[oid] else { throw CloudTransportError.notFound }
        return refs.map { .init(path: $0.key, oid: $0.value.oid, size: $0.value.size) }
    }
    func downloadBlob(_ repo: GitHubVaultRepository, oid: String, size: Int64, to: URL) async throws {
        reads += 1
        try await beforeDownload?(oid)
        guard let bytes = objects[oid] ?? generated[oid]?(), bytes.count == size else {
            throw CloudTransportError.invalidObject
        }
        if oid == failingRead { throw CloudTransportError.offline }
        try (respondWithBadOriginal ? Data("bad".utf8) : bytes).write(to: to, options: .withoutOverwriting)
    }
    func isAncestor(_ repo: GitHubVaultRepository, ancestor: String, descendant: String) -> Bool {
        ancestryCalls += 1
        var cursor: String? = descendant
        while let oid = cursor {
            if oid == ancestor { return true }
            cursor = revisions[oid]?.parents.first
        }
        return false
    }
    func uploadBlob(_ repo: GitHubVaultRepository, file: URL, oid: String, size: Int64) throws {
        let data = try Data(contentsOf: file)
        guard GitBlobHash.oid(data) == oid, data.count == size else { throw CloudTransportError.invalidObject }
        uploaded += 1
        objects[oid] = data
        requests.append("blob")
    }
    func createTree(_ repo: GitHubVaultRepository, baseTree: String, changes: [CloudChange]) throws -> String {
        guard var entries = listings[baseTree] else { throw CloudTransportError.notFound }
        for change in changes {
            if let oid = change.oid {
                guard let bytes = objects[oid] else { throw CloudTransportError.invalidObject }
                entries[change.path] = VaultBlob(oid: oid, size: Int64(bytes.count))
            } else {
                entries[change.path] = nil
            }
        }
        let tree = GitBlobHash.oid(Data("tree \(listings.count)".utf8))
        listings[tree] = entries
        requests.append("tree")
        return tree
    }
    func createCommit(_ repo: GitHubVaultRepository, parent: String, tree: String, batchID: UUID) throws -> String {
        let oid = GitBlobHash.oid(Data("commit \(revisions.count)".utf8))
        revisions[oid] = .init(oid: oid, tree: tree, parents: [parent], message: batchID.uuidString)
        requests.append("commit")
        return oid
    }
    func publish(_ repo: GitHubVaultRepository, branch: String, before: String, after: String, batchID: UUID)
        async throws
    {
        requests.append("updateRefs")
        if abortCommit { abortCommit = false; throw CloudTransportError.network }
        let hook = beforeSubmit
        beforeSubmit = nil
        try await hook?()
        guard before == current, try locate(after).parents == [before] else {
            rejected += 1
            throw CloudTransportError.headMoved
        }
        current = after
        accepted += 1
        updateSequence.append(after)
        let done = afterSubmit
        afterSubmit = nil
        try await done?()
    }
    func publishSmall(
        _ repo: GitHubVaultRepository, branch: String, before: String, changes: [CloudChange],
        batchID: UUID
    ) async throws -> String {
        fast += 1
        for change in changes {
            if let file = change.file, let oid = change.oid { objects[oid] = try Data(contentsOf: file) }
        }
        let tree = try createTree(repo, baseTree: locate(before).tree, changes: changes)
        let oid = try createCommit(repo, parent: before, tree: tree, batchID: batchID)
        try await publish(repo, branch: branch, before: before, after: oid, batchID: batchID)
        return oid
    }
    func findPublished(
        _ repo: GitHubVaultRepository, before: String, head: String, changes: [CloudChange],
        batchID: UUID
    ) throws -> String? {
        for result in revisions.values where result.message == batchID.uuidString && result.parents == [before] {
            guard isAncestor(repo, ancestor: result.oid, descendant: head) else { continue }
            guard changes.allSatisfy({ listings[result.tree]?[$0.path]?.oid == $0.oid }) else {
                throw CloudTransportError.historyUnknown
            }
            return result.oid
        }
        return nil
    }
    func uploadLFS(_ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, file: URL) throws
        -> LFSUploadEvidence
    {
        if let lfsDenial { authorizationError = afterLFSDenial; throw lfsDenial }
        if failingLFS { throw CloudTransportError.lfsQuota }
        requests.append("lfs")
        if lfs[pointer.oid] != nil { return .alreadyPresent }
        let bytes = try Data(contentsOf: file)
        guard bytes.count == pointer.size, Digest.of(bytes) == pointer.oid else {
            throw CloudTransportError.invalidPointer
        }
        lfs[pointer.oid] = bytes
        lfsUploads += 1
        return .verifyCompleted
    }
    func downloadLFS(_ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, to: URL) async throws {
        try await beforeDownload?(pointer.oid)
        if let lfsDenial { authorizationError = afterLFSDenial; throw lfsDenial }
        guard let bytes = lfs[pointer.oid], !failingLFS else { throw CloudTransportError.lfsUnavailable }
        try (respondWithBadOriginal ? Data("damaged".utf8) : bytes).write(to: to, options: .withoutOverwriting)
    }
}

#if SWIFT_PACKAGE && !REVIEWPLAN_SYNC_UI
final class Lab: @unchecked Sendable {
    let root: URL
    let home: URL
    let store: Library
    let hub: MemoryRemote
    let coordinator: CloudCoordinator

    init(_ hub: MemoryRemote, fast: Bool = false) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = folder.appendingPathComponent("Content")
        home = folder.appendingPathComponent("Private")
        try FileTree.ensure(root)
        store = Library(root: root, home: home)
        self.hub = hub
        coordinator = CloudCoordinator(
            library: store, transport: hub, userID: 71, credentialContext: "test-scope",
            enableVerifiedFastPath: fast)
    }
    deinit { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

    func connect(options: SyncOptions = .init(), publicAllowed: Bool = false) async throws {
        let preview = try await coordinator.preview(hub.repository, branch: "main", options: options)
        try await coordinator.connect(preview, confirmPublic: publicAllowed)
        try await coordinator.synchronize()
    }
    @discardableResult
    func seed(_ name: String = "我的课程") async throws -> Lesson {
        let course = UUID(), unit = UUID(), lesson = UUID()
        try await store.create(.course, title: name, id: course)
        try await store.create(.unit(course: course), title: "第一章", id: unit)
        let value = try await store.create(.lesson(unit: unit), title: "课堂", id: lesson)
        return try #require(value.catalog.lessons.first { $0.id == lesson })
    }
    func edit(_ lesson: Lesson, _ text: String, index: Int = 0) async throws {
        let module = try #require(lesson.modules.first)
        let value = module.blocks[index]
        _ = try await store.edit(module: module.id, block: value.id, expected: value.text, text: text)
    }
    func current() async throws -> Lesson { try #require(try await store.scan().catalog.lessons.first) }
    func reopen(fast: Bool = false) -> CloudCoordinator {
        .init(
            library: Library(root: root, home: home), transport: hub, userID: 71,
            credentialContext: "test-scope", enableVerifiedFastPath: fast)
    }
}

func emptyVault() throws -> Files {
    [VaultManifest.path: try VaultManifest(displayName: "隔离资料").encoded(), "README.md": Data("ignored".utf8)]
}

#endif
#endif
