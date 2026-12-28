import Foundation
import StudyCore

extension CloudCoordinator {
    /// Never split a dependency group. The same graph used for conflict
    /// decisions determines what can safely stay at the remote version when
    /// an original is blocked. A failed inbox promotion is always indivisible.
    func isolateBlockedUpload(
        _ issue: Error, batch: CloudBatch, binding: CloudBinding, loader: CloudReader
    ) async throws -> CloudBatch? {
        switch issue {
        case CloudTransportError.lfsQuota, CloudTransportError.lfsUnavailable, CloudTransportError.actionExpired,
            SyncIssue.transferBudget, SyncIssue.lfsAccessDenied:
            break
        default: return nil
        }
        guard batch.phase == .planned, batch.intent == nil, batch.deferredPaths == nil,
            let stored = try files.batch(binding), stored.id == batch.id, stored.phase == .planned
        else { return nil }
        let objects = loader.objects
        let candidate = try objects.snapshot(batch.candidate)
        let remote = try objects.snapshot(batch.remote)
        let left = try VaultSide(snapshot: candidate, index: loader.format.validate(candidate))
        let right = try VaultSide(snapshot: remote, index: loader.format.validate(remote))
        var blocked = Set<UUID>()
        for (id, item) in left.index.attachments where item.storage.kind == "lfs" {
            if left.index.entities[id] != right.index.entities[id] || right.index.attachments[id] != item {
                blocked.insert(id)
            }
        }
        guard !blocked.isEmpty else { return nil }
        try journal.locked {
            var table = try files.assets()
            for id in blocked where table.items[id] != nil {
                table.items[id]?.error = issue.localizedDescription
            }
            try files.put(table, CloudPaths.assets)
        }
        let inputs = VaultInputs(base: right, local: left, remote: right, remoteCommit: batch.expectedHead)
        let groups = try inputs.groups().filter { !$0.ids.isDisjoint(with: blocked) }
        guard !groups.isEmpty else { return nil }
        var held = Set<String>()
        var publishable = candidate
        var base = try objects.snapshot(batch.nextBase)
        for group in groups {
            let paths = group.paths.union(group.dependentReceipts)
            held.formUnion(paths)
            for path in paths {
                publishable.files[path] = remote.files[path]
                base.files[path] = remote.files[path]
            }
        }
        publishable = try loader.format.updatingAttributes(publishable)
        base = try loader.format.updatingAttributes(base)
        let changes = try delta(remote: remote, candidate: publishable, objects: objects)
        guard !changes.isEmpty else { return nil }
        try validateWrite(changes, binding: binding, repository: loader.repository)
        let index = try loader.format.validate(publishable)
        _ = try loader.format.validate(base)
        let parent = try await transport.commit(loader.repository, oid: batch.expectedHead)
        try await loader.history(index, commit: parent, snapshot: remote, verified: remote)
        let isolated = CloudBatch(
            phase: .planned, id: UUID(), key: batch.key, scope: batch.scope,
            expectedHead: batch.expectedHead, expectedTree: batch.expectedTree, etag: batch.etag,
            capturedRevision: batch.capturedRevision, capturedIDs: batch.capturedIDs,
            local: batch.local, remote: batch.remote, candidate: try objects.save(publishable),
            working: batch.working, nextBase: try objects.save(base), conflicts: batch.conflicts,
            fast: try eligibleForFastPath(changes, candidate: publishable, objects: objects),
            intent: nil, deferredPaths: held)
        try journal.locked {
            guard try files.batch(binding)?.id == batch.id else { throw SyncIssue.changed }
            try files.put(isolated, CloudPaths.batch)
        }
        return isolated
    }
}
