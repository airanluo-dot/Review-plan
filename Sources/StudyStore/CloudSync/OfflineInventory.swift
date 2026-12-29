import Foundation

/// A point-in-time inspection of originals. Never infer a deletion or enqueue a
/// change from a failed read. An edited file is kept for the normal merge path.
public struct OfflineInventory: Sendable {
    public let total: Int
    public let cloudOnly: [String]
    public let failed: [String]
    public let unavailable: [String]
    public let requiredBytes: Int64
    public var missing: [String] { cloudOnly + failed + unavailable }
    public var available: Int { total - cloudOnly.count - failed.count - unavailable.count }
}

extension Library {
    public nonisolated func offlineInventory() async throws -> OfflineInventory {
        let summary = try await cloudSummary()
        let assets = summary.binding == nil ? try await localOriginals() : summary.assets
        var online = [String](), failed = [String](), unavailable = [String]()
        var required: Int64 = 0
        var checked = [(URL, Stamp)]()
        // Stream each original outside the editor's lock and library actor.
        for item in assets {
            try Task.checkCancellation()
            let path = item.path
            let url = try FileTree.target(path, root: root)
            if !FileManager.default.fileExists(atPath: url.path) {
                required += item.size
                if item.availability == .failed || item.error != nil {
                    failed.append(path)
                } else if item.availability == .remoteOnly || item.availability == .evicted {
                    online.append(path)
                } else {
                    unavailable.append(path)
                }
                continue
            }
            do {
                let file = try DiskFile(url, expected: item.attachment.contentHash.hex)
                guard file.size == item.size else { throw CloudTransportError.invalidObject }
                if file.size < 1024 {
                    let data = try FileTree.readFile(url, limit: 1024)
                    if (try? LFSPointer(data: data)) != nil { throw CloudTransportError.invalidPointer }
                }
                checked.append((url, file.stamp))
            } catch {
                try Task.checkCancellation()
                unavailable.append(path)
                required += item.size
            }
        }
        for (url, stamp) in checked {
            try Task.checkCancellation()
            guard try Stamp.inspect(url) == stamp else { throw SyncIssue.changed }
        }
        let latest = try await cloudSummary()
        guard summary.binding?.id == latest.binding?.id,
            summary.binding == nil || latest.assets == assets
        else { throw SyncIssue.changed }
        return OfflineInventory(
            total: assets.count, cloudOnly: online, failed: failed,
            unavailable: unavailable, requiredBytes: required)
    }
}

public struct OriginalUploadEstimate: Equatable, Sendable {
    public private(set) var gitBytes: Int64 = 0
    public private(set) var lfsBytes: Int64 = 0

    /// Include Git pointer blobs separately from the LFS payload. The server
    /// can already have objects outside this library, so this is an upper bound
    /// for new original bytes in the current working set, not a billing figure.
    public init(_ assets: [CloudAsset]) {
        var git = Set<String>(), lfs = Set<String>()
        // Original bytes use the content digest in both directions. In
        // particular, a conversion from LFS still carries the old pointer OID.
        for asset in assets where asset.confirmed && !asset.removed {
            let digest = asset.attachment.contentHash.hex
            if asset.isLFS {
                git.insert(asset.blob.oid)
                lfs.insert(digest)
            } else {
                git.insert(digest)
            }
        }
        for asset in assets where !asset.removed && (!asset.confirmed || asset.conversion != nil) && asset.isLocal {
            let digest = asset.attachment.contentHash.hex
            if (asset.conversion ?? asset.attachment.storage.kind) == "lfs" {
                if lfs.insert(digest).inserted { lfsBytes += asset.size }
                if let pointer = try? LFSPointer(oid: digest, size: asset.size).data,
                    git.insert(GitBlobHash.oid(pointer)).inserted
                {
                    gitBytes += Int64(pointer.count)
                }
            } else {
                if git.insert(digest).inserted { gitBytes += asset.size }
            }
        }
    }
}

extension CloudSummary {
    public var hasPendingChanges: Bool {
        pendingBatch || pendingOperation || !pending.isEmpty
            || assets.contains {
                $0.availability == .locallyModified || $0.availability == .uploading || $0.conversion != nil
            }
    }
}
