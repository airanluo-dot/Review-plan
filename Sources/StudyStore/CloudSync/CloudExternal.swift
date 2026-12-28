import Foundation
import StudyCore

extension Library {
    /// A notification is only a hint. Require two quiet observations and
    /// validate the same generation inside the eventual write transaction.
    public func recordSettledExternalChanges() async throws -> Bool {
        try Task.checkCancellation()
        let initial = try scan()
        try await Task.sleep(for: .milliseconds(450))
        let stable = try scan()
        guard initial.generation == stable.generation else { throw SyncIssue.changed }
        return try queueStableExternalChanges(expectedGeneration: stable.generation)
    }

    /// Called after FSEvents has observed two identical generations. This is a
    /// local edit, so it owns only write.lock, just like an editor save. A
    /// pending or publishing batch must not cause the last event to be lost.
    @discardableResult
    public func queueStableExternalChanges(expectedGeneration: UUID? = nil) throws -> Bool {
        try journal.locked {
            guard var binding = try cloud.binding(), let checkpoint = try cloud.checkpoint(binding) else {
                return false
            }
            let objects = DiskVaultObjects(home: home, namespace: binding.id)
            let expected = try objects.snapshot(checkpoint.working)
            let current = try reload()
            if let expectedGeneration, current.generation != expectedGeneration { throw SyncIssue.changed }
            for item in tree.virtual.values where item.availability == .missing {
                throw SyncIssue.missing(item.path)
            }
            let prefix = binding.manifest.contentRoot + "/"
            let pending = try cloud.mutations(binding)
            var recorded = [String: String]()
            var deletions = Set<String>()
            for entry in pending.flatMap(\.entries) {
                recorded[entry.path] = entry.after
                if entry.after == nil { deletions.insert(entry.path) } else { deletions.remove(entry.path) }
            }
            var table = try cloud.assets()
            let assets = try table.byKey()
            let parents = Dictionary(uniqueKeysWithValues: current.catalog.lessons.map { ($0.path, $0.id) })
            let identities = Dictionary(
                grouping: current.catalog.identities.keys, by: { current.catalog.identities[$0] ?? "" })
            var entries = [CloudMutation.Entry]()
            for key in Set(tree.files.keys).union(tree.streams.keys).sorted() {
                try Task.checkCancellation()
                let path = "content/" + key
                let previous = expected.files[prefix + key]
                let parts = key.split(separator: "/")
                let parent =
                    parts.count >= 5 && parts[3] == "附件"
                    ? parents[parts.prefix(3).joined(separator: "/")] : nil
                let asset = parent.flatMap { assets[CloudAsset.key($0, parts.dropFirst(3).joined(separator: "/"))] }
                if let ref = tree.pagedVersions[key], previous == ref, recorded[path] == nil { continue }
                if let bytes = tree.files[key], previous?.oid == GitBlobHash.oid(bytes), recorded[path] == nil {
                    continue
                }
                guard let hash = tree.origin(key), hash != recorded[path], let stamp = tree.stamps[key] else {
                    continue
                }
                if let asset, asset.attachment.contentHash.hex == hash, asset.path == key,
                    asset.confirmed, previous == asset.blob,
                    recorded[path] == nil || recorded[path]?.count == 40
                {
                    continue
                }
                var ids = identities[key] ?? []
                var useOriginal = false
                if let parent {
                    let row = try CloudAsset.localVersion(
                        lesson: parent, path: key, data: tree.files[key], stream: tree.streams[key],
                        options: binding.options, moment: asset?.moment ?? stamp.moment, prior: asset)
                    ids.append(row.id)
                    // A version over the Git hard limit stays local until
                    // explicit conversion, with a private, durable raw copy.
                    useOriginal = row.isLFS || row.size > binding.options.budget.maxBlobBytes
                    table.items[row.id] = row
                }
                let blob: VaultBlob
                if let large = tree.streams[key] {
                    blob = try objects.stage(large, lfs: useOriginal)
                } else if let data = tree.files[key] {
                    blob = try objects.stage(data, lfs: useOriginal)
                } else {
                    throw CloudTransportError.invalidObject
                }
                entries.append(
                    .init(
                        path: path, entities: Array(Set(ids)).sorted { $0.uuidString < $1.uuidString },
                        before: previous?.oid, after: hash, size: Int64(stamp.size), object: blob))
            }
            for path in expected.files.keys where path.hasPrefix(prefix) {
                let key = String(path.dropFirst(prefix.count))
                guard tree.stamps[key] == nil, tree.virtual[key] == nil,
                    !deletions.contains("content/" + key)
                else { continue }
                // A validated folder or module rename is recognized by UUID
                // by the projection. Unexplained losses stay visible.
                if entries.isEmpty { throw SyncIssue.missing(key) }
            }
            guard !entries.isEmpty else { return false }
            // Large file inspection and staging may have taken time. Check
            // metadata again before making this stable generation durable.
            guard try FileTree.matchesGeneration(root, expected: tree.stamps) else {
                throw SyncIssue.changed
            }
            var before = Files(), after = Files()
            try cloud.enqueue(entries, kind: .external, binding: &binding, before: &before, after: &after)
            before[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
            after[CloudPaths.assets] = try CloudFiles.encode(table)
            try journal.commit(title: "记录外部修改", before: before, after: after, recordSync: false)
            return true
        }
    }
}
