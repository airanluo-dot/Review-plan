import Foundation
import StudyCore

extension VaultFormat {
    /// Publishing and bringing a confirmed result forward over newer local
    /// edits both use this same three-way merge. Neither timestamps nor paths
    /// select a winner. An unresolved group keeps its full remote and local
    /// projections separately until a version-bound choice arrives.
    public func merge(
        base: VaultSnapshot?, local: VaultSnapshot, remote: VaultSnapshot, remoteCommit: String,
        choices: [String: VaultChoice] = [:], migratingAttachments: Bool = false, forwarding: Bool = false,
        personalScope: PersonalScope = .init()
    ) throws -> VaultMerge {
        guard VaultWire.gitOID(remoteCommit), remoteCommit.contains(where: { $0 != "0" }) else {
            throw CloudTransportError.historyUnknown
        }
        let right = try VaultSide(snapshot: remote, index: validate(remote))
        let left = try VaultSide(snapshot: local, index: local == remote ? right.index : validate(local))
        let prior = try base.map { old -> VaultSide in
            if old == remote { return right }
            if old == local { return left }
            return try VaultSide(snapshot: old, index: validate(old))
        }
        try left.index.requireCompatible(right.index)
        if let prior {
            try prior.index.requireCompatible(right.index)
            // For L1/L2/M the incoming M is an already validated decision on
            // R, not a new remote read. It need not tombstone a provisional
            // local-only ID that never existed on GitHub.
            for side in forwarding ? [left] : [left, right] {
                try requireImmutable(prior.index, snapshot: side.snapshot, current: side.index)
                for (identity, path) in prior.index.subjectPaths {
                    if side.index.subjectPaths[identity] == nil && side.index.openDeletes[identity] == nil {
                        throw ContentError(path, "已确认的资料或私人记录缺失，但没有明确的删除记录。请核对版本后重试。")
                    }
                }
            }
        }
        var inputs = VaultInputs(base: prior, local: left, remote: right, remoteCommit: remoteCommit)
        if base == nil || migratingAttachments {
            inputs = try adoptingMigratedAttachments(inputs, forwarding: forwarding)
        }
        return try resolve(inputs, choices: choices, personalScope: personalScope)
    }

    private func resolve(_ inputs: VaultInputs, choices: [String: VaultChoice], personalScope: PersonalScope) throws
        -> VaultMerge
    {
        let remote = inputs.remote, local = inputs.local
        var candidate = remote.snapshot, conflicts = [VaultConflict]()
        var pending = [VaultGroup](), copies = [(VaultGroup, VaultSide)]()
        var madeDecisions = false

        // The local projection may inherit the manifest verbatim without
        // implementing future optional keys. Preserve the remote spelling if
        // no local manifest field was actually changed.
        let path = VaultManifest.path
        if let l = local.snapshot.files[path], let r = remote.snapshot.files[path] {
            let shared = inputs.base?.snapshot.unbasedManifest == true ? nil : inputs.base
            let b = shared?.snapshot.files[path]
            if b == nil, local.index.manifest == remote.index.manifest {
                candidate.files[path] = r
            } else {
                do {
                    candidate.files[path] = try mergingRecord(b, l, r)
                } catch let problem as VaultOverlap {
                    var group = VaultGroup(id: inputs.manifest.vaultId)
                    group.paths.insert(path)
                    let collision = group.conflict(problem, base: shared, local: local, remote: remote)
                    switch choices[collision.id] {
                    case .local, .remote:
                        candidate.files[path] = try mergingRecord(b, l, r, preferred: choices[collision.id])
                    case .both, nil:
                        conflicts.append(collision)
                        pending.append(group)
                    }
                }
            }
        }

        for group in try inputs.groups() {
            try Task.checkCancellation()
            let left = local.files(group.paths), right = remote.files(group.paths)
            let old = inputs.base?.files(group.paths) ?? [:]
            if left == right || left == old { continue }
            var files: [String: VaultBlob]
            if right == old {
                files = left
            } else {
                do {
                    files = try renderGroup(group, inputs: inputs)
                } catch let issue as VaultOverlap {
                    let collision = group.conflict(issue, base: inputs.base, local: local, remote: remote)
                    guard let choice = choices[collision.id] else {
                        conflicts.append(collision)
                        pending.append(group)
                        continue
                    }
                    if issue.needsHistory, choice != .remote {
                        throw ContentError("恢复冲突", "两端都缺少要恢复的原文。请先保留当前云端状态，再从历史中选择原文。")
                    }
                    madeDecisions = true
                    do {
                        files = try renderGroup(group, inputs: inputs, preferred: choice)
                    } catch is VaultOverlap {
                        switch choice {
                        case .local, .remote:
                            files = choice == .local ? left : right
                            try preserveIndependentAssetEdits(
                                in: &files, group: group, inputs: inputs, choice: choice)
                        case .both:
                            if group.ids.contains(where: { local.index.entities[$0] != nil }) {
                                files = right
                                copies.append((group, local))
                            } else {
                                files = left
                                copies.append((group, remote))
                            }
                        }
                    }
                    // Preserve the remote immutable log even if the user elects
                    // the local version. Restoration then adds a new record.
                    for op in group.operations {
                        if let name = remote.index.operationPaths[op] {
                            files[name] = remote.index.operationBlobs[op]
                        }
                    }
                }
            }
            for path in group.paths { candidate.files[path] = nil }
            for (path, ref) in files {
                guard candidate.files[path] == nil else { throw ContentError(path, "目标与其他资料重名，已保留双方。") }
                candidate.files[path] = ref
            }
        }
        for (group, side) in copies {
            try duplicateConflict(group, from: side, into: &candidate, personalScope: personalScope)
        }
        try alignNewDeletionWitnesses(&candidate, inputs: inputs)
        if madeDecisions {
            candidate = try reconcileOperations(
                base: remote.snapshot, local: candidate, baseCommit: inputs.remoteCommit, allowRestore: true)
        }
        let validated = try validate(candidate)
        candidate = try updatingAttributes(candidate, index: validated)
        if candidate.files[".gitattributes"] != remote.snapshot.files[".gitattributes"] {
            _ = try validate(candidate)
        }
        var working = candidate
        if !pending.isEmpty {
            for group in pending {
                let retained = group.paths.union(group.dependentReceipts)
                for path in retained { working.files[path] = nil }
                for (path, ref) in local.files(retained) { working.files[path] = ref }
            }
            working = try updatingAttributes(working)
            _ = try validate(working)
        }
        return .init(candidate: candidate, working: working, conflicts: conflicts)
    }
}
