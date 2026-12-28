import Foundation
import StudyCore

/// One receipt batch contains only verified incoming Git bytes. Local
/// projections, outgoing originals, journals and incomplete ranges have no
/// admission path. A cancelled preview can therefore be cleaned up safely.
private struct PreviewReceipt: Codable, Sendable {
    let version: Int
    let account: String
    let route: String
    let namespace: UUID
    let objects: [String: Stamp]
}

final class PreviewDownloads: @unchecked Sendable {
    private let account: String
    private let route: String
    private let depot: DiskVaultObjects
    private let lock = NSLock()
    private var completed = [String: Stamp]()

    init(account: String, route: String, depot: DiskVaultObjects) {
        self.account = account
        self.route = route
        self.depot = depot
    }

    static func directory(_ account: String) -> String { "Cloud/Previews/Received/" + account }

    func installed(_ blob: VaultBlob) {
        guard let url = try? depot.url(blob), let stamp = try? Stamp.inspect(url),
            stamp.size == blob.size
        else { return }
        lock.withLock {
            completed[blob.oid] = stamp
            if completed.count >= 256 { persist() }
        }
    }

    func finish() { lock.withLock { persist() } }

    private func persist() {
        guard !completed.isEmpty else { return }
        defer { completed.removeAll(keepingCapacity: true) }
        let receipt = PreviewReceipt(
            version: 1, account: account, route: route, namespace: depot.namespace,
            objects: completed)
        let path = Self.directory(account) + "/" + UUID().uuidString.lowercased() + ".json"
        // If an auxiliary receipt cannot be saved, fail closed on future
        // cleanup. It is neither a sync acknowledgement nor a transfer log.
        try? FileTree.write(CloudFiles.encode(receipt), path: path, root: depot.home)
    }
}

public struct PreviewCacheSummary: Sendable, Equatable {
    fileprivate struct Receipt: Sendable, Equatable {
        let name: String
        let stamp: Stamp
        let digest: String
    }
    fileprivate let account: String
    fileprivate let libraryScope: LibraryScope
    fileprivate let bindingID: UUID?
    fileprivate var receipts = [Receipt]()
    public fileprivate(set) var bytes: Int64 = 0
    public fileprivate(set) var files = 0
    public fileprivate(set) var repositories = 0
}

/// Read-only preview and explicit cleanup share a strict ownership proof.
/// The repository and branch are represented by an opaque local route, so
/// another account cannot see names from previously opened private libraries.
extension CloudCoordinator {
    var previewAccount: String { Digest.of(Data("\(context)\n\(userID)".utf8)) }

    func previewRoute(for repository: GitHubVaultRepository, branch: String) -> String {
        Digest.of(
            Data("\(context)\n\(repository.userID)/\(repository.id)/\(repository.installationID)/\(branch)".utf8))
    }

    /// Caller owns the publication lease. Never treat a missing binding
    /// together with surviving sync state as an unused preview namespace.
    private func protectedPreviewNamespace() throws -> UUID? {
        try journal.locked {
            guard userID > 0, !context.isEmpty else { throw CloudTransportError.unauthorized }
            if let bound = try files.binding() {
                guard bound.key.userID == userID, bound.credentialContext == context else {
                    throw CloudTransportError.identityChanged
                }
                return bound.id
            }
            for path in [
                CloudPaths.checkpoint, CloudPaths.batch, CloudPaths.importIntent, CloudPaths.hydration,
                CloudPaths.decisions, CloudPaths.preserved,
            ] {
                if try files.bytes(path) != nil { throw SyncIssue.protected }
            }
            let pending = home.appendingPathComponent("Cloud/Queue")
            if FileManager.default.fileExists(atPath: pending.path) {
                try FileTree.directory(pending)
                guard try FileManager.default.contentsOfDirectory(atPath: pending.path).isEmpty else {
                    throw SyncIssue.protected
                }
            }
            return nil
        }
    }

    private func receipt(
        _ row: PreviewCacheSummary.Receipt, account: String,
        excluding live: UUID?
    ) throws -> PreviewReceipt {
        let path = PreviewDownloads.directory(account) + "/" + row.name
        let url = try FileTree.target(path, root: home)
        guard try Stamp.inspect(url) == row.stamp, row.stamp.size <= 256 << 10 else { throw SyncIssue.stalePreview }
        let data = try FileTree.readFile(url, limit: 256 << 10)
        let item = try JSONDecoder().decode(PreviewReceipt.self, from: data)
        guard item.version == 1, item.account == account, item.namespace != live,
            item.objects.count <= 256, Digest.of(data) == row.digest, GitBlobHash.valid(item.route, length: 64),
            let identity = try FileTree.value("Cloud/Previews/" + item.route + ".json", root: home),
            try JSONDecoder().decode(UUID.self, from: identity) == item.namespace
        else { throw SyncIssue.stalePreview }
        return item
    }

    private func stored(_ oid: String, stamp: Stamp, in depot: DiskVaultObjects) throws -> URL {
        guard !stamp.isDirectory, stamp.size >= 0, stamp.size <= ContentPath.maxFile else {
            throw CloudTransportError.invalidObject
        }
        let url = try depot.url(.init(oid: oid, size: Int64(stamp.size)))
        guard try Stamp.inspect(url) == stamp else { throw SyncIssue.stalePreview }
        return url
    }

    public func previewCache() async throws -> PreviewCacheSummary {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        return try previewInventory()
    }

    private func previewInventory() throws -> PreviewCacheSummary {
        let bound = try protectedPreviewNamespace()
        let account = previewAccount
        var output = PreviewCacheSummary(
            account: account, libraryScope: try LibraryScope(root: library.root, home: home),
            bindingID: bound)
        let prefix = PreviewDownloads.directory(account)
        let folder = try FileTree.target(prefix + "/index", root: home).deletingLastPathComponent()
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return output }
        try FileTree.directory(folder)
        var seen = [UUID: Set<String>]()
        for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() {
            try Task.checkCancellation()
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))),
                name == id.uuidString.lowercased() + ".json"
            else { continue }
            let url = folder.appendingPathComponent(name)
            guard let stamp = try? Stamp.inspect(url), stamp.size <= 256 << 10,
                let data = try? FileTree.readFile(url, limit: 256 << 10)
            else { continue }
            let reference = PreviewCacheSummary.Receipt(name: name, stamp: stamp, digest: Digest.of(data))
            guard let row = try? receipt(reference, account: account, excluding: bound) else { continue }
            let depot = DiskVaultObjects(home: home, namespace: row.namespace)
            var present = false
            for (oid, stamp) in row.objects {
                guard (try? stored(oid, stamp: stamp, in: depot)) != nil,
                    seen[row.namespace, default: []].insert(oid).inserted
                else { continue }
                guard output.bytes <= Int64.max - Int64(stamp.size) else { throw CloudTransportError.capacity }
                present = true
                output.files += 1
                output.bytes += Int64(stamp.size)
            }
            if present { output.receipts.append(reference) }
        }
        output.repositories = seen.count
        return output
    }
}

extension CloudCoordinator {
    /// This explicit action leaves range journals and unproven bytes intact.
    /// Only complete objects listed in the user's current preview qualify.
    @discardableResult
    public func clearPreviewCache(_ reviewed: PreviewCacheSummary) async throws -> Int64 {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        guard reviewed.account == previewAccount,
            try reviewed == previewInventory()
        else { throw SyncIssue.stalePreview }
        var reclaimed: Int64 = 0
        for reference in reviewed.receipts {
            try Task.checkCancellation()
            let batch = try receipt(reference, account: reviewed.account, excluding: reviewed.bindingID)
            let depot = DiskVaultObjects(home: home, namespace: batch.namespace)
            var complete = true
            for (oid, stamp) in batch.objects {
                try Task.checkCancellation()
                guard let url = try? stored(oid, stamp: stamp, in: depot),
                    let handle = try? DownloadFiles(staging: url),
                    (try? GitBlobHash.oid(file: url)) == oid, (try? Stamp.inspect(url)) == stamp
                else {
                    complete = false
                    continue
                }
                try Task.checkCancellation()
                try handle.remove(handle.staging)
                reclaimed += Int64(stamp.size)
            }
            if complete {
                let path = PreviewDownloads.directory(reviewed.account) + "/" + reference.name
                let url = try FileTree.target(path, root: home)
                if (try? Stamp.inspect(url)) == reference.stamp { try FileTree.write(nil, path: path, root: home) }
            }
        }
        return reclaimed
    }
}
