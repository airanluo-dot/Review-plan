import Foundation
import StudyCore

struct CloudCapture: Sendable {
    let snapshot: Snapshot
    let tree: Tree
    let personalBytes: Data?
    let binding: CloudBinding
    let checkpoint: CloudCheckpoint?
    let assets: CloudAssets
    let queue: [CloudMutation]
    let intent: CloudIntent?
    let choices: CloudDecision?
}

extension Library {
    /// Keep only the immutable scan under write.lock. Hashing and network
    /// work happen outside the lock, followed by a second generation check.
    func capture(
        _ binding: CloudBinding, initial: Bool = false, using assets: CloudAssets? = nil,
        allowFrozen: Bool = false, projecting proposal: CloudBinding? = nil
    ) throws -> CloudCapture {
        try journal.locked {
            let live = try cloud.binding()
            if initial {
                guard live == nil else { throw SyncIssue.changed }
            } else {
                guard live?.key == binding.key, live?.id == binding.id, live?.options == binding.options,
                    live?.connectionRevision == binding.connectionRevision,
                    live?.credentialContext == binding.credentialContext,
                    allowFrozen || (live?.paused == false && live?.disconnected == false)
                else { throw SyncIssue.changed }
            }
            let bound = live ?? binding
            let current = try reload()
            let queue = try cloud.mutations(bound)
            return CloudCapture(
                snapshot: current, tree: tree, personalBytes: privateBytes,
                binding: proposal ?? bound, checkpoint: try cloud.checkpoint(bound),
                assets: try assets ?? cloud.assets(), queue: queue,
                intent: try cloud.intent(bound), choices: try cloud.get(CloudDecision.self, CloudPaths.decisions))
        }
    }
}

extension CloudCapture {
    func verify(_ root: URL, files: CloudFiles, allowInitial: Bool = false) throws {
        let live = try files.binding()
        guard (allowInitial ? live == nil : live == binding),
            try LibraryScope(root: root, home: files.home) == snapshot.libraryScope,
            try FileTree.value("personal.json", root: files.home) == personalBytes,
            try FileTree.matchesGeneration(root, expected: tree.stamps)
        else { throw SyncIssue.changed }
    }

    /// Compose the local side from actual v1 files, portable fields and
    /// immutable operation records. Never recursively upload the selected root.
    func project(
        objects: DiskVaultObjects, seed: VaultSnapshot?, base: VaultSnapshot?,
        manifestBlob: VaultBlob? = nil, compareDeletions: Bool = true, operationBase: String? = nil
    ) throws -> CloudWorkingSet {
        let manifest = binding.manifest
        let format = VaultFormat(objects: objects, budget: binding.options.budget)
        let root = manifest.contentRoot + "/"
        let original = seed ?? VaultSnapshot()
        var next = original
        let oldIndex = try seed.map { try format.inventory($0) }
        let oldTimes = try seed.map { try format.fileTimes(in: $0) } ?? [:]
        if next.files[VaultManifest.path] == nil {
            next.files[VaultManifest.path] = try manifestBlob ?? objects.store(manifest.encoded())
        }
        next.files = next.files.filter {
            !$0.key.hasPrefix(root) && !$0.key.hasPrefix(manifest.syncRoot + "/assets/")
        }
        let (content, catalog) = try ContentMigration.normalized(
            tree.files, catalog: snapshot.catalog, logicalAttachments: tree.logicalPaths)
        let byKey = try assets.byKey()
        var updated = assets
        var moves = [String: String]()
        var proposed = [String: UUID]()
        for mutation in queue {
            for (old, new) in mutation.assetMoves ?? [:] { moves[new] = moves.removeValue(forKey: old) ?? old }
            for entry in mutation.entries
            where entry.path.hasPrefix("content/") && entry.path.split(separator: "/").count >= 6 {
                if let id = entry.entities.first { proposed[String(entry.path.dropFirst(8))] = id }
            }
        }
        var moments = [UUID: FileMoment]()
        for (path, bytes) in content where path.split(separator: "/").count <= 4 {
            try Task.checkCancellation()
            let name = root + path
            if let verified = tree.pagedVersions[path], tree.verifiedModules[path]?.header.version == 1,
                try objects.has(verified, verify: false)
            {
                next.files[name] = verified
                continue
            }
            let oid = GitBlobHash.oid(bytes)
            if let existing = original.files[name], existing.oid == oid, try objects.has(existing, verify: false) {
                next.files[name] = existing
            } else {
                next.files[name] = try objects.store(bytes)
            }
        }
        var seen = Set<UUID>()
        for lesson in catalog.lessons {
            for module in lesson.modules {
                guard !tree.unknownOriginalTimes.contains(module.path) else { continue }
                let prior = oldIndex?.entities[module.id]
                if prior?.blob != next.files[root + module.path] {
                    moments[module.id] = tree.stamps[module.path]?.moment
                } else {
                    moments[module.id] = oldTimes[module.id]
                }
            }
            var registry = oldIndex?.registries[lesson.id] ?? VaultRegistry(lessonId: lesson.id, attachments: [])
            var records = [VaultAttachment]()
            for path in lesson.attachments {
                try Task.checkCancellation()
                let relative = String(path.dropFirst(lesson.path.count + 1))
                let key = CloudAsset.key(lesson.id, relative)
                let prior = byKey[key] ?? moves[key].flatMap { byKey[$0] }
                let entry: CloudAsset
                if let virtual = tree.virtual[path] {
                    guard virtual.availability != .missing else { throw SyncIssue.missing(path) }
                    entry = virtual
                } else {
                    guard let digest = snapshot.assetRevisions[path], let stamp = tree.stamps[path] else {
                        throw SyncIssue.missing(path)
                    }
                    let priorMode = prior?.pendingStorageChoice == true ? nil : prior?.attachment.storage.kind
                    let mode =
                        prior?.conversion ?? priorMode
                        ?? (Int64(stamp.size) > binding.options.gitThreshold ? "lfs" : "git")
                    let lfs = mode == "lfs"
                    guard !lfs || manifest.assetMode == "git-lfs-hybrid",
                        Int64(stamp.size) <= (lfs ? binding.options.lfsObjectLimit : format.budget.maxBlobBytes)
                    else { throw CloudTransportError.capacity }
                    let id = prior?.id ?? proposed[path] ?? UUID()
                    let unchanged = prior?.attachment.contentHash.hex == digest && prior?.isLFS == lfs
                    let ref: VaultBlob
                    if unchanged, let prior, prior.confirmed {
                        ref = prior.blob
                    } else if let stream = tree.streams[path] {
                        ref = try objects.stage(stream, lfs: lfs)
                    } else if let bytes = content[path] {
                        ref = try objects.stage(bytes, lfs: lfs)
                    } else {
                        throw SyncIssue.missing(path)
                    }
                    var attachment =
                        prior?.attachment
                        ?? .init(
                            attachmentId: id, relativePath: relative, byteLength: Int64(stamp.size),
                            mediaType: VaultFormat.mediaType(for: (path as NSString).pathExtension),
                            sha256: digest, storage: .git())
                    attachment.relativePath = relative
                    attachment.byteLength = Int64(stamp.size)
                    attachment.contentHash.hex = digest
                    if !unchanged {
                        let extra = attachment.storage.additional
                        attachment.storage = lfs ? .lfs(digest) : .git(ref.oid)
                        attachment.storage.additional = extra
                    }
                    let clean = unchanged && prior?.confirmed == true
                    let edited = oldIndex?.attachments[id]?.contentHash.hex != digest
                    let moment =
                        tree.unknownOriginalTimes.contains(path)
                        ? nil
                        : (edited ? stamp.moment : oldTimes[id] ?? prior?.moment)
                    entry = CloudAsset(
                        lessonID: lesson.id, path: path, attachment: attachment, blob: ref,
                        availability: clean ? .available : .locallyModified,
                        pinned: prior?.pinned ?? false, lastAccess: prior?.lastAccess ?? Date(),
                        error: unchanged ? prior?.error : nil,
                        confirmed: clean, cacheCopy: clean && prior?.cacheCopy == true,
                        moment: moment, conversion: prior?.conversion)
                }
                guard seen.insert(entry.id).inserted else { throw CloudTransportError.identityChanged }
                updated.items[entry.id] = entry
                next.files[root + path] = entry.blob
                records.append(entry.attachment)
                if !tree.unknownOriginalTimes.contains(path) { moments[entry.id] = entry.moment }
            }
            if !records.isEmpty || oldIndex?.registries[lesson.id] != nil {
                let path = oldIndex?.registryPaths[lesson.id] ?? manifest.registryPath(lesson.id)
                if registry.attachments.count == records.count,
                    registry.attachments.allSatisfy({
                        updated.items[$0.id]?.attachment == $0
                            && updated.items[$0.id]?.lessonID == lesson.id && seen.contains($0.id)
                    }),
                    let ref = original.files[path]
                {
                    next.files[path] = ref
                } else {
                    registry.attachments = records.sorted { $0.id.uuidString < $1.id.uuidString }
                    next.files[path] = try objects.store(registry.encoded())
                }
            }
        }
        next = try format.projectFileTimes(moments, into: next)
        next = try format.projectPersonal(
            snapshot.personal, into: next, scope: binding.personal,
            deviceID: binding.deviceID, previous: seed, timeKeysAreCurrent: true)
        next = try format.updatingAttributes(next)
        if compareDeletions, let base {
            // Only a queue record of an explicit edit may stand in for an
            // absent local file. External renames are matched by entity ID.
            let removed = Set(queue.flatMap(\.entries).filter { $0.after == nil }.map(\.path))
            let prior = try format.inventory(base)
            let nextIndex = try format.inventory(next)
            for (id, entity) in prior.entities where nextIndex.entities[id] == nil {
                let path = "content/" + entity.path.dropFirst(root.count)
                if entity.kind == "block", next.files[entity.path] != nil { continue }
                let deletedParent =
                    entity.kind == "attachment"
                    && entity.parentId.map { parent in
                        prior.entities[parent].map { removed.contains("content/" + $0.path.dropFirst(root.count)) }
                            ?? false
                    } == true
                guard
                    deletedParent || removed.contains(String(path))
                        || queue.contains(where: {
                            $0.entries.contains { $0.entities.contains(id) && $0.after == nil }
                        })
                else { throw SyncIssue.missing(String(path)) }
            }
        }
        var permission = RestorePermissions(capture: self, objects: objects)
        next = try format.reconcileOperations(
            base: base, local: next, baseCommit: operationBase ?? binding.confirmedCommit,
            allowRestore: true
        ) { try permission.permits($0) }
        return .init(
            snapshot: next, assets: updated, signature: try objects.save(next), source: tree,
            personal: snapshot.personal, privateBytes: personalBytes, mutations: queue)
    }
}
