import Foundation
import StudyCore

extension CloudCoordinator {
    /// Both the explicit and scheduled actions enter here. The publisher
    /// lease is held across awaits, the local edit lock never is.
    @discardableResult
    public func synchronize() async throws -> CloudSummary {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        let binding = try active()
        try recoverPriorTransfers(binding)
        do {
            let result = try await AcceleratedDownload.$scope.withValue(binding.id) {
                try await self.run(binding)
            }
            if binding.confirmedCommit != nil,
                result.phase == .synced || (result.phase == .blocked && result.failedCount > 0), !Task.isCancelled,
                await MaintenanceSchedule.shared.due(binding.id)
            {
                let cleanup = CloudMaintenance(root: library.root, home: home)
                _ = try? cleanup.reclaim(olderThan: Date().addingTimeInterval(-86_400))
            }
            return result
        } catch {
            try retainRestriction(error, for: binding)
            throw error
        }
    }

    /// A rate response or privacy transition discovered by a manual original
    /// download must gate subsequent scheduled publishing as well.
    func retainRestriction(_ error: Error, for binding: CloudBinding) throws {
        let retry: Date?
        if case CloudTransportError.rateLimited(let until) = error { retry = until } else { retry = nil }
        let changed =
            (error as? CloudTransportError) == .visibilityChanged
            || (error as? CloudTransportError) == .identityChanged
            || (error as? SyncIssue) == .historyRewritten
        guard changed || retry != nil else { return }
        try journal.locked {
            guard var value = try files.binding(), value.id == binding.id, value.key == binding.key,
                value.credentialContext == context, value.key.userID == userID
            else { return }
            if changed { value.paused = true }
            if let retry { value.retryAfter = max(value.retryAfter ?? .distantPast, retry) }
            try files.put(value, CloudPaths.binding)
        }
    }

    private func run(_ start: CloudBinding) async throws -> CloudSummary {
        var rejections = 0
        var catchups = 0
        while true {
            progress(.init(.checking))
            let binding = try active(start)
            let fresh = try await verified(binding.repository)
            try binding.check(fresh)
            let loader = reader(binding, repo: fresh)
            let existing = try journal.locked { () -> CloudBatch? in
                let stored = try files.batch(binding)
                if let stored, stored.phase == .planned, stored.capturedRevision < binding.sequence,
                    stored.intent == nil
                {
                    // No reference request can have been issued. Recompute so
                    // a blocked original cannot starve later independent edits.
                    try files.remove(CloudPaths.batch)
                    return nil
                }
                return stored
            }
            let batch: CloudBatch
            if let existing {
                batch = existing
            } else {
                let captured = try await library.capture(binding)
                guard let planned = try await prepare(captured, loader: loader) else {
                    return try await library.cloudSummary()
                }
                batch = planned
            }
            let verified: CloudBatch
            do { verified = try await publish(batch, binding: binding, loader: loader) } catch CloudTransportError
                .headMoved
            {
                // A definitive rejection, or an unaccepted batch proven by
                // pinned history. Outbox, objects and intake intent survive.
                try journal.locked {
                    guard try files.batch(binding)?.id == batch.id else { throw SyncIssue.changed }
                    try files.remove(CloudPaths.batch)
                }
                guard rejections < 3 else { throw SyncIssue.tooManyUpdates }
                rejections += 1
                try await Task.sleep(for: .milliseconds(150 * (1 << rejections) + Int.random(in: 0...140)))
                continue
            } catch {
                if let isolated = try await isolateBlockedUpload(
                    error, batch: batch, binding: binding, loader: loader)
                {
                    let accepted = try await publish(isolated, binding: binding, loader: loader)
                    try await apply(accepted, binding: binding, loader: loader)
                }
                throw error
            }
            try await apply(verified, binding: binding, loader: loader)
            if !verified.prepared.isEmpty, verified.phase == .published {
                let hashes = Set(verified.prepared.values.map { $0.pointer.oid })
                let cleanup = CloudMaintenance(root: library.root, home: home)
                _ = try? cleanup.reclaim(olderThan: nil, originals: hashes)
            }
            if verified.deferredPaths != nil { throw CloudTransportError.lfsUnavailable }
            if batch.writeBlocked { throw SyncIssue.readOnly }
            // Never mark D as applied merely because C was its ancestor.
            // The local transaction above installed C. D starts a separate pull.
            if verified.phase == .published || existing != nil {
                let now = try await loader.head(binding.key.branch)
                if now.oid != verified.commit {
                    guard catchups < 3 else { throw SyncIssue.tooManyUpdates }
                    catchups += 1
                    continue
                }
            }
            return try await library.cloudSummary()
        }
    }

    private func remote(_ captured: CloudCapture, loader: CloudReader) async throws -> PinnedVault {
        let checkpoint = captured.checkpoint
        let response = try await transport.head(
            loader.repository, branch: captured.binding.key.branch, etag: checkpoint?.etag)
        if let checkpoint, response == nil || response?.oid == checkpoint.commit {
            guard response != nil || checkpoint.etag != nil else { throw CloudTransportError.invalidResponse }
            let snapshot = try loader.objects.snapshot(checkpoint.confirmed)
            let index = try loader.format.validate(snapshot)
            try captured.binding.check(index.manifest)
            let head = CloudHead(oid: checkpoint.commit, etag: response?.etag ?? checkpoint.etag)
            let pinned = CloudCommit(oid: checkpoint.commit, tree: checkpoint.tree, parents: [], message: "")
            if checkpoint.verifiedHistory == nil {
                try await loader.history(index, commit: pinned, snapshot: snapshot)
            }
            return .init(head: head, commit: pinned, snapshot: snapshot, index: index)
        }
        guard let response else { throw CloudTransportError.invalidResponse }
        // A reviewed snapshot is not a confirmed baseline. Re-authorize,
        // pin HEAD, and verify the exact cached object before reusing it.
        // A missing cache falls back to an ordinary full pinned read.
        if checkpoint == nil, captured.binding.confirmedCommit == nil,
            let reviewed = captured.binding.reviewedRemote, reviewed.version == 1,
            reviewed.key == captured.binding.key, reviewed.commit == response.oid,
            GitBlobHash.valid(reviewed.tree), try loader.objects.has(reviewed.reference)
        {
            let snapshot = try loader.objects.snapshot(reviewed.reference)
            let manifest = try snapshot.manifest(using: loader.objects)
            try captured.binding.check(manifest)
            try await loader.fetch(loader.required(snapshot, manifest))
            let index = try loader.format.validate(snapshot)
            let pinned = CloudCommit(oid: reviewed.commit, tree: reviewed.tree, parents: [], message: "")
            return .init(head: response, commit: pinned, snapshot: snapshot, index: index)
        }
        if let checkpoint,
            try await !transport.isAncestor(
                loader.repository, ancestor: checkpoint.commit,
                descendant: response.oid)
        {
            throw SyncIssue.historyRewritten
        }
        return try await loader.read(
            response, binding: captured.binding, verifiedAncestor: checkpoint?.verifiedHistory)
    }

    func prepare(_ capture: CloudCapture, loader: CloudReader) async throws -> CloudBatch? {
        let binding = capture.binding
        let objects = loader.objects
        let format = loader.format
        let remote = try await remote(capture, loader: loader)
        let head = remote.head.oid
        if try capture.matchesConfirmed(remote) {
            try confirmUnchanged(capture, remote: remote, repository: loader.repository)
            return nil
        }
        let base = try capture.checkpoint.map { try objects.snapshot($0.base) }
        let expected = try capture.checkpoint.map { try objects.snapshot($0.working) }
        let local = try capture.project(
            objects: objects, seed: expected, base: base,
            manifestBlob: remote.snapshot.files[VaultManifest.path])
        if let checkpoint = capture.checkpoint, checkpoint.commit == head, expected == local.snapshot,
            capture.queue.isEmpty, capture.intent == nil, capture.choices == nil, checkpoint.conflicts.isEmpty,
            base == remote.snapshot
        {
            try confirmUnchanged(capture, remote: remote, repository: loader.repository)
            return nil
        }
        var choices = [String: VaultChoice]()
        if let actions = capture.choices, actions.key == binding.key, actions.revision == binding.sequence,
            actions.commit == head, actions.conflictIDs == capture.checkpoint?.conflicts.map(\.id),
            expected == local.snapshot
        {
            choices = actions.choices
        }
        let merge = try format.merge(
            base: base, local: local.snapshot, remote: remote.snapshot,
            remoteCommit: head, choices: choices, migratingAttachments: capture.checkpoint == nil,
            personalScope: binding.personal)
        var candidate = merge.candidate, working = merge.working
        if let intent = capture.intent {
            guard merge.conflicts.isEmpty else { throw SyncIssue.unresolved }
            candidate = try await transform(intent, merged: candidate, remote: remote, loader: loader)
            working = candidate
        }
        var changes = try delta(remote: remote.snapshot, candidate: candidate, objects: objects)
        let writeBlocked = !loader.repository.canWrite && !changes.isEmpty
        if writeBlocked {
            guard capture.intent == nil else { throw SyncIssue.readOnly }
            candidate = remote.snapshot
            changes = []
        }
        let index = try format.validate(candidate)
        try binding.check(index.manifest)
        if !changes.isEmpty {
            try validateWrite(changes, binding: binding, repository: loader.repository)
            try await loader.history(
                index, commit: remote.commit, snapshot: remote.snapshot, verified: remote.snapshot)
        }
        let nextBase = VaultMerge(candidate: candidate, working: working, conflicts: merge.conflicts)
            .rebasedForConflicts(previous: base)
        _ = try format.validate(nextBase)
        let fast = try eligibleForFastPath(changes, candidate: candidate, objects: objects)
        let reference = try objects.save(candidate)
        let pending = CloudBatch(
            phase: changes.isEmpty ? .pull : .planned, id: UUID(), key: binding.key, scope: binding.personal,
            expectedHead: head, expectedTree: remote.commit.tree, etag: remote.head.etag,
            capturedRevision: binding.sequence, capturedIDs: Set(capture.queue.map(\.id)), local: local.signature,
            remote: try objects.save(remote.snapshot), candidate: reference,
            working: try working == candidate ? reference : objects.save(working),
            nextBase: try nextBase == candidate ? reference : objects.save(nextBase),
            conflicts: merge.conflicts, fast: fast, intent: capture.intent?.id,
            writeBlocked: writeBlocked, tree: changes.isEmpty ? remote.commit.tree : nil,
            commit: changes.isEmpty ? head : nil)
        try journal.locked {
            try capture.verify(library.root, files: files)
            guard try files.batch(binding) == nil, try files.assets() == capture.assets,
                try files.intent(binding)?.id == pending.intent
            else { throw SyncIssue.changed }
            var before = Files(), after = Files()
            before[CloudPaths.assets] = try files.bytes(CloudPaths.assets)
            after[CloudPaths.assets] = try CloudFiles.encode(local.assets)
            after[CloudPaths.batch] = try CloudFiles.encode(pending)
            try journal.commit(title: "暂存同步批次", before: before, after: after, recordSync: false)
        }
        return pending
    }

    private func transform(
        _ intent: CloudIntent, merged: VaultSnapshot, remote: PinnedVault, loader: CloudReader
    ) async throws -> VaultSnapshot {
        let format = loader.format
        switch intent.operation {
        case .claim(let expected):
            // If a competing claim won, identify the same arrival by its
            // original commit AND the complete path/blob set. Never claim a
            // later upload, even when it has the same name and bytes.
            if intent.expectedHead != remote.head.oid {
                let known = Array(remote.index.claims.values) + Array(remote.index.receipts.values)
                guard
                    known.contains(where: { record in
                        record.sourceCommit == intent.expectedHead && record.sourceEntries.count == expected.count
                            && record.sourceEntries.allSatisfy { expected[$0.originalPath] == $0.blob }
                    })
                else { throw SyncIssue.invalidReceipt }
                return merged
            }
            return try format.claim(
                snapshot: merged, sourceCommit: intent.expectedHead,
                paths: Array(expected.keys), intakeID: intent.id, expected: expected
            ).snapshot
        case .promote(let claim, let destination, let names):
            if let consumed = remote.index.receipts[claim.id] {
                guard consumed.sourceCommit == claim.sourceCommit,
                    consumed.sourceEntries == claim.sourceEntries
                else { throw SyncIssue.invalidReceipt }
                return merged
            }
            guard remote.index.claims[claim.id] == claim else { throw SyncIssue.invalidReceipt }
            let originals = Set(claim.sourceEntries.map(\.blob))
            let estimate = originals.reduce(Int64(0)) { $0 + $1.size }
            guard estimate <= (try active()).options.transferLimit else { throw SyncIssue.transferBudget(estimate) }
            try await loader.fetch(originals)
            var texts = [String: Data]()
            for item in claim.sourceEntries where item.byteLength < 1024 {
                let data = try loader.objects.read(item.blob)
                if data.starts(with: "version https://git-lfs.github.com/spec/".utf8) {
                    let pointer = try LFSPointer(data: data)
                    let ext = (item.originalPath as NSString).pathExtension.lowercased()
                    if ["md", "txt"].contains(ext), pointer.size <= loader.budget.maxTextBytes {
                        let original = try await loader.fetchOriginal(
                            pointer, path: item.originalPath, binding: active())
                        texts[pointer.oid] = try FileTree.readFile(original.url, limit: Int(pointer.size))
                    }
                }
            }
            let update = try format.promote(
                snapshot: merged, intakeID: claim.id, destination: destination,
                promotionID: intent.id, lfsText: texts, names: names)
            for (oid, ref) in update.lfsSources {
                let original = try DiskFile(loader.objects.url(ref), expected: oid)
                _ = try loader.objects.stage(original, lfs: true)
            }
            return update.snapshot
        case .restore(let commit, let id, let personal, let category):
            // The preview compared exact, confirmed bytes. A save between
            // preview and capture invalidates the user's previous choice.
            guard intent.expectedHead == remote.head.oid, merged == remote.snapshot else {
                throw SyncIssue.stalePreview
            }
            guard try await transport.isAncestor(loader.repository, ancestor: commit, descendant: remote.head.oid)
            else { throw SyncIssue.untrustedHistory }
            let past = try await loader.read(CloudHead(oid: commit))
            return try format.restore(
                snapshot: merged, historical: past.snapshot, entityID: id,
                baseCommit: remote.head.oid, includePersonal: personal, privateCategory: category,
                personalScope: try active().personal)
        }
    }
}
