import Foundation
import StudyCore

struct PinnedVault: Sendable {
    let head: CloudHead
    let commit: CloudCommit
    let snapshot: VaultSnapshot
    let index: VaultIndex
}

/// REST compare is used only for ancestry, never as a list of changed files.
/// The tree, its names, and all eagerly read data belong to a single commit.
struct CloudReader: Sendable {
    let transport: any CloudTransport
    let objects: DiskVaultObjects
    let repository: GitHubVaultRepository
    let budget: VaultBudget
    let progress: CloudProgressHandler
    var previewDownloads: PreviewDownloads? = nil

    var format: VaultFormat { .init(objects: objects, budget: budget) }

    func head(_ branch: String) async throws -> CloudHead {
        guard let value = try await transport.head(repository, branch: branch, etag: nil),
            GitBlobHash.valid(value.oid)
        else { throw CloudTransportError.invalidResponse }
        return value
    }

    func listing(_ oid: String) async throws -> (CloudCommit, [CloudFile]) {
        let commit = try await transport.commit(repository, oid: oid)
        guard commit.oid == oid, GitBlobHash.valid(commit.tree) else { throw CloudTransportError.invalidObject }
        let files = try await transport.tree(repository, oid: commit.tree)
        return (commit, files)
    }

    func manifest(_ files: [CloudFile]) async throws -> VaultManifest {
        let matches = files.filter { ContentPath.key($0.path) == ContentPath.key(VaultManifest.path) }
        guard let entry = matches.first else { throw SyncIssue.noManifest }
        guard matches.count == 1, entry.path == VaultManifest.path, entry.mode == "100644",
            entry.size > 0, entry.size <= budget.maxTextBytes
        else { throw CloudTransportError.invalidObject }
        let blob = VaultBlob(oid: entry.oid, size: entry.size)
        try await ensure(blob, receipt: false)
        return try VaultManifest.decode(objects.read(blob))
    }

    func managed(_ listing: [CloudFile], manifest: VaultManifest) throws -> VaultSnapshot {
        var result = VaultSnapshot()
        var size: Int64 = 0
        let roots = manifest.roots.map(ContentPath.key)
        for entry in listing {
            try Task.checkCancellation()
            let path = entry.path
            guard manifest.manages(path) else {
                let key = ContentPath.key(path)
                guard key != ContentPath.key(VaultManifest.path), key != ".gitattributes",
                    !roots.contains(where: { $0 == key || key.hasPrefix($0 + "/") || $0.hasPrefix(key + "/") })
                else { throw ContentError(path, "仓库中的其他文件与受管目录重名，请先核对") }
                continue
            }
            guard entry.mode == "100644", GitBlobHash.valid(entry.oid), result.files[path] == nil else {
                throw ContentError(path, "拒绝链接、子模块、可执行文件或重复路径")
            }
            if path != ".gitattributes" { try ContentPath.validate(path) }
            guard entry.size >= 0, entry.size <= budget.maxBlobBytes, entry.size <= budget.maxGitBytes - size,
                result.files.count < budget.maxFiles
            else { throw CloudTransportError.capacity }
            size += entry.size
            result.files[path] = VaultBlob(oid: entry.oid, size: entry.size)
        }
        return result
    }

    func ensure(_ blob: VaultBlob, receipt: Bool = true) async throws {
        try Task.checkCancellation()
        if try objects.has(blob) { return }
        try objects.checkSpace(blob.size)
        let temporary = try objects.temporary()
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await AcceleratedDownload.$scope.withValue(objects.namespace) {
            try await transport.downloadBlob(repository, oid: blob.oid, size: blob.size, to: temporary)
        }
        try Task.checkCancellation()
        try objects.install(temporary, as: blob)
        if receipt { previewDownloads?.installed(blob) }
    }

    func fetch(_ desired: Set<VaultBlob>) async throws {
        let total = desired.count
        if desired.isEmpty { return }
        var remaining = desired.makeIterator()
        var finished = 0
        try await withThrowingTaskGroup(of: Void.self) { group in
            func submit() {
                if let ref = remaining.next() { group.addTask { try await ensure(ref) } }
            }
            for _ in 0..<4 { submit() }
            while try await group.next() != nil {
                finished += 1
                if finished == total || finished % max(1, total / 200) == 0 {
                    progress(.init(.downloading, completed: finished, total: total))
                }
                submit()
            }
        }
    }

    func required(_ snapshot: VaultSnapshot, _ manifest: VaultManifest) throws -> Set<VaultBlob> {
        var wanted = Set<VaultBlob>()
        for (path, ref) in snapshot.files {
            if path.hasPrefix(manifest.inboxRoot + "/") {
                let parts = path.dropFirst(manifest.inboxRoot.count + 1).split(separator: "/")
                if parts.count != 2 || parts[1] != "intake.json" || UUID(uuidString: String(parts[0])) == nil {
                    continue
                }
            }
            if path.hasPrefix(manifest.contentRoot + "/") {
                let parts = path.dropFirst(manifest.contentRoot.count + 1).split(separator: "/")
                // A valid pointer fits below 1 KiB. The actual original is not
                // interpreted as a pointer based only on its extension.
                if parts.count >= 5, parts[3] == "附件", ref.size >= 1024 { continue }
            }
            let limit = path.hasPrefix(manifest.stateRoot + "/boards/") ? budget.maxBoardBytes : budget.maxTextBytes
            guard ref.size <= limit else { throw CloudTransportError.capacity }
            wanted.insert(ref)
        }
        return wanted
    }

    func read(_ head: CloudHead, binding: CloudBinding? = nil, verifiedAncestor: VaultBlob? = nil) async throws
        -> PinnedVault
    {
        let (commit, files) = try await listing(head.oid)
        let manifest = try await manifest(files)
        try binding?.check(manifest)
        let snapshot = try managed(files, manifest: manifest)
        try await fetch(required(snapshot, manifest))
        let index = try format.validate(snapshot)
        let prior = try index.historyRequirements.isEmpty ? nil : verifiedAncestor.map(objects.snapshot)
        try await history(index, commit: commit, snapshot: snapshot, verified: prior)
        return PinnedVault(head: head, commit: commit, snapshot: snapshot, index: index)
    }

    func history(
        _ index: VaultIndex, commit: CloudCommit, snapshot: VaultSnapshot, verified: VaultSnapshot? = nil
    ) async throws {
        guard !index.historyRequirements.isEmpty else { return }
        var inherited = Set<String>()
        if let verified, try verified.manifest(using: objects) == index.manifest {
            inherited = try index.inheritedProofs(from: verified)
        }
        if inherited.isSuperset(of: index.historyRequirements.keys) { return }
        var observations = index.historyRequirements
        for item in index.tombstones.values where !inherited.contains(item.baseCommit) {
            observations[item.baseCommit, default: []].insert(item.path(in: index.manifest))
        }
        for item in index.restores.values where !inherited.contains(item.baseCommit) {
            observations[item.baseCommit, default: []].insert(item.path(in: index.manifest))
        }
        let legacy = Set(index.tombstones.values.filter { $0.additional["observedPath"] == nil }.map(\.baseCommit))
        var evidence = [String: VaultSnapshot]()
        for (oid, paths) in observations where !inherited.contains(oid) {
            try Task.checkCancellation()
            let history: VaultSnapshot
            if oid == commit.oid {
                history = snapshot
            } else {
                guard try await transport.isAncestor(repository, ancestor: oid, descendant: commit.oid)
                else { throw CloudTransportError.historyUnknown }
                let (_, listing) = try await listing(oid)
                history = try managed(listing, manifest: index.manifest)
            }
            // A later identical upload must not be used to re-date a claim
            // or a consumed receipt that already existed at this source.
            if let excluded = index.historyExclusions[oid],
                !excluded.allSatisfy({ history.files[$0] == nil })
            {
                throw CloudTransportError.historyUnknown
            }
            if legacy.contains(oid) {
                try await fetch(required(history, index.manifest))
                evidence[oid] = history
            } else {
                var subset = VaultSnapshot()
                var desired = Set<VaultBlob>()
                for path in paths {
                    guard let ref = history.files[path] else { continue }
                    subset.files[path] = ref
                    if !path.hasPrefix(index.manifest.inboxRoot + "/") {
                        guard ref.size <= budget.maxBoardBytes else { throw CloudTransportError.capacity }
                        desired.insert(ref)
                    }
                }
                try await fetch(desired)
                evidence[oid] = subset
            }
        }
        try format.verifyHistory(index, trees: evidence, inherited: inherited)
    }

    @discardableResult
    func downloadOriginal(_ asset: CloudAsset, branch: String, to destination: URL) async throws -> DiskFile {
        try asset.validate()
        guard !asset.isLFS || asset.size <= budget.maxLFSObjectBytes else {
            throw SyncIssue.originalLimit(asset.size)
        }
        try objects.checkSpace(asset.size)
        if asset.isLFS {
            let pointer = try LFSPointer(oid: asset.attachment.contentHash.hex, size: asset.size)
            guard try LFSPointer(data: objects.read(asset.blob)) == pointer else {
                throw CloudTransportError.invalidPointer
            }
            try await lfsOperation(uploading: false) {
                try await transport.downloadLFS(repository, branch: branch, pointer: pointer, to: destination)
            }
        } else {
            try await transport.downloadBlob(repository, oid: asset.blob.oid, size: asset.size, to: destination)
            guard try GitBlobHash.oid(file: destination) == asset.blob.oid else {
                throw CloudTransportError.invalidObject
            }
        }
        let original = try DiskFile(destination, expected: asset.attachment.contentHash.hex)
        guard original.size == asset.size else { throw CloudTransportError.invalidObject }
        if asset.size < 1024,
            try FileTree.readFile(destination).starts(with: "version https://git-lfs.github.com/spec/".utf8)
        {
            throw CloudTransportError.invalidPointer
        }
        try original.validateAttachment(path: asset.path)
        return original
    }
}

extension CloudReader {
    /// A GitHub user token can still read and write ordinary Git objects even
    /// when an installation or organization rejects LFS. Only classify the
    /// latter as an isolated failure after a fresh provider authorization.
    /// Never catch expired credentials, account mismatches or rate limits here.
    func lfsOperation<Result: Sendable>(
        uploading: Bool, perform: () async throws -> Result
    ) async throws -> Result {
        do { return try await perform() } catch let denied as CloudTransportError
            where
            denied == .unauthorized || denied == .forbidden || denied == .organizationPolicy
        {
            try Task.checkCancellation()
            let current = try await transport.authorize(repository)
            guard current.userID == repository.userID, current.id == repository.id,
                current.nodeID == repository.nodeID, current.installationID == repository.installationID
            else {
                throw CloudTransportError.identityChanged
            }
            guard current.visibility == repository.visibility else { throw CloudTransportError.visibilityChanged }
            guard current.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
            if uploading && !current.canWrite { throw CloudTransportError.forbidden }
            throw SyncIssue.lfsAccessDenied(uploading: uploading)
        }
    }
}
