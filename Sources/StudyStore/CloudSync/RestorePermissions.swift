import Foundation
import StudyCore

/// Scope an explicit restore to the versions the local transaction actually
/// observed. A concurrent, unrelated resurrection must not borrow its intent.
/// Snapshot references avoid walking a complete vault on each local save.
struct RestorePermissions {
    let capture: CloudCapture
    let objects: DiskVaultObjects

    private var contents = [UUID: Set<VaultBlob>]()
    private var privateRecords = [VaultSubject: Set<VaultBlob>]()
    private var snapshots = [VaultBlob: VaultSnapshot]()
    private var indexed = false
    private var unresolvedOriginalTimes = false

    init(capture: CloudCapture, objects: DiskVaultObjects) {
        self.capture = capture
        self.objects = objects
    }

    mutating func permits(_ deletion: VaultTombstone) throws -> Bool {
        if !indexed {
            try index()
            indexed = true
        }
        let sources = deletion.subject.scope == nil ? contents[deletion.entityId] : privateRecords[deletion.subject]
        let key = deletion.path(in: capture.binding.manifest)
        for version in sources ?? [] {
            if snapshots[version] == nil { snapshots[version] = try objects.snapshot(version) }
            guard let record = snapshots[version]?.files[key] else { continue }
            if try VaultTombstone.decode(objects.readChecked(record, limit: Int64(ContentPath.maxText))) == deletion
            {
                return true
            }
        }
        if deletion.subject.scope == "time-overrides" && unresolvedOriginalTimes {
            throw ContentError("附件时间", "待传记录缺少可核对的附件编号，不能按同名文件恢复时间。已保留本机记录，请核对原件后再指定日期。")
        }
        return false
    }

    /// A pre-extension time revision has only a path key. Accept it only if
    /// every recorded witness agrees with the live UUID and no queued edit
    /// touched that path. A later occupant never inherits this permission.
    private mutating func legacyOwner(
        key: String, asset: CloudAsset?, witnesses: [VaultBlob]
    ) throws -> UUID? {
        guard let asset,
            !capture.queue.contains(where: { operation in
                operation.assetMoves?[key] != nil || operation.assetMoves?.values.contains(key) == true
                    || operation.entries.contains { $0.path == "content/" + asset.path }
            })
        else { return nil }
        let path = capture.binding.manifest.registryPath(asset.lessonID)
        for version in witnesses {
            if snapshots[version] == nil { snapshots[version] = try objects.snapshot(version) }
            guard let snapshot = snapshots[version],
                let ref = snapshot.files[path]
                    ?? snapshot.files.first(where: { $0.key.lowercased() == path.lowercased() })?.value
            else { return nil }
            let registry = try VaultRegistry.decode(objects.readChecked(ref, limit: Int64(ContentPath.maxText)))
            guard registry.lessonId == asset.lessonID,
                registry.attachments.contains(where: {
                    $0.id == asset.id && $0.relativePath.utf8.elementsEqual(asset.attachment.relativePath.utf8)
                })
            else { return nil }
        }
        return asset.id
    }

    private mutating func index() throws {
        let files = CloudFiles(home: objects.home)
        let known = try capture.assets.byKey()
        for item in capture.queue {
            try Task.checkCancellation()
            let witnesses: [VaultBlob]
            if let captured = item.witnessedSnapshots {
                witnesses = captured
            } else if let point = capture.checkpoint, point.commit == item.baseCommit {
                // A pre-extension queue can prove no later deletion than its
                // own recorded head. Never substitute a newer commit here.
                witnesses = [point.confirmed]
            } else {
                continue
            }
            guard !witnesses.isEmpty else { continue }
            for change in item.entries where change.after != nil {
                if item.kind == .restore && change.path.hasPrefix("content/") {
                    for id in change.entities { contents[id, default: []].formUnion(witnesses) }
                }
                guard change.path == Journal.state, let reference = change.privateRevision else { continue }
                let data = try files.privateRevision(reference)
                let revision = try JSONDecoder().decode(LocalStudyRevision.self, from: data)
                for id in revision.entries.keys {
                    privateRecords[.state("entries", id: id), default: []].formUnion(witnesses)
                }
                for id in Set(revision.boards.keys).union(revision.copies.map(\.lesson)) {
                    privateRecords[.state("boards", id: id), default: []].formUnion(witnesses)
                }
                for id in revision.positions.keys {
                    privateRecords[.state("positions", id: id), default: []].formUnion(witnesses)
                }
                for key in revision.times.keys {
                    let id: UUID?
                    if key.hasPrefix("module:") {
                        id = UUID(uuidString: String(key.dropFirst(7)))
                    } else if let owners = revision.timeOwners {
                        id = owners[key]
                    } else {
                        id = try legacyOwner(key: key, asset: known[key], witnesses: witnesses)
                    }
                    if let id {
                        privateRecords[.state("time-overrides", id: id), default: []].formUnion(witnesses)
                    } else {
                        unresolvedOriginalTimes = true
                    }
                }
            }
        }
    }
}

extension CloudFiles {
    func restoreWitnesses(
        for entries: [CloudMutation.Entry], kind: CloudMutation.Kind, binding: CloudBinding
    ) throws -> [VaultBlob]? {
        guard kind == .restore || entries.contains(where: { $0.privateRevision != nil }) else { return nil }
        var known = [VaultBlob]()
        if let point = try checkpoint(binding) { known.append(point.confirmed) }
        // The user can restore their own deletion while that deletion's
        // conditional publish is pending. The unseen other writer's remote
        // side of the batch is not evidence of user confirmation.
        if let local = try batch(binding)?.local, !known.contains(local) { known.append(local) }
        return known
    }
}
