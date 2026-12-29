import Foundation
import StudyCore

/// A preview authorizes creation of exactly one manifest. It grants no
/// permission to connect a library, upload lessons or change an existing file.
public struct CloudInitialization: Identifiable, Sendable {
    public var id: UUID { manifest.vaultId }
    public let repository: GitHubVaultRepository
    public let initialCommit: String?
    public let keepsReadme: Bool
    public let manifest: VaultManifest
    let credentialContext: String
    let tree: String?
}

extension CloudCoordinator {
    /// Re-read authorization on branch changes. A changed visibility or write
    /// scope can be inspected here but never silently applied by connect().
    public func inspect(_ repository: GitHubVaultRepository, branch: String) async throws -> CloudCandidate {
        try await DownloadPurpose.$current.withValue(.preview) {
            try GitHubCloud.validate(repository, branch: branch)
            guard userID > 0, userID == repository.userID, !context.isEmpty else {
                throw CloudTransportError.identityChanged
            }
            let current = try await transport.authorize(repository)
            guard current.userID == userID, current.id == repository.id, current.nodeID == repository.nodeID,
                current.installationID == repository.installationID
            else { throw CloudTransportError.identityChanged }
            return try await candidate(current, branch: branch)
        }
    }

    func candidate(_ repo: GitHubVaultRepository, branch: String) async throws -> CloudCandidate {
        let initialBranch = branch.utf8.elementsEqual(repo.defaultBranch.utf8)
        func initial(_ parent: CloudCommit?, readme: Bool) -> CloudCandidate {
            let preview = CloudInitialization(
                repository: repo, initialCommit: parent?.oid, keepsReadme: readme,
                manifest: .init(
                    displayName: repo.name,
                    personalStatePolicy: repo.isPrivate ? "private-repository-only" : "disabled"),
                credentialContext: context, tree: parent?.tree)
            let detail = readme ? "只有初始 README，初始化将保留它。" : "空仓库，可以预览初始化。"
            return .init(
                repository: repo, manifest: nil, explanation: detail, branch: branch,
                selectable: true, initialization: preview)
        }
        do {
            guard repo.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
            guard ["private", "public"].contains(repo.visibility) else { throw CloudTransportError.forbidden }
            let id = try namespace(for: repo, branch: branch)
            let reader = CloudReader(
                transport: transport, objects: .init(home: home, namespace: id),
                repository: repo, budget: .init(), progress: progress)
            let head: CloudHead
            do {
                head = try await reader.head(branch)
            } catch let error as CloudTransportError where initialBranch && (error == .notFound || error == .http(409)) {
                guard try await transport.hasOnlyInitialBranch(repo, head: nil) else { throw error }
                return initial(nil, readme: false)
            }
            let (parent, files) = try await reader.listing(head.oid)
            do {
                let manifest = try await reader.manifest(files)
                return .init(
                    repository: repo, manifest: manifest, explanation: nil, branch: branch, selectable: true)
            } catch SyncIssue.noManifest {
                let readme = files.count == 1 && files[0].path == "README.md" && files[0].mode == "100644"
                if initialBranch, parent.parents.isEmpty, files.isEmpty || readme,
                    try await transport.hasOnlyInitialBranch(repo, head: head.oid)
                {
                    return initial(parent, readme: readme)
                }
                return .init(
                    repository: repo, manifest: nil, explanation: SyncIssue.noManifest.localizedDescription,
                    branch: branch, selectable: true)
            }
        } catch {
            return .init(
                repository: repo, manifest: nil, explanation: try isolatedDirectoryFailure(error),
                branch: branch, selectable: false)
        }
    }

    public func initializeExisting(_ plan: CloudInitialization, confirmPublic: Bool = false) async throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        let repo = plan.repository
        guard context == plan.credentialContext, repo.userID == userID else {
            throw CloudTransportError.identityChanged
        }
        guard repo.isPrivate || confirmPublic else { throw SyncIssue.reviewRequired }
        guard repo.canWrite else { throw SyncIssue.readOnly }
        guard try journal.locked({ try files.binding() }) == nil else { throw SyncIssue.changed }
        let verified = try await inspect(repo, branch: repo.defaultBranch)
        guard let current = verified.initialization, current.repository == repo,
            current.initialCommit == plan.initialCommit, current.tree == plan.tree,
            current.keepsReadme == plan.keepsReadme
        else { throw SyncIssue.stalePreview }
        // A pending create may still be waiting for GitHub auto_init or
        // awaiting an acknowledgement of its manifest. Never adopt it here.
        guard try await !unfinishedCreations().contains(where: {
            $0.confirmedRepositoryID == repo.id || ($0.confirmedRepositoryID == nil
                && !$0.phase.canRetryCreation && $0.request.name.lowercased() == repo.name.lowercased())
        }) else { throw CloudTransportError.creationUncertain }
        let binding = try CloudBinding(
            id: namespace(for: repo, branch: repo.defaultBranch), repository: repo, manifest: plan.manifest,
            branch: repo.defaultBranch, options: .init(personal: .none), context: context)
        let loader = reader(binding)
        let commit: String
        if let parent = plan.initialCommit, let baseTree = plan.tree {
            let blob = try loader.objects.store(plan.manifest.encoded())
            let file = try loader.objects.url(blob)
            let addition = CloudChange(path: VaultManifest.path, oid: blob.oid, file: file)
            try await transport.uploadBlob(repo, file: file, oid: blob.oid, size: blob.size)
            let tree = try await transport.createTree(repo, baseTree: baseTree, changes: [addition])
            commit = try await transport.createCommit(repo, parent: parent, tree: tree, batchID: plan.id)
            guard try await self.verified(repo) == repo,
                try await transport.hasOnlyInitialBranch(repo, head: parent)
            else { throw SyncIssue.stalePreview }
            try await transport.publish(
                repo, branch: repo.defaultBranch, before: parent, after: commit, batchID: plan.id)
        } else {
            commit = try await transport.publishFirstManifest(repo, manifest: plan.manifest)
        }
        let head = try await loader.head(repo.defaultBranch)
        guard head.oid == commit else { throw SyncIssue.stalePreview }
        let (result, listing) = try await loader.listing(commit)
        guard result.parents == (plan.initialCommit.map { [$0] } ?? []),
            Set(listing.map(\.path)) == (plan.keepsReadme ? [VaultManifest.path, "README.md"] : [VaultManifest.path]),
            try await loader.manifest(listing) == plan.manifest
        else { throw SyncIssue.stalePreview }
    }
}
