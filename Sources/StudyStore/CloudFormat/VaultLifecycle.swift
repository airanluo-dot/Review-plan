import Foundation
import StudyCore

extension VaultFormat {
    func inspectOperations(_ snapshot: VaultSnapshot, index: inout VaultIndex) throws {
        let manifest = index.manifest
        let deleted = manifest.syncRoot + "/tombstones/", restored = manifest.syncRoot + "/restores/"
        var removed = Set<UUID>()
        var knownRoles = [UUID: String]()
        for (path, ref) in snapshot.files where path.hasPrefix(deleted) || path.hasPrefix(restored) {
            let id: UUID, subject: VaultSubject, base: String
            let data = try objects.readChecked(ref, limit: budget.maxTextBytes)
            if path.hasPrefix(deleted) {
                let item = try VaultTombstone.decode(data)
                id = item.id
                subject = item.subject
                base = item.baseCommit
                guard item.vaultId == manifest.vaultId, path == item.path(in: manifest) else {
                    throw VaultWire.error("tombstones")
                }
                if let evidence = item.additional["observedPath"] {
                    guard let observed = evidence.text else { throw VaultWire.error("observedPath") }
                    try ContentPath.validate(observed)
                    let allowed: String
                    if subject.kind == "attachment" {
                        allowed = manifest.syncRoot + "/assets/"
                    } else if subject.scope != nil || subject.kind == "review-event" {
                        allowed = manifest.stateRoot + "/"
                    } else {
                        allowed = manifest.contentRoot + "/"
                    }
                    guard observed.hasPrefix(allowed) else { throw VaultWire.error("observedPath") }
                    index.historyRequirements[base, default: []].insert(observed)
                    if let parent = item.parentWitness(path: observed) {
                        try ContentPath.validate(parent)
                        guard parent.hasPrefix(manifest.contentRoot + "/") else {
                            throw VaultWire.error("parentId")
                        }
                        index.historyRequirements[base, default: []].insert(parent)
                    }
                }
                index.tombstones[id] = item
            } else {
                let item = try VaultRestore.decode(data)
                id = item.id
                subject = item.subject
                base = item.baseCommit
                guard item.vaultId == manifest.vaultId, path == item.path(in: manifest) else {
                    throw VaultWire.error("restores")
                }
                index.restores[id] = item
                removed.insert(item.restoresDeletionId)
            }
            guard id != manifest.vaultId, subject.id != manifest.vaultId, id != subject.id,
                index.entities[id] == nil,
                index.operationPaths[id] == nil, base.contains(where: { $0 != "0" })
            else { throw ContentError(path, "删除或恢复的操作编号重复，或其基线无效。") }
            if subject.scope == nil {
                guard index.entities[subject.id].map({ $0.kind == subject.kind }) ?? true,
                    knownRoles[subject.id].map({ $0 == subject.kind }) ?? true
                else {
                    throw ContentError(path, "已删除的编号不能被不同类型的实体复用。")
                }
                knownRoles[subject.id] = subject.kind
            }
            index.operationPaths[id] = path
            index.operationBlobs[id] = ref
            index.historyRequirements[base, default: []].insert(VaultManifest.path)
        }
        for record in index.restores.values {
            guard let deletion = index.tombstones[record.restoresDeletionId],
                deletion.subject == record.subject, deletion.baseCommit != record.baseCommit
            else { throw ContentError(record.path(in: manifest), "恢复没有引用相同资料库、身份与类型下的在先删除。") }
            index.historyRequirements[record.baseCommit, default: []].insert(deletion.path(in: manifest))
        }
        for record in index.tombstones.values where !removed.contains(record.id) {
            index.openDeletes[record.subject, default: []].append(record.id)
        }
    }

    /// Verify against fixed trees fetched by the caller *after* proving their
    /// ancestry. Never infer causality from wall time or a bare JSON assertion.
    public func verifyHistory(_ index: VaultIndex, trees: [String: VaultSnapshot]) throws {
        try verifyHistory(index, trees: trees, inherited: [])
    }

    func verifyHistory(_ index: VaultIndex, trees: [String: VaultSnapshot], inherited: Set<String>) throws {
        for (commit, paths) in index.historyRequirements where !inherited.contains(commit) {
            guard let tree = trees[commit], paths.allSatisfy({ tree.files[$0] != nil }),
                index.historyExclusions[commit]?.allSatisfy({ tree.files[$0] == nil }) ?? true
            else {
                throw CloudTransportError.historyUnknown
            }
            let witness = try tree.manifest(using: objects)
            guard witness.vaultId == index.manifest.vaultId, witness.roots == index.manifest.roots else {
                throw CloudTransportError.identityChanged
            }
        }
        let byBase = Dictionary(grouping: index.tombstones.values, by: \.baseCommit)
        for (commit, deletions) in byBase where !inherited.contains(commit) {
            guard let tree = trees[commit] else { throw CloudTransportError.historyUnknown }
            var legacy: VaultIndex?
            var documents = [String: (id: UUID, blocks: Set<UUID>)]()
            var registries = [String: (id: UUID, assets: Set<UUID>)]()
            var folderIDs = [String: UUID]()
            func folder(_ key: String) throws -> UUID {
                if let known = folderIDs[key] { return known }
                guard let blob = tree.files[key] else { throw CloudTransportError.historyUnknown }
                let bytes = try objects.readChecked(blob, limit: budget.maxTextBytes)
                try VaultWire.checkedJSON(bytes)
                let header = try Header.read(bytes, at: key)
                guard header.version == 1 else { throw CloudTransportError.historyUnknown }
                folderIDs[key] = header.id
                return header.id
            }
            for deletion in deletions {
                try Task.checkCancellation()
                guard tree.files[deletion.path(in: index.manifest)] == nil else {
                    throw CloudTransportError.historyUnknown
                }
                if let path = deletion.additional["observedPath"]?.text {
                    guard let ref = tree.files[path] else { throw CloudTransportError.historyUnknown }
                    if let parent = deletion.parentWitness(path: path), try folder(parent) != deletion.parentId {
                        throw CloudTransportError.historyUnknown
                    }
                    let kind = deletion.entityKind
                    if kind == "module" || kind == "block" {
                        if documents[path] == nil {
                            guard path.lowercased().hasSuffix(".md"),
                                path.dropFirst(index.manifest.contentRoot.count + 1).split(separator: "/").count
                                    == 4
                            else { throw CloudTransportError.historyUnknown }
                            let facts = try documentFacts(ref, path: path)
                            documents[path] = (facts.id, Set(facts.blockIDs))
                        }
                        guard let document = documents[path] else { throw CloudTransportError.historyUnknown }
                        if kind == "module" {
                            guard document.id == deletion.entityId else { throw CloudTransportError.historyUnknown }
                        } else {
                            guard document.blocks.contains(deletion.entityId),
                                deletion.parentId == nil || document.id == deletion.parentId
                            else { throw CloudTransportError.historyUnknown }
                        }
                    } else if kind == "attachment" {
                        if registries[path] == nil {
                            let record = try VaultRegistry.decode(
                                objects.readChecked(ref, limit: budget.maxTextBytes))
                            guard path.lowercased() == index.manifest.registryPath(record.lessonId).lowercased()
                            else {
                                throw CloudTransportError.historyUnknown
                            }
                            registries[path] = (record.lessonId, Set(record.attachments.map(\.id)))
                        }
                        guard let registry = registries[path], registry.assets.contains(deletion.entityId),
                            deletion.parentId == nil || registry.id == deletion.parentId
                        else {
                            throw CloudTransportError.historyUnknown
                        }
                    } else if ["course", "unit", "lesson"].contains(kind) {
                        let level = path.dropFirst(index.manifest.contentRoot.count + 1).split(separator: "/").count
                        guard path.hasSuffix("/review.json"), [2: "course", 3: "unit", 4: "lesson"][level] == kind,
                            kind != "course" || deletion.parentId == nil, try folder(path) == deletion.entityId
                        else { throw CloudTransportError.historyUnknown }
                    } else {
                        try verifyPrivateWitness(deletion, path: path, blob: ref, manifest: index.manifest)
                    }
                } else if deletion.subject.scope == nil, deletion.entityKind != "review-event" {
                    // Older writers did not include a witness path. Scan the
                    // pinned inventory once per commit, never once per block.
                    if legacy == nil { legacy = try inventory(tree) }
                    guard let entity = legacy?.entities[deletion.entityId], entity.kind == deletion.entityKind,
                        deletion.parentId == nil || deletion.parentId == entity.parentId
                    else { throw CloudTransportError.historyUnknown }
                } else {
                    let category = deletion.stateCategory ?? "review-events"
                    let path =
                        index.manifest.stateRoot + "/" + category + "/" + deletion.entityId.vaultString + ".json"
                    guard let ref = tree.files[path] else { throw CloudTransportError.historyUnknown }
                    try verifyPrivateWitness(deletion, path: path, blob: ref, manifest: index.manifest)
                }
            }
        }
        for item in index.restores.values where !inherited.contains(item.baseCommit) {
            guard let deletion = index.tombstones[item.restoresDeletionId],
                let original = index.operationBlobs[deletion.id],
                let tree = trees[item.baseCommit], tree.files[deletion.path(in: index.manifest)] == original,
                tree.files[item.path(in: index.manifest)] == nil
            else { throw CloudTransportError.historyUnknown }
        }
        for intake in Array(index.claims.values) + Array(index.receipts.values)
        where !inherited.contains(intake.sourceCommit) {
            guard let tree = trees[intake.sourceCommit],
                intake.sourceEntries.allSatisfy({ tree.files[$0.originalPath] == $0.blob })
            else { throw CloudTransportError.historyUnknown }
        }
    }

    private func verifyPrivateWitness(
        _ deletion: VaultTombstone, path: String, blob: VaultBlob, manifest: VaultManifest
    ) throws {
        let subject = deletion.subject
        let category = subject.scope ?? "review-events"
        guard path == manifest.stateRoot + "/" + category + "/" + subject.id.vaultString + ".json",
            try personalRecord(blob, category: category).id == subject.id
        else { throw CloudTransportError.historyUnknown }
    }

    /// Preserve observed operations and consumed receipts byte-for-byte. This
    /// applies equally to old clients returning after a long offline interval.
    func requireImmutable(_ old: VaultIndex, snapshot: VaultSnapshot, current: VaultIndex) throws {
        try old.requireCompatible(current)
        for (id, reference) in old.eventBlobs {
            if let now = current.eventBlobs[id], now != reference {
                throw ContentError("复习事件", "同一编号的复习事件被修改。请先核对原记录。")
            }
        }
        for (id, path) in old.operationPaths {
            guard snapshot.files[path] == old.operationBlobs[id] else {
                throw ContentError(path, "已确认的删除或恢复记录被修改或移除。请核对历史。")
            }
        }
        for (id, receipt) in old.receipts {
            guard current.receipts[id] == receipt, current.intakeBlobs[id] == old.intakeBlobs[id] else {
                throw ContentError(receipt.path(in: old.manifest), "已消费的收件箱回执不可修改。")
            }
        }
        for (id, claim) in old.claims {
            if let receipt = current.receipts[id] {
                guard receipt.sourceEntries == claim.sourceEntries, receipt.sourceCommit == claim.sourceCommit
                else { throw VaultWire.error("sourceEntries") }
            } else {
                guard current.claims[id] == claim, current.intakeBlobs[id] == old.intakeBlobs[id]
                else { throw ContentError(claim.path(in: old.manifest), "领取记录已改变，请先核对云端原件。") }
            }
        }
    }

    /// Called only after the local journal has established an explicit remove
    /// or restore. Eviction and missing, unclassified files must bypass it.
    public func reconcileOperations(
        base: VaultSnapshot?, local: VaultSnapshot, baseCommit: String?, allowRestore: Bool = false,
        permitsDeletion: ((VaultTombstone) throws -> Bool)? = nil
    ) throws -> VaultSnapshot {
        guard let base else {
            _ = try validate(local)
            return local
        }
        let before = try validate(base)
        let now = try inspect(local, enforcingLifecycle: false)
        try requireImmutable(before, snapshot: local, current: now)
        var result = local
        for (subject, path) in before.subjectPaths
        where now.subjectPaths[subject] == nil && now.openDeletes[subject] == nil {
            guard let baseCommit, VaultWire.gitOID(baseCommit) else { throw CloudTransportError.historyUnknown }
            let parent = before.entities[subject.id]?.parentId
            let observed: String
            if subject.kind == "attachment" {
                guard let lesson = parent, let registry = before.registryPaths[lesson] else {
                    throw CloudTransportError.invalidObject
                }
                observed = registry
            } else {
                observed = path
            }
            let item = VaultTombstone(
                vaultId: before.manifest.vaultId, entityId: subject.id, entityKind: subject.kind,
                baseCommit: baseCommit,
                parentId: subject.scope == nil ? parent : nil, stateCategory: subject.scope,
                additional: ["observedPath": .text(observed)])
            result.files[item.path(in: before.manifest)] = try objects.store(item.encoded())
        }
        for (subject, deletions) in now.openDeletes where now.subjectPaths[subject] != nil {
            guard allowRestore, let baseCommit, VaultWire.gitOID(baseCommit) else {
                throw ContentError(now.subjectPaths[subject] ?? "", "内容曾被删除。请选择恢复后再发布。")
            }
            for id in deletions {
                guard let deleted = before.tombstones[id] else { throw CloudTransportError.historyUnknown }
                guard try permitsDeletion?(deleted) ?? true else {
                    throw ContentError(now.subjectPaths[subject] ?? "", "这个版本已被删除，尚未确认恢复。请核对回收站或版本历史，本机资料已保留。")
                }
                let restore = VaultRestore(
                    vaultId: now.manifest.vaultId, entityId: subject.id, entityKind: subject.kind,
                    baseCommit: baseCommit, parentId: deleted.parentId, restoresDeletionId: id,
                    stateCategory: subject.scope)
                result.files[restore.path(in: now.manifest)] = try objects.store(restore.encoded())
            }
        }
        _ = try validate(result)
        return result
    }
}

private extension VaultTombstone {
    func parentWitness(path: String) -> String? {
        guard parentId != nil else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        switch entityKind {
        case "unit", "lesson": return (folder as NSString).deletingLastPathComponent + "/review.json"
        case "module": return folder + "/review.json"
        default: return nil
        }
    }
}

extension VaultIndex {
    /// The attachment UUID is recorded in the lesson registry. For headers
    /// and blocks the identity is recorded in the actual source document.
    func witnessPath(for subject: VaultSubject) -> String? {
        if subject.kind == "attachment" {
            guard let owner = entities[subject.id]?.parentId else { return nil }
            return registryPaths[owner]
        }
        return subjectPaths[subject]
    }
}

extension VaultFormat {
    /// After a move conflict the working tree may still use the common
    /// ancestor's path while the confirmed commit already has the new name.
    /// A subsequent explicit local deletion must cite the correct witness in
    /// that commit. Change only a never-published operation on this exact HEAD,
    /// retaining its deletion ID. Never rewrite an observed immutable record.
    func alignNewDeletionWitnesses(_ candidate: inout VaultSnapshot, inputs: VaultInputs) throws {
        guard let base = inputs.base else { return }
        let remote = inputs.remote.index, local = inputs.local.index
        for deletion in local.tombstones.values {
            let subject = deletion.subject, path = deletion.path(in: local.manifest)
            guard deletion.baseCommit == inputs.remoteCommit,
                base.index.operationPaths[deletion.id] == nil, remote.operationPaths[deletion.id] == nil,
                candidate.files[path] == local.operationBlobs[deletion.id],
                let observed = deletion.additional["observedPath"]?.text,
                base.index.witnessPath(for: subject) == observed
            else { continue }
            guard let confirmed = remote.witnessPath(for: subject) else {
                // The same explicit deletion was already fulfilled by the
                // current head. An absent object cannot witness a new delete.
                if remote.openDeletes[subject] != nil { candidate.files[path] = nil }
                continue
            }
            let parent = subject.scope == nil ? remote.entities[subject.id]?.parentId : nil
            if confirmed.utf8.elementsEqual(observed.utf8), parent == deletion.parentId { continue }
            var fields = deletion.fields
            fields["observedPath"] = .text(confirmed)
            fields["parentId"] = parent.map(VaultValue.uuid)
            let witnessed = try VaultTombstone(fields: fields)
            candidate.files[path] = try objects.store(witnessed.encoded())
        }
    }
}
