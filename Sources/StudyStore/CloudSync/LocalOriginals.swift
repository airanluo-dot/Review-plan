import Foundation
import StudyCore

extension Library {
    /// The local-only manager uses the same UUID ledger as the first
    /// connection and private export. Inspect only validated lesson originals.
    /// Creating this private index neither connects a repository nor enqueues
    /// uploads. An absent file never becomes a remote placeholder.
    public func localOriginals() throws -> [CloudAsset] {
        try journal.locked {
            guard try cloud.binding() == nil else { throw SyncIssue.changed }
            let current = try reload()
            let prior = try cloud.assets()
            let known = try prior.byKey()
            var table = prior
            var inventory = [CloudAsset]()
            for lesson in current.catalog.lessons {
                for path in lesson.attachments {
                    try Task.checkCancellation()
                    guard tree.stamps[path] != nil else { throw SyncIssue.missing(path) }
                    var item = try archiveIdentity(lesson: lesson.id, path: path, indexed: known, options: .init())
                    if item.attachment.contentHash.hex != current.assetRevisions[path] {
                        item = try CloudAsset.localVersion(
                            lesson: lesson.id, path: path,
                            data: tree.files[path], stream: tree.streams[path], options: .init(),
                            moment: tree.stamps[path]?.moment, prior: item)
                    }
                    if prior.items[item.id] == nil { item.pendingStorageChoice = true }
                    item.moment = tree.unknownOriginalTimes.contains(path) ? nil : tree.stamps[path]?.moment
                    item.pinned = false
                    item.confirmed = false
                    item.cacheCopy = false
                    item.transfer = nil
                    item.availability = .available
                    item.error = nil
                    table.items[item.id] = item
                    inventory.append(item)
                }
            }
            _ = try table.byKey()
            if prior != table {
                var before = Files()
                before[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
                try journal.commit(
                    title: "登记本机原件编号", before: before,
                    after: [CloudPaths.assets: try CloudFiles.encode(table)], recordSync: false)
            }
            return inventory.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
    }

    private func openedOriginal(_ id: UUID, version: VaultBlob) throws -> (CloudAsset, AssetReaderLease) {
        try journal.locked {
            guard let item = try cloud.assets().items[id], item.id == id, !item.removed, item.blob == version else {
                throw SyncIssue.stalePreview
            }
            guard item.isLocal else { throw SyncIssue.waitingForDownload([item.path]) }
            try item.validate()
            return (item, try AssetReaderLease(home: home, id: id, exclusive: false))
        }
    }

    /// An explicit, independent, byte-for-byte copy. Never replace an existing
    /// destination, original, control file or private archive. The caller owns
    /// the security-scoped authorization for the selected folder.
    @discardableResult
    public nonisolated func exportOriginal(
        _ selected: CloudAsset, to folder: URL, excluding protected: [URL] = []
    ) async throws -> URL {
        let (item, lease) = try await openedOriginal(selected.id, version: selected.blob)
        defer { withExtendedLifetime(lease) {} }
        guard item.path.utf8.elementsEqual(selected.path.utf8),
            item.attachment.contentHash == selected.attachment.contentHash
        else { throw SyncIssue.stalePreview }
        let name = try VaultNames.name((item.path as NSString).lastPathComponent)
        try FileTree.directory(folder)
        let result = try FileTree.target(name, root: folder)
        try FileTree.disjoint(result, root)
        try FileTree.disjoint(result, home)
        for other in protected { try FileTree.disjoint(result, other) }
        guard !FileManager.default.fileExists(atPath: result.path) else {
            throw ContentError(name, "这里已有同名文件。请另选一个文件夹，已有文件不会被覆盖。")
        }
        let source = try DiskFile(FileTree.target(item.path, root: root), expected: item.attachment.contentHash.hex)
        guard source.size == item.size else { throw CloudTransportError.invalidObject }
        try source.validateAttachment(path: item.path)
        try DiskVaultObjects.checkSpace(item.size, in: folder)
        try source.copy(to: result, time: item.moment ?? source.stamp.moment)
        guard try GitBlobHash.sha256(file: result) == source.sha256 else {
            throw ContentError(name, "副本写出后校验未通过。请检查目标位置，资料库原件已保留。")
        }
        return result
    }
}
