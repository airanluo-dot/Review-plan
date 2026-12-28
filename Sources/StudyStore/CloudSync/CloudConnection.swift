import Foundation
import StudyCore

public struct CloudCandidate: Sendable, Identifiable {
    public var id: Int64 { repository.id }
    public let repository: GitHubVaultRepository
    public let manifest: VaultManifest?
    public let explanation: String?
    public var eligible: Bool { manifest != nil && explanation == nil }
}

public struct CloudDirectory: Sendable {
    public enum Access: Sendable, Equatable {
        case notInstalled, suspended, missingContentsPermission, noAuthorizedRepositories
        case noMatchingVault, available
    }

    public let installations: [CloudInstallation]
    public let repositories: [CloudCandidate]

    public var access: Access {
        guard !installations.isEmpty else { return .notInstalled }
        let active = installations.filter { !$0.suspended }
        guard !active.isEmpty else { return .suspended }
        guard active.contains(where: { ["read", "write"].contains($0.contents) }) else {
            return .missingContentsPermission
        }
        guard !repositories.isEmpty else { return .noAuthorizedRepositories }
        return repositories.contains(where: \.eligible) ? .available : .noMatchingVault
    }
}

/// Minimal identity evidence for duplicate vault IDs. Discovery includes
/// authorized forks even when they have never been opened. Saved bindings
/// remain comparable when the external volume itself is unavailable.
public struct CloudVaultReference: Sendable {
    let vault: UUID
    let repository: Int64
    let user: Int64
    let authority: String?
    let name: String

    public init(_ binding: CloudBinding) {
        vault = binding.key.vaultID
        repository = binding.key.repositoryID
        user = binding.key.userID
        authority = binding.credentialContext
        name = binding.repository.fullName
    }

    public init?(_ item: CloudCandidate) {
        guard item.eligible, let manifest = item.manifest else { return nil }
        vault = manifest.vaultId
        repository = item.repository.id
        user = item.repository.userID
        authority = nil
        name = item.repository.fullName
    }

    /// Read only the app-owned binding. Do not resolve a security-scoped
    /// bookmark, rescan a course folder, or open another user's account.
    public static func saved(in privateDirectory: URL) -> Self? {
        guard let binding = try? CloudFiles(home: privateDirectory).binding() else { return nil }
        return .init(binding)
    }
}

public struct CloudPreview: Sendable, Identifiable {
    public var id: UUID { binding.id }
    public let binding: CloudBinding
    public let commit: String
    public let localFiles: [String]
    public let remoteFiles: [String]
    public let localBytes: Int64
    public let remoteBytes: Int64
    public let conflicts: [VaultConflict]
    public let localLessons: Int
    public let remoteLessons: Int
    public let remoteAssets: Int
    public let uploadEstimate: Int64
    public let containsPrivateState: Bool
    public let duplicateRepositories: [String]
    public let unfinishedPublication: PublicationReview?
    public let pendingChoice: Bool
    public var reviewOnly: Bool { unfinishedPublication != nil || pendingChoice }
    public var rechecking: Bool { resetFrom != nil }
    public var needsNewBaseline: Bool { resetFrom?.confirmedCommit != nil && continuation == nil }
    public var reducingScope: Bool {
        resetFrom.map { binding.personal.excludesFields(previously: $0.personal) } ?? false
    }
    public let excludedPendingCount: Int
    let continuation: CloudCheckpoint?
    let local: VaultBlob
    let remote: VaultBlob
    let remoteTree: String
    let assets: CloudAssets
    let stamps: [String: Stamp]
    let libraryScope: LibraryScope
    let personal: Personal
    let resetFrom: CloudBinding?
}

public struct IncompleteCreation: Sendable, Identifiable {
    public var id: UUID { request.id }
    public let request: CloudCreation
    public let confirmedRepositoryID: Int64?
    public let submittedManifest: Bool
}

private struct PendingCreation: Codable {
    let request: CloudCreation
    let userID: Int64
    let context: String
    let manifest: VaultManifest
    var repository: GitHubVaultRepository?
    var initialHead: String?
    var tree: String?
    var commit: String?
    var submitted = false
}

public struct CloudCoordinator: Sendable {
    public let library: Library
    public let userID: Int64
    public let context: String
    let transport: any CloudTransport
    let fastPath: Bool
    let progress: CloudProgressHandler

    public init(
        library: Library, transport: any CloudTransport, userID: Int64, credentialContext: String,
        enableVerifiedFastPath: Bool = false, progress: @escaping CloudProgressHandler = { _ in }
    ) {
        self.library = library
        self.userID = userID
        self.context = credentialContext
        self.transport = transport
        self.fastPath = enableVerifiedFastPath
        self.progress = progress
    }

    var home: URL { library.home }
    var files: CloudFiles { .init(home: home) }
    var journal: Journal { .init(root: library.root, home: home) }

    func reader(_ binding: CloudBinding, repo: GitHubVaultRepository? = nil) -> CloudReader {
        .init(
            transport: transport, objects: .init(home: home, namespace: binding.id),
            repository: repo ?? binding.repository, budget: binding.options.budget, progress: progress)
    }

    func active(
        _ expected: CloudBinding? = nil, allowedPaused: Bool = false,
        honorRateLimit: Bool = true
    ) throws -> CloudBinding {
        try Task.checkCancellation()
        return try journal.locked {
            guard let binding = try files.binding() else { throw SyncIssue.unbound }
            guard binding.key.userID == userID, context == binding.credentialContext,
                expected == nil || (binding.id == expected?.id && binding.key == expected?.key)
            else { throw CloudTransportError.identityChanged }
            guard allowedPaused || (!binding.paused && !binding.disconnected) else { throw SyncIssue.paused }
            if let expected {
                guard binding.connectionRevision == expected.connectionRevision,
                    binding.options == expected.options
                else { throw SyncIssue.changed }
            }
            if honorRateLimit, let deadline = binding.retryAfter, deadline > Date() {
                throw CloudTransportError.rateLimited(until: deadline)
            }
            return binding
        }
    }

    func verified(_ repository: GitHubVaultRepository) async throws -> GitHubVaultRepository {
        guard userID > 0, repository.userID == userID, !context.isEmpty else {
            throw CloudTransportError.identityChanged
        }
        let current = try await transport.authorize(repository)
        guard current.userID == userID, current.id == repository.id, current.nodeID == repository.nodeID,
            current.installationID == repository.installationID
        else { throw CloudTransportError.identityChanged }
        guard current.visibility == repository.visibility else { throw CloudTransportError.visibilityChanged }
        guard current.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
        return current
    }

    func namespace(for repository: GitHubVaultRepository, branch: String) throws -> UUID {
        let path = "Cloud/Previews/\(previewRoute(for: repository, branch: branch)).json"
        return try journal.locked {
            if let value = try FileTree.value(path, root: home) {
                return try JSONDecoder().decode(UUID.self, from: value)
            }
            let id = UUID()
            try FileTree.write(CloudFiles.encode(id), path: path, root: home)
            return id
        }
    }

    public func discover() async throws -> CloudDirectory {
        try await DownloadPurpose.$current.withValue(.preview) {
            try await self.loadDirectory()
        }
    }

    private func loadDirectory() async throws -> CloudDirectory {
        let directory = try await transport.discover()
        let eligible = Set(directory.installations.filter { !$0.suspended }.map(\.id))
        var rows = [CloudCandidate]()
        for repository in directory.repositories {
            try Task.checkCancellation()
            guard repository.userID == userID, eligible.contains(repository.installationID) else {
                throw CloudTransportError.identityChanged
            }
            do {
                guard repository.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
                let id = try namespace(for: repository, branch: repository.defaultBranch)
                let loader = CloudReader(
                    transport: transport, objects: .init(home: home, namespace: id),
                    repository: repository, budget: .init(), progress: progress)
                let head = try await loader.head(repository.defaultBranch)
                let (_, listing) = try await loader.listing(head.oid)
                let manifest = try await loader.manifest(listing)
                rows.append(.init(repository: repository, manifest: manifest, explanation: nil))
            } catch is CancellationError { throw CancellationError() } catch CloudTransportError.rateLimited(
                let date)
            { throw CloudTransportError.rateLimited(until: date) } catch CloudTransportError.unauthorized {
                throw CloudTransportError.unauthorized
            } catch {
                rows.append(.init(repository: repository, manifest: nil, explanation: error.localizedDescription))
            }
        }
        return .init(installations: directory.installations, repositories: rows)
    }

    private func creationPath(_ name: String) -> String {
        let key = Digest.of(Data("\(userID)/\(context)/\(name.lowercased())".utf8))
        return "Cloud/Creating/\(key).json"
    }

    /// Show attempts only to the numeric user and deployment that started
    /// them. No GET or POST is made merely by reopening the connector.
    public func unfinishedCreations() async throws -> [IncompleteCreation] {
        let directory = home.appendingPathComponent("Cloud/Creating", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        try FileTree.directory(directory)
        var output = [IncompleteCreation]()
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            guard name.hasSuffix(".json"), GitBlobHash.valid(String(name.dropLast(5)), length: 64) else { continue }
            let path = "Cloud/Creating/" + name
            guard let bytes = try FileTree.value(path, root: home),
                let pending = try? JSONDecoder().decode(PendingCreation.self, from: bytes),
                pending.userID == userID, pending.context == context,
                creationPath(pending.request.name) == path
            else { continue }
            output.append(
                .init(
                    request: pending.request, confirmedRepositoryID: pending.repository?.id,
                    submittedManifest: pending.submitted))
        }
        return output.sorted { $0.request.startedAt > $1.request.startedAt }
    }

    /// Explicitly forget the local attempt only. An already created remote
    /// repository is never claimed by name or removed by a cleanup action.
    public func forgetCreation(_ value: IncompleteCreation) async throws {
        let lease = try CloudLease(home, name: "create")
        defer { withExtendedLifetime(lease) {} }
        let path = creationPath(value.request.name)
        guard let bytes = try FileTree.value(path, root: home),
            let pending = try? JSONDecoder().decode(PendingCreation.self, from: bytes),
            pending.request == value.request, pending.userID == userID, pending.context == context,
            pending.repository?.id == value.confirmedRepositoryID, pending.submitted == value.submittedManifest
        else { throw SyncIssue.stalePreview }
        try FileTree.write(nil, path: path, root: home)
    }

    public func create(name: String, isPrivate: Bool = true) async throws -> GitHubVaultRepository {
        try await DownloadPurpose.$current.withValue(.preview) {
            try await self.initialize(name: name, isPrivate: isPrivate)
        }
    }

    private func initialize(name: String, isPrivate: Bool) async throws -> GitHubVaultRepository {
        let lease = try CloudLease(home, name: "create")
        defer { withExtendedLifetime(lease) {} }
        guard userID > 0, !context.isEmpty, !name.isEmpty,
            (try? GitHubSource(repository: "account/" + name)) != nil
        else { throw CloudTransportError.unsafeRoute }
        let path = creationPath(name)
        try Task.checkCancellation()
        var state: PendingCreation
        if let bytes = try FileTree.value(path, root: home) {
            state = try JSONDecoder().decode(PendingCreation.self, from: bytes)
            guard state.userID == userID, state.context == context, state.request.name == name,
                state.request.isPrivate == isPrivate
            else { throw CloudTransportError.identityChanged }
            if state.repository == nil {
                guard let repo = try await transport.recoverCreation(state.request) else {
                    throw CloudTransportError.creationUncertain
                }
                state.repository = repo
            }
        } else {
            state = PendingCreation(
                request: .init(name: name, isPrivate: isPrivate), userID: userID, context: context,
                manifest: .init(
                    displayName: name,
                    personalStatePolicy: isPrivate
                        ? "private-repository-only" : "disabled"))
            try FileTree.write(CloudFiles.encode(state), path: path, root: home)
            do { state.repository = try await transport.create(state.request) } catch CloudTransportError
                .nameConflict
            {
                try FileTree.write(nil, path: path, root: home)
                throw CloudTransportError.nameConflict
            }
        }
        func persist() throws { try FileTree.write(CloudFiles.encode(state), path: path, root: home) }
        try persist()
        guard let created = state.repository, created.isPrivate == isPrivate, created.userID == userID else {
            throw CloudTransportError.identityChanged
        }
        let repo = try await verified(created)
        guard repo.canWrite else { throw CloudTransportError.forbidden }
        let id = try namespace(for: repo, branch: repo.defaultBranch)
        let binding = try CloudBinding(
            id: id, repository: repo, manifest: state.manifest,
            branch: repo.defaultBranch, options: .init(), context: context)
        let reader = reader(binding)
        let current = try await reader.head(repo.defaultBranch)
        let (parent, listing) = try await reader.listing(current.oid)
        if listing.contains(where: { $0.path == VaultManifest.path }) {
            guard try await reader.manifest(listing) == state.manifest, let published = state.commit,
                try await transport.isAncestor(repo, ancestor: published, descendant: current.oid)
            else { throw CloudTransportError.creationUncertain }
        } else {
            guard !listing.isEmpty, listing.allSatisfy({ $0.path == "README.md" && $0.mode == "100644" }),
                state.initialHead == nil || state.initialHead == parent.oid
            else { throw SyncIssue.notInitialized }
            state.initialHead = parent.oid
            let ref = try reader.objects.store(state.manifest.encoded())
            let file = try reader.objects.url(ref)
            let change = CloudChange(path: VaultManifest.path, oid: ref.oid, file: file)
            if state.tree == nil {
                try await transport.uploadBlob(repo, file: file, oid: ref.oid, size: ref.size)
                state.tree = try await transport.createTree(repo, baseTree: parent.tree, changes: [change])
                try persist()
            }
            guard let tree = state.tree else { throw SyncIssue.notInitialized }
            if state.commit == nil {
                state.commit = try await transport.createCommit(
                    repo, parent: parent.oid, tree: tree,
                    batchID: state.request.id)
                try persist()
            }
            guard let commit = state.commit else { throw SyncIssue.notInitialized }
            let checked = try await verified(repo)
            guard checked.canWrite else { throw CloudTransportError.forbidden }
            state.submitted = true
            try persist()
            try await transport.publish(
                checked, branch: repo.defaultBranch, before: parent.oid, after: commit,
                batchID: state.request.id)
            let head = try await reader.head(repo.defaultBranch)
            guard try await transport.isAncestor(repo, ancestor: commit, descendant: head.oid) else {
                throw SyncIssue.notInitialized
            }
            let vault = try await reader.read(head, binding: binding)
            guard vault.index.manifest == state.manifest else { throw CloudTransportError.identityChanged }
        }
        try FileTree.write(nil, path: path, root: home)
        return repo
    }

    public func preview(
        _ repository: GitHubVaultRepository, branch: String, options: SyncOptions,
        resetBaseline: Bool = false, knownVaults: [CloudVaultReference] = []
    ) async throws -> CloudPreview {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try GitHubCloud.validate(repository, branch: branch)
        let previous = try journal.locked { try files.binding() }
        let current: GitHubVaultRepository
        if let previous {
            guard resetBaseline, previous.credentialContext == context,
                previous.key.branch.utf8.elementsEqual(branch.utf8)
            else { throw SyncIssue.changed }
            guard repository.userID == userID, previous.key.userID == userID,
                repository.id == previous.key.repositoryID
            else { throw CloudTransportError.identityChanged }
            if let retry = previous.retryAfter, retry > Date() {
                throw CloudTransportError.rateLimited(until: retry)
            }
            current = try await transport.authorize(repository)
            guard current.userID == userID, current.id == previous.key.repositoryID,
                current.nodeID == previous.repository.nodeID,
                current.installationID == previous.repository.installationID
            else { throw CloudTransportError.identityChanged }
        } else {
            current = try await verified(repository)
        }
        let unfinished = try previous.flatMap { owner in
            try files.batch(owner).map { PublicationReview($0, binding: owner) }
        }
        let namespace = try previous?.id ?? self.namespace(for: current, branch: branch)
        let objects = DiskVaultObjects(home: home, namespace: namespace)
        let incoming =
            previous == nil
            ? PreviewDownloads(
                account: previewAccount, route: previewRoute(for: current, branch: branch), depot: objects) : nil
        defer { incoming?.finish() }
        let reader = CloudReader(
            transport: transport, objects: objects, repository: current,
            budget: try options.validated().budget, progress: progress, previewDownloads: incoming)
        let remote = try await DownloadPurpose.$current.withValue(.preview) {
            try await AcceleratedDownload.$scope.withValue(namespace) {
                try await reader.read(reader.head(branch))
            }
        }
        var binding = try CloudBinding(
            id: namespace, repository: current, manifest: remote.index.manifest,
            branch: branch, options: options, context: context,
            deviceID: previous?.deviceID ?? UUID())
        if let previous { guard previous.key == binding.key else { throw CloudTransportError.identityChanged } }
        let continued = try await continuingCheckpoint(previous, proposed: binding, remote: remote, reader: reader)
        binding.confirmedCommit = continued?.commit
        binding.sequence = previous?.sequence ?? 0
        let capture = try await library.capture(
            previous ?? binding, initial: previous == nil,
            allowFrozen: resetBaseline, projecting: binding)
        let base = try continued.map { try objects.snapshot($0.base) }
        let seed = try continued.map { try objects.snapshot($0.working) }
        let local = try capture.project(
            objects: objects, seed: seed, base: base,
            manifestBlob: remote.snapshot.files[VaultManifest.path])
        let comparison = try reader.format.merge(
            base: base, local: local.snapshot, remote: remote.snapshot,
            remoteCommit: remote.head.oid, migratingAttachments: continued == nil,
            personalScope: binding.personal)
        let localIndex = try reader.format.validate(local.snapshot)
        let location = binding.manifest.contentRoot + "/"
        let localFiles = local.snapshot.files.keys.filter { $0.hasPrefix(location) }.sorted()
        let remoteFiles = remote.snapshot.files.keys.filter { $0.hasPrefix(location) }.sorted()
        let uploadBytes = comparison.candidate.files.reduce(Int64(0)) { sum, pair in
            sum + (remote.snapshot.files[pair.key] == pair.value ? 0 : pair.value.size)
        }
        let candidate = try reader.format.validate(comparison.candidate)
        let existing = Set(remote.index.attachments.values.compactMap { $0.storage.lfsOid })
        var newObjects = [String: Int64]()
        for item in candidate.attachments.values {
            if let oid = item.storage.lfsOid, !existing.contains(oid) { newObjects[oid] = item.byteLength }
        }
        let privateChanges = Set(comparison.candidate.files.keys).union(remote.snapshot.files.keys).contains {
            path in
            path.hasPrefix(binding.manifest.stateRoot + "/")
                && comparison.candidate.files[path] != remote.snapshot.files[path]
        }
        let duplicates = Set(
            knownVaults.compactMap { reference -> String? in
                guard reference.vault == binding.key.vaultID, reference.repository != binding.key.repositoryID
                else { return nil }
                guard reference.user == userID, reference.authority == nil || reference.authority == context
                else { return "另一账号的本机资料库" }
                return reference.name
            }
        ).sorted()
        return .init(
            binding: binding, commit: remote.head.oid, localFiles: localFiles, remoteFiles: remoteFiles,
            localBytes: localIndex.gitBytes + localIndex.lfsBytes,
            remoteBytes: remote.index.gitBytes + remote.index.lfsBytes,
            conflicts: comparison.conflicts, localLessons: capture.snapshot.catalog.lessons.count,
            remoteLessons: remote.index.entities.values.filter { $0.kind == "lesson" }.count,
            remoteAssets: remote.index.attachments.count,
            uploadEstimate: uploadBytes + newObjects.values.reduce(0, +),
            containsPrivateState: privateChanges, duplicateRepositories: duplicates,
            unfinishedPublication: unfinished, pendingChoice: capture.intent != nil,
            excludedPendingCount: try capture.excludedPendingChanges(previous: previous, files: files),
            continuation: continued,
            local: local.signature, remote: try objects.save(remote.snapshot), remoteTree: remote.commit.tree,
            assets: local.assets, stamps: capture.tree.stamps, libraryScope: capture.snapshot.libraryScope,
            personal: capture.snapshot.personal,
            resetFrom: previous)
    }

    /// The only entrance to bidirectional sync. No credentials or library
    /// binding is inferred from a previous read-only source.
    public func connect(
        _ preview: CloudPreview, confirmPublic: Bool = false, confirmDuplicate: Bool = false,
        confirmNewBaseline: Bool = false
    ) async throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        var binding = preview.binding
        guard try LibraryScope(root: library.root, home: home) == preview.libraryScope else {
            throw SyncIssue.stalePreview
        }
        guard !preview.reviewOnly, !preview.needsNewBaseline || confirmNewBaseline,
            binding.key.userID == userID, binding.credentialContext == context,
            binding.repository.isPrivate || confirmPublic,
            preview.duplicateRepositories.isEmpty || confirmDuplicate
        else { throw SyncIssue.reviewRequired }
        let repository = try await verified(binding.repository)
        let loader = reader(binding, repo: repository)
        guard try await loader.head(binding.key.branch).oid == preview.commit else { throw SyncIssue.stalePreview }
        let remote = try loader.objects.snapshot(preview.remote)
        let local = try loader.objects.snapshot(preview.local)
        try binding.check(remote.manifest(using: loader.objects))
        let captured = try await library.capture(
            preview.resetFrom ?? binding,
            initial: preview.resetFrom == nil, using: preview.assets, allowFrozen: preview.resetFrom != nil)
        guard captured.snapshot.libraryScope == preview.libraryScope, captured.tree.matchesStamps(preview.stamps),
            captured.snapshot.personal == preview.personal
        else {
            throw SyncIssue.stalePreview
        }
        try journal.locked {
            try captured.verify(library.root, files: files, allowInitial: preview.resetFrom == nil)
            var before = Files(), after = Files()
            if let old = preview.resetFrom {
                guard old.key == binding.key, old == captured.binding, try files.batch(old) == nil,
                    try files.intent(old) == nil
                else { throw SyncIssue.changed }
                binding.sequence = old.sequence
                for path in [CloudPaths.checkpoint, CloudPaths.decisions, CloudPaths.importIntent] {
                    before[path] = try files.bytes(path)
                }
                if let continued = preview.continuation {
                    guard continued.confirmed == captured.checkpoint?.confirmed,
                        continued.commit == captured.checkpoint?.commit
                    else { throw SyncIssue.stalePreview }
                    after[CloudPaths.checkpoint] = try CloudFiles.encode(continued)
                } else if let conflicts = captured.checkpoint?.conflicts, !conflicts.isEmpty {
                    var retained = try files.get([VaultConflict].self, CloudPaths.preserved) ?? []
                    let existing = Set(retained.map(\.id))
                    retained.insert(contentsOf: conflicts.filter { !existing.contains($0.id) }, at: 0)
                    before[CloudPaths.preserved] = try files.bytes(CloudPaths.preserved)
                    after[CloudPaths.preserved] = try CloudFiles.encode(retained)
                }
            }
            before[CloudPaths.assets] = try files.bytes(CloudPaths.assets)
            after[CloudPaths.assets] = try CloudFiles.encode(preview.assets)
            let entries = local.files.compactMap { path, blob -> CloudMutation.Entry? in
                guard remote.files[path] != blob, path != VaultManifest.path else { return nil }
                return .init(path: path, entities: [], before: nil, after: blob.oid, size: blob.size, object: blob)
            }
            if preview.continuation == nil {
                binding.reviewedRemote = .init(
                    version: 1, key: binding.key, commit: preview.commit,
                    tree: preview.remoteTree, reference: preview.remote)
            }
            try files.enqueue(entries, kind: .migration, binding: &binding, before: &before, after: &after)
            try journal.commit(title: "连接 GitHub 资料库", before: before, after: after, recordSync: false)
        }
    }
}
