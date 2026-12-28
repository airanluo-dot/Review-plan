import Foundation
import StudyCore

/// A scoped read-only preview copy. Only the newly created file with this exact
/// inode and stamp is eligible for cleanup. The immutable version is untouched.
public final class CloudVersionPreview: Identifiable, Sendable {
    public let id = UUID()
    public let url: URL
    public let name: String
    private let installed: Stamp

    init(url: URL, name: String) throws {
        self.url = url
        self.name = name
        installed = try Stamp.inspect(url)
    }

    deinit {
        if (try? Stamp.inspect(url)) == installed { try? FileManager.default.removeItem(at: url) }
    }
}

private struct ReviewOriginal: Sendable {
    let binding: CloudBinding
    let objects: DiskVaultObjects
    let item: CloudAsset

    init(_ source: VaultConflictOriginal, binding: CloudBinding, home: URL) throws {
        let prefix = binding.manifest.contentRoot + "/"
        guard source.path.hasPrefix(prefix) else { throw CloudTransportError.unsafeRoute }
        let path = String(source.path.dropFirst(prefix.count))
        let item = CloudAsset(
            lessonID: source.lessonID, path: path, attachment: source.asset,
            blob: source.blob, availability: .remoteOnly)
        try item.validate()
        let objects = DiskVaultObjects(home: home, namespace: binding.id)
        if item.isLFS {
            let pointer = try LFSPointer(data: objects.readChecked(source.blob, limit: 1023))
            guard pointer.oid == source.asset.contentHash.hex, pointer.size == source.asset.byteLength else {
                throw CloudTransportError.invalidPointer
            }
        }
        self.binding = binding
        self.objects = objects
        self.item = item
    }

    private func destination() throws -> URL {
        try objects.checkSpace(item.size)
        let ext = (item.path as NSString).pathExtension.lowercased()
        let path = "Cloud/Previews/\(binding.id)/Versions/\(UUID()).\(ext)"
        return try FileTree.target(path, root: objects.home, create: true)
    }

    private func check(_ url: URL) throws -> DiskFile {
        let file = try DiskFile(url, expected: item.attachment.contentHash.hex)
        guard file.size == item.size else { throw CloudTransportError.invalidObject }
        if !item.isLFS, try GitBlobHash.oid(file: url) != item.blob.oid { throw CloudTransportError.invalidObject }
        if file.size < 1024,
            try FileTree.readFile(url).starts(with: "version https://git-lfs.github.com/spec/".utf8)
        {
            throw CloudTransportError.invalidPointer
        }
        try file.validateAttachment(path: item.path)
        return file
    }

    func local() throws -> CloudVersionPreview? {
        let source = try item.isLFS ? objects.original(item.attachment.contentHash.hex) : objects.url(item.blob)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let file = try check(source)
        let output = try destination()
        try file.copy(to: output)
        return try CloudVersionPreview(url: output, name: (item.path as NSString).lastPathComponent)
    }

    func fetch(_ loader: CloudReader) async throws -> CloudVersionPreview {
        guard item.size <= binding.options.transferLimit else { throw SyncIssue.transferBudget(item.size) }
        let output = try destination()
        do {
            try await loader.downloadOriginal(item, branch: binding.key.branch, to: output)
            try Task.checkCancellation()
            return try CloudVersionPreview(url: output, name: (item.path as NSString).lastPathComponent)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}

extension Library {
    fileprivate func originalEvidence(_ conflict: VaultConflict, side: VaultVersionSide, fileID: String?) throws
        -> ReviewOriginal
    {
        try journal.locked {
            guard let binding = try cloud.binding(), let checkpoint = try cloud.checkpoint(binding),
                try checkpoint.conflicts.contains(conflict)
                    || cloud.get([VaultConflict].self, CloudPaths.preserved)?.contains(conflict) == true,
                let reference = conflict.file(fileID)?.originals?[side.rawValue]
            else { throw SyncIssue.stalePreview }
            return try ReviewOriginal(reference, binding: binding, home: home)
        }
    }

    /// Never hold the library actor or the journal lock while streaming bytes.
    public nonisolated func localConflictOriginal(
        _ conflict: VaultConflict, side: VaultVersionSide, fileID: String? = nil
    ) async throws -> CloudVersionPreview? {
        let evidence = try await originalEvidence(conflict, side: side, fileID: fileID)
        let worker = Task.detached(priority: .userInitiated) { try evidence.local() }
        return try await withTaskCancellationHandler(
            operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
}

extension CloudCoordinator {
    public func previewConflictOriginal(
        _ conflict: VaultConflict, side: VaultVersionSide, fileID: String? = nil
    ) async throws -> CloudVersionPreview {
        let evidence = try await library.originalEvidence(conflict, side: side, fileID: fileID)
        return try await readBound(.conflict, matching: evidence.binding) { _, loader in
            try await evidence.fetch(loader)
        }
    }

    public func previewHistoryOriginal(
        _ item: CloudHistoryItem, version: CloudVersion, historical: Bool
    ) async throws -> CloudVersionPreview {
        try await readBound(.history) { binding, loader in
            try await historicalOriginal(
                item, version: version, historical: historical, binding: binding, loader: loader)
        }
    }

    private func historicalOriginal(
        _ item: CloudHistoryItem, version: CloudVersion, historical: Bool, binding: CloudBinding,
        loader: CloudReader
    ) async throws -> CloudVersionPreview {
        guard let checkpoint = try files.checkpoint(binding), checkpoint.commit == item.expectedHead,
            version.kind == "attachment",
            item.versions.contains(where: { $0.key == version.key && $0.path == version.path })
        else { throw SyncIssue.stalePreview }
        let repo = loader.repository
        let index: VaultIndex
        if historical {
            guard try await transport.isAncestor(repo, ancestor: item.commit, descendant: checkpoint.commit)
            else { throw SyncIssue.untrustedHistory }
            index = try await loader.read(.init(oid: item.commit), binding: binding).index
        } else {
            index = try loader.format.validate(loader.objects.snapshot(checkpoint.confirmed))
        }
        guard let entity = index.entities[version.id], let asset = index.attachments[version.id],
            let lesson = entity.parentId, entity.path == (historical ? version.path : version.current)
        else { throw SyncIssue.stalePreview }
        let record = VaultConflictOriginal(lessonID: lesson, path: entity.path, blob: entity.blob, asset: asset)
        let evidence = try ReviewOriginal(record, binding: binding, home: home)
        if let local = try evidence.local() { return local }
        let file = try await evidence.fetch(loader)
        _ = try active(binding)
        return file
    }
}
