import Foundation
import StudyCore

extension FileTree {
    /// Validate a previously parsed generation without reopening the payload.
    /// All names come from a real directory listing. New entries, removals,
    /// canonical-name substitutions, changed inodes, in-place edits and
    /// timestamp-only edits all invalidate the pending transaction.
    static func matchesGeneration(
        _ root: URL, expected: [String: Stamp], privateArchive: Bool = false
    ) throws -> Bool {
        let fm = FileManager.default
        try directory(root)
        // Match FileTree.list(includeAll:). Prefixes in a private archive
        // extend valid lesson paths; README files there are not ignored.
        guard expected.count <= (privateArchive ? 3 : 1) * ContentPath.maxFiles else { return false }
        var files = 0, total = 0
        var folders = Set<String>()
        func visit(_ base: String, prefix: String, depth: Int) throws -> Bool {
            guard depth <= (privateArchive ? 22 : 12) else { return false }
            for name in try fm.contentsOfDirectory(atPath: base) {
                try Task.checkCancellation()
                if privateArchive ? name == ".DS_Store" : ContentPath.ignored(name) { continue }
                total += 1
                guard total <= (privateArchive ? 6 : 2) * ContentPath.maxFiles else { return false }
                let key = prefix + name
                if privateArchive { try ContentPath.validate(key, internalPath: true) }
                let live = base + "/" + name
                let stamp = try Stamp.listed(live, name: name)
                if stamp.isDirectory {
                    if !privateArchive { try ContentPath.validate(key) }
                    guard folders.insert(ContentPath.key(key)).inserted,
                        try visit(live, prefix: key + "/", depth: depth + 1)
                    else { return false }
                } else {
                    guard let index = expected.index(forKey: key),
                        expected[index].key.utf8.elementsEqual(key.utf8), expected[index].value == stamp
                    else {
                        return false
                    }
                    files += 1
                }
            }
            return true
        }
        guard try visit(root.path, prefix: "", depth: 0), files == expected.count else { return false }
        // A replacing empty directory must not silently shadow a regular file.
        return folders.isDisjoint(with: expected.keys.lazy.map(ContentPath.key))
    }
}

extension CloudCapture {
    /// A conditional read that returns the already applied commit still
    /// validates its immutable tree. When the exact local files, registry
    /// and profile also match, there is no merge or candidate to construct.
    func matchesConfirmed(_ remote: PinnedVault) throws -> Bool {
        guard let point = checkpoint, point.commit == remote.head.oid, point.migrationCompleted,
            point.base == point.confirmed, point.working == point.confirmed,
            queue.isEmpty, intent == nil, choices == nil, point.conflicts.isEmpty,
            point.appliedProfile == Digest.of(personalBytes ?? Data())
        else { return false }
        let prefix = binding.manifest.contentRoot + "/"
        let count = remote.snapshot.files.keys.reduce(0) { $0 + ($1.hasPrefix(prefix) ? 1 : 0) }
        guard count == tree.files.count + tree.virtual.count + tree.streams.count else { return false }
        var originals = Set<String>()
        for asset in assets.items.values where !asset.removed {
            try Task.checkCancellation()
            guard asset.confirmed, asset.conversion == nil, asset.transfer == nil,
                asset.availability != .missing, tree.virtual[asset.path]?.availability != .missing,
                originals.insert(asset.path).inserted,
                let record = remote.index.entities[asset.id],
                record.path.utf8.elementsEqual((prefix + asset.path).utf8),
                record.blob == asset.blob, remote.index.attachments[asset.id] == asset.attachment,
                snapshot.assetRevisions[asset.path] == asset.attachment.contentHash.hex
            else { return false }
        }
        guard originals.count == remote.index.attachments.count,
            originals.isSuperset(of: tree.virtual.keys), originals.isSuperset(of: tree.streams.keys)
        else { return false }
        for (path, bytes) in tree.files where !originals.contains(path) {
            try Task.checkCancellation()
            let name = prefix + path
            guard let index = remote.snapshot.files.index(forKey: name),
                remote.snapshot.files[index].key.utf8.elementsEqual(name.utf8)
            else { return false }
            let remoteBlob = remote.snapshot.files[index].value
            if let page = tree.pagedVersions[path] {
                guard page == remoteBlob else { return false }
            } else {
                guard bytes.count == remoteBlob.size, GitBlobHash.oid(bytes) == remoteBlob.oid else { return false }
            }
        }
        return true
    }
}

extension CloudCoordinator {
    func confirmUnchanged(
        _ capture: CloudCapture, remote: PinnedVault, repository: GitHubVaultRepository
    ) throws {
        try journal.locked {
            try capture.verify(library.root, files: files)
            var next = capture.binding
            guard var checkpoint = try files.checkpoint(next), checkpoint.commit == remote.head.oid,
                checkpoint.confirmed == capture.checkpoint?.confirmed,
                try files.assets() == capture.assets, try files.batch(next) == nil,
                try files.intent(next) == nil
            else { throw SyncIssue.changed }
            let profile = Digest.of(capture.personalBytes ?? Data())
            if checkpoint.etag != remote.head.etag || checkpoint.appliedProfile != profile
                || checkpoint.verifiedHistory == nil
            {
                // A successful publish had no ETag for its new commit. Learn
                // it at the next pinned read without changing this baseline.
                checkpoint.etag = remote.head.etag
                checkpoint.appliedProfile = profile
                checkpoint.historyProof = checkpoint.expectedHistory
                try files.put(checkpoint, CloudPaths.checkpoint)
            }
            next.repository = repository
            next.lastSync = Date()
            next.retryAfter = nil
            try files.put(next, CloudPaths.binding)
        }
    }
}
