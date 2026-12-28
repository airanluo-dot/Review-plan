import Foundation
import StudyCore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct HydrationTicket: Codable, Equatable, Sendable {
    let key: CloudKey
    let asset: UUID
    let blob: VaultBlob
    let digest: String
    let id: UUID
}

/// Shared leases live as long as an editor or preview. A cache eviction must
/// win the exclusive lock in every process before removing a verified copy.
public final class AssetReaderLease: @unchecked Sendable {
    private let fd: Int32
    init(home: URL, id: UUID, exclusive: Bool) throws {
        let path = try FileTree.target("Cloud/Readers/\(id).lock", root: home, create: true)
        // Transfer ownership only after acquiring the lock. Once all stored
        // properties are initialized Swift also runs deinit on a thrown error.
        // Closing twice can close a different task's newly reused descriptor.
        let candidate = open(path.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard candidate >= 0 else { throw CloudTransportError.disk }
        guard flock(candidate, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            close(candidate)
            throw SyncIssue.protected
        }
        fd = candidate
    }
    deinit { _ = flock(fd, LOCK_UN); _ = close(fd) }
}

extension Library {
    public func leaseOriginal(path: String) throws -> AssetReaderLease? {
        try journal.locked {
            guard let item = try cloud.assets().items.values.first(where: { !$0.removed && $0.path == path })
            else { return nil }
            let lock = try AssetReaderLease(home: home, id: item.id, exclusive: false)
            guard FileManager.default.fileExists(atPath: try FileTree.target(path, root: root).path) else {
                throw SyncIssue.waitingForDownload([path])
            }
            return lock
        }
    }

    public func pinOriginal(_ id: UUID, pinned: Bool) throws {
        try journal.locked {
            var table = try cloud.assets()
            guard let item = table.items[id], !item.removed else { throw SyncIssue.changed }
            table.items[id]?.pinned = pinned
            try cloud.put(table, CloudPaths.assets)
        }
    }

    public func convertOriginal(_ id: UUID, useLFS: Bool) throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try journal.locked {
            var table = try cloud.assets()
            guard var binding = try cloud.binding(), let item = table.items[id], item.isLocal, !item.removed,
                try cloud.batch(binding) == nil, item.transfer == nil
            else { throw SyncIssue.protected }
            guard item.isLFS != useLFS || item.conversion != nil else { return }
            guard item.size <= (useLFS ? binding.options.lfsObjectLimit : binding.options.budget.maxBlobBytes),
                !useLFS || binding.manifest.assetMode == "git-lfs-hybrid"
            else { throw CloudTransportError.capacity }
            let file = try DiskFile(
                FileTree.target(item.path, root: root), expected: item.attachment.contentHash.hex)
            let objects = DiskVaultObjects(home: home, namespace: binding.id)
            let ref = try objects.stage(file, lfs: useLFS)
            var before = Files(), after = Files()
            before[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
            table.items[id]?.conversion = useLFS ? "lfs" : "git"
            after[CloudPaths.assets] = try CloudFiles.encode(table)
            let entry = CloudMutation.Entry(
                path: "content/" + item.path, entities: [id],
                before: item.blob.oid, after: ref.oid, size: item.size, object: ref)
            try cloud.enqueue([entry], kind: .conversion, binding: &binding, before: &before, after: &after)
            try journal.commit(title: "更换附件存储方式", before: before, after: after, recordSync: false)
        }
    }

    public func evictOriginal(_ id: UUID) throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try journal.locked { try releaseCache(id) }
    }

    /// Caller holds write.lock and the publication lease. No hash-only guess
    /// about which byte sequence is safe to delete can cross this boundary.
    func releaseCache(_ id: UUID) throws {
        let reader = try AssetReaderLease(home: home, id: id, exclusive: true)
        defer { withExtendedLifetime(reader) {} }
        var table = try cloud.assets()
        guard let binding = try cloud.binding(), !binding.options.keepOffline, !binding.disconnected,
            let item = table.items[id], !item.removed, item.canEvict,
            let checkpoint = try cloud.checkpoint(binding), checkpoint.conflicts.isEmpty,
            try cloud.batch(binding) == nil, try cloud.intent(binding) == nil
        else { throw SyncIssue.protected }
        // A queued edit in a different lesson does not turn this clean copy
        // into a unique pending original. A shared dependency or migration does.
        let lessonRoot = "content/" + item.path.split(separator: "/").prefix(3).joined(separator: "/") + "/"
        for revision in try cloud.mutations(binding) {
            guard revision.kind != .migration,
                revision.entries.allSatisfy({ entry in
                    !entry.path.hasPrefix(lessonRoot) && entry.object != item.blob
                        && !entry.entities.contains(item.id) && !entry.entities.contains(item.lessonID)
                })
            else { throw SyncIssue.protected }
        }
        let objects = DiskVaultObjects(home: home, namespace: binding.id)
        let head = try objects.snapshot(checkpoint.confirmed)
        guard head.files[binding.manifest.contentRoot + "/" + item.path] == item.blob else {
            throw SyncIssue.protected
        }
        let file = try DiskFile(FileTree.target(item.path, root: root))
        if file.sha256 != item.attachment.contentHash.hex || file.size != item.size {
            table.items[id]?.availability = .locallyModified
            table.items[id]?.cacheCopy = false
            table.items[id]?.confirmed = false
            try cloud.put(table, CloudPaths.assets)
            throw SyncIssue.protected
        }
        table.items[id]?.availability = .evicted
        table.items[id]?.cacheCopy = false
        guard let previous = try cloud.bytes(CloudPaths.assets) else { throw SyncIssue.changed }
        try journal.commit(
            title: "释放已验证的下载副本", before: [CloudPaths.assets: previous],
            after: [CloudPaths.assets: try CloudFiles.encode(table)],
            streams: ["content/" + item.path: .init(before: file)], recordSync: false, residencyOnly: true)
    }

    /// Preflight the whole selection. Never download A just to evict it
    /// during B, nor evict a source needed by the export or restore operation.
    func reserveCache(_ required: Int64, protecting requiredIDs: Set<UUID>, limit: Int64) throws {
        guard required >= 0, required <= limit else { throw CloudTransportError.disk }
        try journal.locked {
            let copies = try cloud.assets().items.values.filter {
                !$0.removed && $0.cacheCopy && $0.isLocal
                    && FileManager.default.fileExists(atPath: root.appendingPathComponent($0.path).path)
            }
            var occupied = copies.reduce(Int64(0)) { $0 + $1.size }
            let candidates = copies.filter { !requiredIDs.contains($0.id) && $0.canEvict }
            guard occupied + required - candidates.reduce(0, { $0 + $1.size }) <= limit else {
                throw CloudTransportError.disk
            }
            for item in candidates.sorted(by: { $0.lastAccess < $1.lastAccess }) where occupied + required > limit {
                try Task.checkCancellation()
                do { try releaseCache(item.id); occupied -= item.size } catch SyncIssue.protected { continue }
            }
            guard occupied + required <= limit else { throw CloudTransportError.disk }
        }
    }

    func releaseEligibleCache(_ id: UUID) throws -> Int64 {
        try journal.locked {
            guard let item = try cloud.assets().items[id], item.canEvict else { return 0 }
            do {
                try releaseCache(id)
                return item.size
            } catch SyncIssue.protected { return 0 }
        }
    }
}
