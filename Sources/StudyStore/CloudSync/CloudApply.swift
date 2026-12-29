import Foundation
import StudyCore

/// Only differences get installed. Original bytes move with their identity.
/// An unmaterialized asset participates in validation but is never written as
/// an empty file, pointer, temporary alias or synthetic PDF.
private struct LocalApplication {
    var before = Files()
    var after = Files()
    var streams = [String: StreamPatch]()
    var times = FileMoments()
    var originalTimes = FileMoments()
    var assets = CloudAssets()
    var provenance = TimeProvenance()
    var state: Personal
    let resultingCatalog: Catalog
    var independentPrivateIDs = Set<UUID>()

    init(
        working: VaultSnapshot, confirmed: VaultSnapshot, latest: CloudWorkingSet,
        captured: CloudCapture, objects: DiskVaultObjects, format: VaultFormat, unresolved: Set<String>
    ) throws {
        let projected = try format.validate(working)
        let published = try format.validate(confirmed)
        if !unresolved.isEmpty {
            // Private data has one on-disk file but is published per identity.
            // A whole queued operation may be acknowledged only if every
            // affected identity belongs to a confirmed independent group.
            for (id, entity) in published.entities where !unresolved.contains(entity.path) {
                independentPrivateIDs.insert(id)
            }
            for (path, id) in published.statePaths where !unresolved.contains(path) {
                independentPrivateIDs.insert(id)
            }
            for (path, owner) in published.stateOwners where unresolved.contains(path) {
                independentPrivateIDs.remove(owner)
                if let id = published.statePaths[path] { independentPrivateIDs.remove(id) }
            }
        }
        let prefix = projected.manifest.contentRoot + "/"
        let moments = try format.fileTimes(in: working)
        let tree = captured.tree
        var output = Files()
        var originals = [String: DiskFile]()
        var verified = [String: StudyModule]()
        var pageFiles = [String: DiskFile]()
        var unchangedPages = Set<String>()
        var virtual = Set<String>()
        var dates = FileMoments()
        var used = Set<UUID>()
        assets = latest.assets
        state = try format.applyPersonal(
            from: working, to: captured.snapshot.personal, scope: captured.binding.personal,
            deviceID: captured.binding.deviceID, previous: latest.snapshot,
            migratingAttachments: captured.checkpoint == nil)
        let localIndex = try format.inventory(latest.snapshot)
        let byKey = try latest.assets.byKey()
        for (id, entity) in projected.entities where entity.kind != "block" {
            try Task.checkCancellation()
            guard entity.path.hasPrefix(prefix) else { throw CloudTransportError.unsafeRoute }
            let path = String(entity.path.dropFirst(prefix.count))
            let previous = localIndex.entities[id].map { String($0.path.dropFirst(prefix.count)) }
            if entity.kind == "attachment" {
                guard let item = projected.attachments[id], let lesson = entity.parentId else {
                    throw CloudTransportError.invalidObject
                }
                let prior = latest.assets.items[id] ?? byKey[CloudAsset.key(lesson, item.relativePath)]
                let from = previous ?? prior?.path ?? path
                let confirmed = published.attachments[id] == item && published.entities[id]?.blob == entity.blob
                let match = tree.origin(from) == item.contentHash.hex && tree.stamps[from] != nil
                let resident = match && (tree.files[from] != nil || tree.streams[from] != nil)
                let originTime = moments[id]
                var availability: CloudAvailability =
                    resident ? (confirmed ? .available : .locallyModified) : .remoteOnly
                if resident {
                    output[path] = tree.files[from]
                    originals[path] = tree.streams[from]
                    dates[path] = originTime ?? tree.stamps[from]?.moment
                } else {
                    guard confirmed || prior?.confirmed == true else {
                        throw ContentError(path, "此版本的附件还没有可靠的原件，已保留当前资料。")
                    }
                    if prior?.availability == .evicted && prior?.attachment.contentHash == item.contentHash {
                        availability = .evicted
                    }
                    if prior?.availability == .failed && prior?.attachment.contentHash == item.contentHash {
                        availability = .failed
                    }
                    virtual.insert(path)
                }
                let asset = CloudAsset(
                    lessonID: lesson, path: path, attachment: item, blob: entity.blob,
                    availability: availability, pinned: prior?.pinned ?? false,
                    lastAccess: prior?.lastAccess ?? Date(),
                    error: availability == .failed || !confirmed ? prior?.error : nil, confirmed: confirmed,
                    cacheCopy: resident && prior?.cacheCopy == true && confirmed, moment: originTime)
                try asset.validate()
                if originTime == nil { provenance.unknown[asset.key] = item.contentHash.hex }
                assets.items[id] = asset
                used.insert(id)
            } else {
                if entity.kind == "module", moments[id] == nil {
                    provenance.unknown["module:\(id)"] = entity.blob.oid
                }
                if tree.pagedVersions[path] == entity.blob, let cached = tree.verifiedModules[path] {
                    output[path] = tree.files[path]
                    verified[path] = cached
                    unchangedPages.insert(path)
                } else if let local = tree.files[path], GitBlobHash.oid(local) == entity.blob.oid {
                    output[path] = local
                } else if projected.gitBytes > 24 << 20, entity.kind == "module", entity.blob.size >= 8192 {
                    let bytes = try objects.read(entity.blob)
                    let page = try objects.page(for: entity.blob, verified: true)
                    verified[path] = try objects.pagedModule(bytes, page: page, path: path)
                    output[path] = page
                    pageFiles[path] = try DiskFile(objects.url(entity.blob))
                } else {
                    output[path] = try objects.read(entity.blob)
                }
                if let instant = moments[id] {
                    dates[path] = instant
                } else if let previous, latest.snapshot.files[prefix + previous] == entity.blob {
                    dates[path] = tree.stamps[previous]?.moment
                }
            }
        }
        for id in Array(assets.items.keys) where !used.contains(id) {
            guard let old = assets.items[id] else { continue }
            // Keep the stable ID available across local trash/restore. A
            // migrated provisional ID for an adopted remote asset is retired.
            if projected.entities[old.lessonID] == nil {
                assets.items[id]?.removed = true
            } else {
                assets.items[id] = nil
            }
        }
        let logical = virtual.union(originals.keys)
        let checked = try Catalog(
            files: output, previous: captured.snapshot.catalog, logicalAttachments: logical,
            verifiedModules: verified)
        resultingCatalog = checked
        try state.checkRoles(in: checked)
        try captured.snapshot.learningArchive.checkOwnership(in: checked, personal: state, assets: assets)
        try ContentPath.validateFiles(
            try output.merging(tree.loose) { _, _ in
                throw ContentError("", "远端资料与本机散件重名，未覆盖本机原件。")
            }, logicalAttachments: logical)

        for key in Set(tree.files.keys).union(output.keys).union(tree.streams.keys).union(originals.keys) {
            let path = "content/" + key
            let oldTime = tree.stamps[key]?.moment
            let moment = dates[key]
            if unchangedPages.contains(key) && (moment == nil || oldTime == moment) { continue }
            if let newFile = pageFiles[key] {
                before[path] = tree.files[key]
                streams[path] = .init(after: newFile, immutableSource: true)
                originalTimes[path] = oldTime
                times[path] = moment
                continue
            }
            let hasStream = tree.streams[key] != nil || originals[key] != nil
            let changed = tree.files[key] != output[key] || tree.streams[key]?.sha256 != originals[key]?.sha256
            if !changed && (moment == nil || oldTime == moment) { continue }
            before[path] = tree.files[key]
            after[path] = output[key]
            originalTimes[path] = oldTime
            if output[key] != nil || originals[key] != nil { times[path] = moment }
            if hasStream { streams[path] = .init(before: tree.streams[key], after: originals[key]) }
        }
        if state != captured.snapshot.personal {
            before[Journal.state] = captured.personalBytes
            after[Journal.state] = try state.encoded()
        }
    }
}

extension CloudCoordinator {
    /// Captured L1 remains available even if C is confirmed after a process
    /// restart. Bring M forward over L2 before advancing any local checkpoint.
    func apply(_ batch: CloudBatch, binding: CloudBinding, loader: CloudReader) async throws {
        guard batch.phase == .published || batch.phase == .pull, let commit = batch.commit,
            let tree = batch.tree
        else { throw CloudTransportError.publicationFailed }
        progress(.init(.applying))
        let objects = loader.objects, format = loader.format
        let local = try objects.snapshot(batch.local)
        let candidate = try objects.snapshot(batch.candidate)
        let initial = try objects.snapshot(batch.working)
        let captured = try await library.capture(binding)
        let latest = try captured.project(objects: objects, seed: local, base: local, operationBase: commit)
        var working = initial
        var conflicts = batch.conflicts
        var anchor = try objects.snapshot(batch.nextBase)
        if latest.snapshot != local {
            let merged = try format.merge(
                base: local, local: latest.snapshot, remote: initial,
                remoteCommit: commit, migratingAttachments: captured.checkpoint == nil, forwarding: true,
                personalScope: binding.personal)
            working = merged.working
            for conflict in merged.conflicts {
                for path in conflict.paths { anchor.files[path] = local.files[path] }
                conflicts.removeAll { $0.groupID == conflict.groupID }
                conflicts.append(conflict)
            }
        }
        _ = try format.validate(anchor)
        let workingRef = try objects.save(working)
        let baseRef = try objects.save(anchor)
        var checkpoint = CloudCheckpoint(
            key: binding.key, commit: commit, tree: tree,
            etag: batch.expectedHead == commit ? batch.etag : nil,
            confirmed: batch.candidate, base: baseRef, working: workingRef,
            conflicts: conflicts, migrationCompleted: true,
            inbox: try CloudInboxOutline(
                remote: candidate,
                manifest: binding.manifest, objects: objects))
        checkpoint.historyProof = checkpoint.expectedHistory
        // Only conflicts present in the captured batch can prevent its
        // acknowledgement. A new L2 conflict found while forwarding M belongs
        // to a later revision, even when it shares L1's document path.
        let unresolved = Set(batch.conflicts.flatMap(\.paths)).union(batch.deferredPaths ?? [])
        var plan = try LocalApplication(
            working: working, confirmed: candidate, latest: latest,
            captured: captured, objects: objects, format: format, unresolved: unresolved)
        checkpoint.appliedProfile = Digest.of(plan.after[Journal.state] ?? captured.personalBytes ?? Data())
        let prefix = binding.manifest.contentRoot + "/"
        var updated = captured.binding
        updated.repository = loader.repository
        updated.reviewedRemote = nil
        updated.confirmedCommit = commit
        updated.manifest = try candidate.manifest(using: objects)
        updated.retryAfter = nil
        if !batch.writeBlocked && conflicts.isEmpty && batch.deferredPaths == nil
            && captured.queue.allSatisfy({
                $0.revision <= batch.capturedRevision && batch.capturedIDs.contains($0.id)
            })
        {
            updated.lastSync = Date()
        }
        let writer = await library.journal
        try writer.locked {
            try captured.verify(library.root, files: files)
            // The cloud never owns learning files. A local entry may still
            // have been added after capture with an ID used by this remote.
            if captured.snapshot.learningIssue == nil {
                let fresh = try LearningArchive.load(home: writer.home, previous: captured.snapshot.learningArchive)
                try fresh.checkOwnership(in: plan.resultingCatalog, personal: plan.state, assets: plan.assets)
            }
            guard try files.batch(updated)?.id == batch.id, try files.assets() == captured.assets else {
                throw SyncIssue.changed
            }
            for path in [
                CloudPaths.binding, CloudPaths.checkpoint, CloudPaths.assets, CloudPaths.provenance,
                CloudPaths.decisions,
                CloudPaths.batch,
            ] {
                plan.before[path] = try files.bytes(path)
            }
            if let earlier = captured.checkpoint?.conflicts, !earlier.isEmpty {
                var retained = try files.get([VaultConflict].self, CloudPaths.preserved) ?? []
                let existing = Set(retained.map(\.id)).union(conflicts.map(\.id))
                let settled = earlier.filter { !existing.contains($0.id) }
                if !settled.isEmpty {
                    retained.insert(contentsOf: settled, at: 0)
                    plan.before[CloudPaths.preserved] = try files.bytes(CloudPaths.preserved)
                    plan.after[CloudPaths.preserved] = try CloudFiles.encode(retained)
                }
            }
            plan.after[CloudPaths.binding] = try CloudFiles.encode(updated)
            plan.after[CloudPaths.checkpoint] = try CloudFiles.encode(checkpoint)
            plan.after[CloudPaths.assets] = try CloudFiles.encode(plan.assets)
            plan.after[CloudPaths.provenance] = try plan.provenance.data()
            if let operation = batch.intent, try files.intent(updated)?.id == operation {
                plan.before[CloudPaths.importIntent] = try files.bytes(CloudPaths.importIntent)
            }
            for mutation in captured.queue
            where mutation.revision <= batch.capturedRevision
                && batch.capturedIDs.contains(mutation.id) && !batch.writeBlocked
            {
                if !unresolved.isEmpty
                    && (mutation.kind == .migration
                        || mutation.entries.contains(where: { entry in
                            if entry.path == Journal.state {
                                return entry.entities.isEmpty
                                    || !entry.entities.allSatisfy(plan.independentPrivateIDs.contains)
                            }
                            return unresolved.contains(entry.path)
                                || unresolved.contains(prefix + entry.path.dropFirst("content/".count))
                        }))
                {
                    continue
                }
                plan.before[mutation.path] = try files.bytes(mutation.path)
            }
            var reserved = plan.after.values.reduce(Int64(0)) { $0 + Int64($1.count) }
            for stream in plan.streams.values {
                reserved += (stream.after?.size ?? 0) * 2
                reserved += stream.before?.size ?? 0
            }
            try objects.checkSpace(reserved)
            let privateOnly =
                plan.streams.isEmpty && plan.times.isEmpty
                && plan.after[Journal.state] != nil
                && Set(plan.before.keys).union(plan.after.keys).allSatisfy {
                    $0 == Journal.state || CloudPaths.isControl($0)
                }
            let onlyReviews = try privateOnly && plan.state.onlyAppendsReviews(to: captured.snapshot.personal)
            try writer.commit(
                title: "合并 GitHub 资料", before: plan.before, after: plan.after,
                times: plan.times, originalTimes: plan.originalTimes,
                streams: plan.streams, recordSync: false, appendOnlyReviews: onlyReviews)
            try? files.removePrivateRevisions(captured.queue, keeping: files.mutations(updated))
        }
    }
}
