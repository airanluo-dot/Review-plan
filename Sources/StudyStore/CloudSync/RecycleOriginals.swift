import Foundation
import StudyCore

extension Library {
    /// Removing a remote-only attachment is an explicit logical deletion. If
    /// its bytes are not already here, keep the exact prior commit and object
    /// in the private trash. Never write a pointer as a restored attachment.
    func archiveAttachment(
        _ item: CloudAsset, lesson: Lesson, current: Snapshot, copy: inout WorkingCopy
    ) throws -> TrashEntry {
        let token = UUID()
        let version = try archivedVersion(item, current: current)
        var record = TrashArchive(
            kind: .attachment, parent: lesson.id, subject: item.id,
            file: item.path, originals: [version])
        var saved = [String: String]()
        if tree.files[item.path] != nil || tree.streams[item.path] != nil {
            try archiveBytes(item.path, token: token, saved: &saved, copy: &copy)
        } else {
            guard item.confirmed, tree.virtual[item.path]?.availability != .missing,
                let binding = try cloud.binding(), let checkpoint = try cloud.checkpoint(binding)
            else {
                throw SyncIssue.missing(item.path)
            }
            let objects = DiskVaultObjects(home: home, namespace: binding.id)
            let source = try item.isLFS ? objects.original(item.attachment.contentHash.hex) : objects.url(item.blob)
            if FileManager.default.fileExists(atPath: source.path) {
                let file = try DiskFile(source, expected: item.attachment.contentHash.hex)
                guard file.size == item.size else { throw CloudTransportError.invalidObject }
                try file.validateAttachment(path: item.path)
                let key = "private/trash/\(token)/" + item.path
                copy.streamPatches[key] = .init(after: file)
                copy.times[key] = item.moment ?? file.stamp.moment
                saved[item.path] = file.sha256
            } else {
                record.remote = ArchivedVersion(namespace: binding.id, commit: checkpoint.commit)
            }
        }
        return .init(
            id: token, lesson: lesson.id, title: (item.path as NSString).lastPathComponent,
            date: Date(), directory: lesson.path, files: saved, archive: record)
    }

    func installArchivedFile(_ file: DiskFile, entry: TrashEntry, binding: CloudBinding) throws {
        try journal.locked {
            guard let live = try cloud.binding(), live.id == binding.id, live.key == binding.key,
                !live.disconnected, !live.paused, let info = entry.archive, let receipt = info.remote,
                let source = info.originals.first, receipt.namespace == live.id,
                source.item.contentHash.hex == file.sha256, file.size == source.item.byteLength
            else { throw SyncIssue.changed }
            guard let before = try journal.current(Journal.state) else { throw SyncIssue.changed }
            var personal = try Personal.decode(before)
            guard let index = personal.trash.firstIndex(of: entry) else { throw SyncIssue.stalePreview }
            let path = entry.privatePath(source.path)
            guard try journal.moment(path) == nil else { throw SyncIssue.changed }
            personal.trash[index].files[source.path] = file.sha256
            personal.trash[index].archive?.remote = nil
            try personal.trash[index].validateArchive()
            let cleanup = InstalledDownload(namespace: binding.id, id: entry.id, stamp: file.stamp)
            try journal.commit(
                title: "补齐回收站的原件", before: [Journal.state: before],
                after: [Journal.state: try personal.encoded()], times: [path: source.time ?? file.stamp.moment],
                streams: [path: .init(after: file, immutableSource: true)], recordSync: false,
                residencyOnly: true, installedDownloads: [cleanup])
        }
    }
}

extension CloudCoordinator {
    /// Resolve an exact archived version, even when the visible branch no
    /// longer contains it. Verify scope, history, registry, byte count, hash
    /// and type before completing the local private archive transaction.
    public func materializeTrash(_ tokens: Set<UUID>) async throws {
        guard !tokens.isEmpty else { return }
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        let binding = try active()
        do {
            let current = try await library.scan().personal
            let selection = current.trash.filter { tokens.contains($0.id) }
            guard tokens.count == selection.count else { throw SyncIssue.stalePreview }
            let requested = selection.filter(\.needsOriginal)
            if requested.isEmpty { return }
            for entry in requested {
                if let source = entry.archive?.originals.first, source.item.storage.kind == "lfs",
                    source.item.byteLength > binding.options.lfsObjectLimit
                {
                    throw SyncIssue.originalLimit(source.item.byteLength)
                }
            }
            let estimate = requested.reduce(Int64(0)) { $0 + ($1.archive?.originals.first?.item.byteLength ?? 0) }
            guard estimate <= binding.options.transferLimit else { throw SyncIssue.transferBudget(estimate) }
            guard let head = binding.confirmedCommit else { throw SyncIssue.untrustedHistory }
            let repo = try await verified(binding.repository)
            let loader = reader(binding, repo: repo)
            var previous: PinnedVault?
            for (index, entry) in requested.sorted(by: {
                ($0.archive?.remote?.commit ?? "") < ($1.archive?.remote?.commit ?? "")
            }).enumerated() {
                _ = try active(binding)
                guard let record = entry.archive, let proof = record.remote,
                    proof.namespace == binding.id, let archived = record.originals.first
                else {
                    throw CloudTransportError.identityChanged
                }
                if previous?.head.oid != proof.commit {
                    guard try await transport.isAncestor(repo, ancestor: proof.commit, descendant: head) else {
                        throw SyncIssue.untrustedHistory
                    }
                    previous = try await DownloadPurpose.$current.withValue(.trash) {
                        try await DownloadPurpose.$originalID.withValue(entry.id) {
                            try await loader.read(CloudHead(oid: proof.commit), binding: binding)
                        }
                    }
                }
                guard let inventory = previous?.index, let source = inventory.attachments[entry.subject],
                    let entity = inventory.entities[entry.subject], entity.blob == archived.blob,
                    source.contentHash == archived.item.contentHash, source.byteLength == archived.item.byteLength,
                    source.storage.kind == archived.item.storage.kind
                else { throw SyncIssue.untrustedHistory }
                let item = archived.asset(at: archived.path, online: true)
                try loader.objects.checkSpace(item.size * 2)
                let stage = try loader.objects.temporary(entry.id)
                progress(.init(.downloading, completed: index, total: requested.count))
                let file: DiskFile
                if FileManager.default.fileExists(atPath: stage.path) {
                    let pending = try DiskFile(stage, expected: archived.item.contentHash.hex)
                    guard pending.size == item.size else { throw CloudTransportError.invalidObject }
                    if !item.isLFS, try GitBlobHash.oid(file: stage) != item.blob.oid {
                        throw CloudTransportError.invalidObject
                    }
                    try pending.validateAttachment(path: item.path)
                    file = pending
                } else {
                    file = try await DownloadPurpose.$current.withValue(.trash) {
                        try await DownloadPurpose.$originalID.withValue(entry.id) {
                            try await AcceleratedDownload.$scope.withValue(binding.id) {
                                try await loader.downloadOriginal(item, branch: binding.key.branch, to: stage)
                            }
                        }
                    }
                }
                _ = try active(binding)
                try await library.installArchivedFile(file, entry: entry, binding: binding)
                progress(.init(.downloading, completed: index + 1, total: requested.count))
            }
        } catch {
            try retainRestriction(error, for: binding)
            throw error
        }
    }
}
