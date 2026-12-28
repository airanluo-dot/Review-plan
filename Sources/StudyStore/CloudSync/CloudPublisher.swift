import Foundation
import StudyCore

extension CloudCoordinator {
    func delta(remote: VaultSnapshot, candidate: VaultSnapshot, objects: DiskVaultObjects) throws -> [CloudChange] {
        let manifest = try remote.manifest(using: objects)
        var result = [CloudChange]()
        for path in Set(remote.files.keys).union(candidate.files.keys).sorted() {
            guard candidate.files[path] != remote.files[path] else { continue }
            guard manifest.manages(path) else { throw CloudTransportError.unsafeRoute }
            if let blob = candidate.files[path] {
                result.append(.init(path: path, oid: blob.oid, file: try objects.url(blob)))
            } else {
                result.append(.init(path: path, oid: nil))
            }
        }
        return result
    }

    func eligibleForFastPath(_ changes: [CloudChange], candidate: VaultSnapshot, objects: DiskVaultObjects) throws
        -> Bool
    {
        guard fastPath, !changes.isEmpty, changes.count <= 100 else { return false }
        var bytes: Int64 = 0, encoded: Int64 = 2048
        for change in changes {
            guard ["md", "json", "txt"].contains((change.path as NSString).pathExtension.lowercased()),
                !change.path.contains("/附件/")
            else { return false }
            encoded += Int64(change.path.utf8.count * 2 + 80)
            guard let blob = candidate.files[change.path] else { continue }
            bytes += blob.size
            encoded += (blob.size + 2) / 3 * 4
            guard bytes <= 512 << 10, encoded <= 900 << 10, try objects.has(blob),
                String(data: try objects.read(blob), encoding: .utf8) != nil
            else { return false }
        }
        return true
    }

    /// Recheck the *actual* visibility and permission just before publishing.
    /// A manifest can never confer write access or permission to share notes.
    func validateWrite(
        _ changes: [CloudChange], binding: CloudBinding, repository: GitHubVaultRepository
    ) throws {
        try binding.check(repository, forWriting: true)
        let prefix = binding.manifest.stateRoot + "/"
        for change in changes {
            guard binding.manifest.manages(change.path) else { throw CloudTransportError.unsafeRoute }
            if change.path.hasPrefix(prefix) {
                guard repository.isPrivate && binding.canSharePersonal,
                    let category = change.path.dropFirst(prefix.count).split(separator: "/").first
                else {
                    throw CloudTransportError.visibilityChanged
                }
                switch category {
                case "entries", "review-events":
                    guard binding.personal.progress else { throw SyncIssue.reviewRequired }
                case "time-overrides": guard binding.personal.times else { throw SyncIssue.reviewRequired }
                case "positions": guard binding.personal.reading else { throw SyncIssue.reviewRequired }
                case "boards": guard binding.personal.boards else { throw SyncIssue.reviewRequired }
                default: throw CloudTransportError.unsafeRoute
                }
            }
        }
    }

    func persist(_ batch: CloudBatch) throws {
        try journal.locked {
            guard let current = try files.binding(), current.key == batch.key, current.personal == batch.scope,
                current.credentialContext == context, current.key.userID == userID,
                let previous = try files.batch(current), previous.id == batch.id
            else { throw SyncIssue.changed }
            try files.put(batch, CloudPaths.batch)
        }
    }

    func prepareLargeObjects(
        _ batch: inout CloudBatch, binding: CloudBinding, loader: CloudReader,
        index: VaultIndex, remote: VaultIndex
    ) async throws {
        let required = index.attachments.filter { id, asset in
            asset.storage.kind == "lfs"
                && (remote.attachments[id]?.storage != asset.storage
                    || remote.entities[id]?.path != index.entities[id]?.path
                    || remote.entities[id]?.blob != index.entities[id]?.blob)
        }
        var distinct = [String: Int64]()
        for item in required.values { distinct[item.contentHash.hex] = item.byteLength }
        let estimate = distinct.values.reduce(0, +)
        guard estimate <= binding.options.transferLimit else { throw SyncIssue.transferBudget(estimate) }
        var ready = [String: LFSUploadEvidence]()
        for (id, item) in required.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let active = try active(binding)
            guard let ref = index.entities[id]?.blob else { throw CloudTransportError.invalidPointer }
            let pointer = try LFSPointer(data: loader.objects.read(ref))
            guard pointer.oid == item.contentHash.hex, pointer.size == item.byteLength,
                pointer.size <= active.options.lfsObjectLimit
            else { throw CloudTransportError.invalidPointer }
            if let receipt = batch.prepared[id], receipt.binding == batch.key, receipt.assetRevision == ref,
                receipt.assetID == id, receipt.batchID == batch.id, receipt.pointer == pointer,
                (0..<300).contains(Date().timeIntervalSince(receipt.observedAt))
            {
                ready[pointer.oid] = receipt.evidence
                continue
            }
            let evidence: LFSUploadEvidence
            if let reused = ready[pointer.oid] {
                evidence = reused
            } else {
                let source = try await loader.fetchOriginal(pointer, path: item.relativePath, binding: active)
                evidence = try await loader.lfsOperation(uploading: true) {
                    try await transport.uploadLFS(
                        loader.repository, branch: binding.key.branch,
                        pointer: pointer, file: source.url)
                }
                ready[pointer.oid] = evidence
            }
            batch.prepared[id] = PreparedObject(
                binding: batch.key, assetID: id, assetRevision: ref, pointer: pointer,
                observedAt: Date(), transferAttemptID: UUID(), evidence: evidence,
                batchID: batch.id)
            try persist(batch)
            progress(.init(.uploading, completed: batch.prepared.count, total: required.count))
        }
        guard Set(required.keys).isSubset(of: batch.prepared.keys) else { throw CloudTransportError.lfsUnavailable }
    }

    /// A batch is a durable state machine. A transient error cannot manufacture
    /// success, a second promotion, or a new head on a different branch.
    func publish(_ original: CloudBatch, binding: CloudBinding, loader: CloudReader) async throws -> CloudBatch {
        var batch = original
        guard batch.key == binding.key else { throw CloudTransportError.identityChanged }
        let objects = loader.objects
        let candidate = try objects.snapshot(batch.candidate)
        let remote = try objects.snapshot(batch.remote)
        let repo = loader.repository
        let changes = try delta(remote: remote, candidate: candidate, objects: objects)
        if batch.phase == .pull {
            guard changes.isEmpty, batch.commit == batch.expectedHead else { throw SyncIssue.changed }
            return batch
        }
        guard !changes.isEmpty else { throw SyncIssue.changed }
        let index = try loader.format.validate(candidate)
        try binding.check(index.manifest)
        // Verifying a previous submission needs read access only. A user
        // who lost write permission after GitHub accepted C can still prove
        // C's membership and install that exact result locally.
        try binding.check(repo)
        if batch.phase == .submitted || batch.phase == .published {
            let head = try await loader.head(binding.key.branch)
            if let accepted = try await locate(batch, changes: changes, loader: loader, head: head) {
                return accepted
            }
            // Nil is returned only for a provably unaccepted conditional write.
            guard head.oid == batch.expectedHead, !batch.fast, batch.phase != .published,
                batch.commit != nil
            else { throw CloudTransportError.headMoved }
            batch.phase = .commitCreated
        }
        try validateWrite(changes, binding: binding, repository: repo)
        let parent = try await loader.head(binding.key.branch)
        guard parent.oid == batch.expectedHead else { throw CloudTransportError.headMoved }
        progress(.init(.uploading))
        try await prepareLargeObjects(
            &batch, binding: binding, loader: loader, index: index,
            remote: loader.format.validate(remote))
        if batch.phase == .planned {
            batch.phase = .objectsReady
            try persist(batch)
        }
        if !batch.fast {
            if batch.tree == nil {
                let available = Set(remote.files.values.map(\.oid))
                let uploads = changes.compactMap { change -> VaultBlob? in
                    guard let ref = candidate.files[change.path], !available.contains(ref.oid) else { return nil }
                    return ref
                }
                let unique = Set(uploads)
                for blob in unique.sorted(by: { $0.oid < $1.oid }) where !batch.uploaded.contains(blob.oid) {
                    _ = try active(binding)
                    if try !objects.has(blob) {
                        // A selected historical Git original may be remote-only.
                        try await loader.ensure(blob)
                    }
                    try await transport.uploadBlob(repo, file: objects.url(blob), oid: blob.oid, size: blob.size)
                    batch.uploaded.insert(blob.oid)
                    if batch.uploaded.count % 16 == 0 { try persist(batch) }
                    progress(.init(.uploading, completed: batch.uploaded.count, total: unique.count))
                }
                try persist(batch)
                _ = try active(binding)
                batch.tree = try await transport.createTree(repo, baseTree: batch.expectedTree, changes: changes)
                batch.phase = .treeCreated
                try persist(batch)
            }
            guard let tree = batch.tree else { throw CloudTransportError.invalidObject }
            if batch.commit == nil {
                _ = try active(binding)
                batch.commit = try await transport.createCommit(
                    repo, parent: batch.expectedHead, tree: tree, batchID: batch.id)
                batch.phase = .commitCreated
                try persist(batch)
            }
        }
        progress(.init(.publishing))
        let fresh = try await verified(repo)
        try validateWrite(changes, binding: binding, repository: fresh)
        _ = try active(binding)
        batch.phase = .submitted
        try persist(batch)
        do {
            if batch.fast {
                batch.commit = try await transport.publishSmall(
                    fresh, branch: binding.key.branch,
                    before: batch.expectedHead, changes: changes, batchID: batch.id)
                try persist(batch)
            } else if let commit = batch.commit {
                try await transport.publish(
                    fresh, branch: binding.key.branch, before: batch.expectedHead,
                    after: commit, batchID: batch.id)
            } else {
                throw CloudTransportError.invalidResponse
            }
        } catch let error as CloudTransportError {
            switch error {
            case .headMoved: throw error
            case .forbidden, .rulesRejected, .unauthorized, .rateLimited, .organizationPolicy, .capacity:
                batch.phase = batch.fast ? .objectsReady : .commitCreated
                try persist(batch)
                throw error
            default: throw error  // Keep the submitted marker until history is checked.
            }
        }
        let head = try await loader.head(binding.key.branch)
        guard let accepted = try await locate(batch, changes: changes, loader: loader, head: head) else {
            throw CloudTransportError.publicationFailed
        }
        return accepted
    }

    private func locate(
        _ original: CloudBatch, changes: [CloudChange], loader: CloudReader, head: CloudHead
    ) async throws -> CloudBatch? {
        var batch = original
        let repo = loader.repository
        if batch.commit == nil {
            guard batch.fast else { throw CloudTransportError.historyUnknown }
            if head.oid == batch.expectedHead { throw CloudTransportError.historyUnknown }
            batch.commit = try await transport.findPublished(
                repo, before: batch.expectedHead, head: head.oid,
                changes: changes, batchID: batch.id)
        }
        if let oid = batch.commit, try await transport.isAncestor(repo, ancestor: oid, descendant: head.oid) {
            let commit = try await transport.commit(repo, oid: oid)
            guard commit.oid == oid, commit.parents == [batch.expectedHead],
                batch.tree == nil || batch.tree == commit.tree
            else { throw CloudTransportError.historyUnknown }
            if batch.fast {
                let listing = try await transport.tree(repo, oid: commit.tree)
                let expected = try loader.objects.snapshot(batch.candidate)
                guard try loader.managed(listing, manifest: expected.manifest(using: loader.objects)) == expected
                else {
                    throw CloudTransportError.historyUnknown
                }
            }
            batch.tree = commit.tree
            batch.phase = .published
            try persist(batch)
            return batch
        }
        guard batch.phase != .published,
            try await transport.isAncestor(repo, ancestor: batch.expectedHead, descendant: head.oid)
        else { throw SyncIssue.historyRewritten }
        return nil
    }
}
