import Foundation
import StudyCore

struct StreamPatch {
    var before: DiskFile?
    var after: DiskFile?
    var immutableSource = false
}

extension Journal {
    func diskFile(_ path: String, cancellable: Bool = true) throws -> DiskFile? {
        let file = try resolve(path)
        let url = try FileTree.target(file.relative, root: file.root)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try DiskFile(url, cancellable: cancellable)
    }

    func originalFile(_ change: Change, in tx: Transaction, cancellable: Bool = false) throws -> DiskFile? {
        guard let hash = change.before else { return nil }
        let path = try FileTree.target("before/" + change.path, root: history(tx.point.id))
        return try DiskFile(path, expected: hash, cancellable: cancellable)
    }

    func installStream(_ source: DiskFile?, at path: String, time: FileMoment?, replacing stamp: Stamp?) throws {
        let file = try resolve(path)
        let url = try FileTree.target(file.relative, root: file.root, create: source != nil)
        if let source {
            try source.copy(to: url, time: time, cancellable: false, replacing: stamp)
        } else if let stamp {
            guard try Stamp.inspect(url) == stamp else { throw CloudTransportError.invalidObject }
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Queue files and revision counters are journal members, just like the
    /// document. Immutable objects can be staged before the intent appears. A
    /// crash before that point only leaves an unreferenced, private object.
    func includeOutbox(
        before: inout Files, after: inout Files, streams: [String: StreamPatch],
        times: FileMoments, kind: CloudMutation.Kind?, assetMoves: [String: String]
    ) throws {
        let files = CloudFiles(home: home)
        guard var binding = try files.binding() else { return }
        let objects = DiskVaultObjects(home: home, namespace: binding.id)
        var entries = [CloudMutation.Entry]()
        var removed = false
        let changedAssets = try after[CloudPaths.assets].map {
            try JSONDecoder().decode(CloudAssets.self, from: $0)
        }
        var assetMap = [String: UUID]()
        var priorAssets: [String: UUID]?
        if let changedAssets {
            for item in changedAssets.items.values where !item.removed { assetMap[item.path] = item.id }
        }
        for path in Set(before.keys).union(after.keys).union(streams.keys).sorted() {
            guard before[path] != after[path] || streams[path] != nil || times[path] != nil else { continue }
            var ids = Set<UUID>()
            if path == Self.state {
                let previous = try Personal.decode(before[path])
                let next = try Personal.decode(after[path])
                ids = previous.portableChanges(to: next, scope: binding.personal)
                if ids.isEmpty { continue }
                var revision = LocalStudyRevision(before: previous, after: next, scope: binding.personal)
                if revision.times.keys.contains(where: { $0.hasPrefix("asset:") }) {
                    try revision.captureTimeOwners(in: changedAssets ?? files.assets())
                }
                let payload = try CloudFiles.encode(revision)
                let digest = Digest.of(payload)
                try files.storePrivateRevision(payload, digest: digest)
                entries.append(
                    .init(
                        path: path, entities: ids.sorted { $0.uuidString < $1.uuidString },
                        before: before[path].map(Digest.of), after: after[path].map(Digest.of),
                        size: Int64(payload.count), object: nil, privateRevision: digest))
                continue
            } else {
                guard path.hasPrefix("content/") else { continue }
                for bytes in [before[path], after[path]].compactMap({ $0 }) {
                    let parts = path.split(separator: "/")
                    if parts.count <= 5, parts.last == "review.json" {
                        ids.insert(try Header.read(bytes, at: path).id)
                    } else if parts.count == 5, path.lowercased().hasSuffix(".md"),
                        let text = String(data: bytes, encoding: .utf8)
                    {
                        let doc = try Markdown.parse(text, at: String(path.dropFirst(8)))
                        ids.insert(doc.id)
                        ids.formUnion(doc.blocks.map(\.id))
                    }
                }
            }
            if after[path] != nil || streams[path]?.after != nil,
                let known = assetMap[String(path.dropFirst(8))]
            {
                ids.insert(known)
            } else if path.hasPrefix("content/"), path.split(separator: "/").count >= 6 {
                // Read the old ledger once for a whole folder operation.
                // Removed rows can share a filename with its current owner.
                if priorAssets == nil {
                    var active = [String: UUID]()
                    for item in try files.assets().items.values where !item.removed {
                        guard active.updateValue(item.id, forKey: item.path) == nil else {
                            throw CloudTransportError.invalidObject
                        }
                    }
                    priorAssets = active
                }
                if let id = priorAssets?[String(path.dropFirst(8))] { ids.insert(id) }
            }
            if path.hasPrefix("content/"), path.split(separator: "/").count >= 6, ids.isEmpty,
                before[path] == nil, streams[path]?.before == nil
            {
                ids.insert(UUID())
            }
            let old = streams[path]?.before?.sha256 ?? before[path].map(Digest.of)
            let new = streams[path]?.after?.sha256 ?? after[path].map(Digest.of)
            if new == nil { removed = true }
            let ref: VaultBlob?
            let size = streams[path]?.after?.size ?? Int64(after[path]?.count ?? 0)
            let mapped = assetMap[String(path.dropFirst(8))].flatMap { changedAssets?.items[$0] }
            let attachment = path.split(separator: "/").count >= 6
            // Large, edited Git originals above Git's hard limit remain
            // non-publishable until explicit conversion. Pin their raw
            // bytes privately in the meantime, without changing the registry.
            let privateOriginal =
                attachment
                && (size > binding.options.budget.maxBlobBytes
                    || (mapped?.isLFS ?? (size > binding.options.gitThreshold)))
            if let file = streams[path]?.after {
                ref = try objects.stage(file, lfs: privateOriginal)
            } else if let bytes = after[path] {
                ref = try objects.stage(bytes, lfs: privateOriginal)
            } else {
                ref = nil
            }
            entries.append(
                .init(
                    path: path, entities: ids.sorted { $0.uuidString < $1.uuidString },
                    before: old, after: new, size: streams[path]?.after?.size ?? Int64(after[path]?.count ?? 0),
                    object: ref))
        }
        if let old = before[CloudPaths.assets], let new = after[CloudPaths.assets] {
            let previous = try JSONDecoder().decode(CloudAssets.self, from: old)
            let next = try JSONDecoder().decode(CloudAssets.self, from: new)
            for (id, item) in previous.items where !item.removed && next.items[id]?.removed == false {
                guard let updated = next.items[id], item.path != updated.path,
                    !entries.contains(where: { $0.path == "content/" + updated.path })
                else { continue }
                entries.append(
                    .init(
                        path: "content/" + updated.path, entities: [id], before: item.blob.oid,
                        after: updated.blob.oid, size: 0, object: updated.blob))
            }
            // Restoring a logical attachment can have no physical file delta.
            // Record that exact identity and previously verified object too.
            for (id, item) in next.items where !item.removed && previous.items[id]?.removed != false {
                let path = "content/" + item.path
                guard !entries.contains(where: { $0.path == path && $0.after != nil && $0.entities.contains(id) })
                else { continue }
                entries.append(
                    .init(
                        path: path, entities: [id], before: nil, after: item.blob.oid,
                        size: 0, object: item.blob))
            }
            for (id, item) in previous.items where !item.removed && next.items[id]?.removed != false {
                let path = "content/" + item.path
                if entries.contains(where: { $0.path == path && $0.after == nil && $0.entities.contains(id) }) {
                    continue
                }
                entries.append(
                    .init(
                        path: path, entities: [id], before: item.attachment.contentHash.hex,
                        after: nil, size: 0, object: nil))
                removed = true
            }
        }
        guard !entries.isEmpty else { return }
        let action =
            kind ?? (removed ? .remove : entries.allSatisfy { $0.path == Self.state } ? .privateEdit : .save)
        try files.enqueue(
            entries, kind: action, moves: assetMoves, binding: &binding, before: &before, after: &after)
    }
}

extension Personal {
    func portableChanges(to next: Self, scope: PersonalScope) -> Set<UUID> {
        var ids = Set<UUID>()
        if scope.progress {
            for (id, event) in next.reviewEvents where reviewEvents[id] != event {
                ids.insert(id)
                ids.insert(event.subjectID)
            }
            for id in Set(entries.keys).union(next.entries.keys) where entries[id] != next.entries[id] {
                ids.insert(id)
            }
        }
        if scope.boards {
            for id in Set(boards.keys).union(next.boards.keys) where boards[id] != next.boards[id] {
                // A pan or selection only changes the device viewport. Preserve
                // it locally without creating a transfer or a Git revision.
                if let a = boards[id], let b = next.boards[id],
                    let old = try? VaultBoard(local: a), let new = try? VaultBoard(local: b), old == new
                {
                    continue
                }
                ids.insert(id)
            }
            if boardCopies != next.boardCopies {
                ids.formUnion(boardCopies.map(\.lesson))
                ids.formUnion(next.boardCopies.map(\.lesson))
            }
        }
        if scope.times, eventTimes != next.eventTimes {
            let old = eventTimes ?? [:], latest = next.eventTimes ?? [:]
            for key in Set(old.keys).union(latest.keys) where old[key] != latest[key] {
                if let part = key.split(separator: "/").first?.split(separator: ":").last,
                    let id = UUID(uuidString: String(part))
                {
                    ids.insert(id)
                }
            }
        }
        if scope.reading {
            for id in Set(positions.keys).union(next.positions.keys) where positions[id] != next.positions[id] {
                ids.insert(id)
            }
        }
        return ids
    }
}

extension CloudFiles {
    func enqueue(
        _ entries: [CloudMutation.Entry], kind: CloudMutation.Kind, moves: [String: String] = [:],
        binding: inout CloudBinding, before: inout Files, after: inout Files
    ) throws {
        guard binding.sequence < UInt64.max else { throw CloudTransportError.capacity }
        binding.sequence += 1
        let item = CloudMutation(
            id: UUID(), key: binding.key, revision: binding.sequence,
            baseCommit: binding.confirmedCommit, kind: kind, date: Date(), entries: entries,
            assetMoves: moves.isEmpty ? nil : moves,
            witnessedSnapshots: try restoreWitnesses(for: entries, kind: kind, binding: binding))
        before[CloudPaths.binding] = try bytes(CloudPaths.binding)
        after[CloudPaths.binding] = try CloudFiles.encode(binding)
        after[item.path] = try CloudFiles.encode(item)
    }
}
