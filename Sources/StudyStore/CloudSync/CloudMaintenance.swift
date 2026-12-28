import Foundation
import StudyCore

/// One opportunistic sweep per open vault per day, never an extra daemon.
/// A restart can trigger a new check but cannot change the minimum object age.
actor MaintenanceSchedule {
    static let shared = MaintenanceSchedule()
    private var last = [UUID: ContinuousClock.Instant]()

    func due(_ id: UUID, now: ContinuousClock.Instant = .now) -> Bool {
        if let prior = last[id], prior.duration(to: now) < .seconds(86_400) { return false }
        if last.count >= 1024 { last = last.filter { $0.value.duration(to: now) < .seconds(86_400) } }
        last[id] = now
        return true
    }
}

/// The owner holds the publication lease, not write.lock. Enumerating a depot,
/// reading older snapshots and hashing large originals must not stall editing.
/// Recheck the binding generation and both exact inode stamps under write.lock
/// before each removal. A local change abandons the old sweep.
struct CloudMaintenance: Sendable {
    let root: URL
    let home: URL
    private var journal: Journal { .init(root: root, home: home) }
    private var files: CloudFiles { .init(home: home) }

    private struct Sample {
        let binding: CloudBinding
        let checkpoint: CloudCheckpoint
        let assets: CloudAssets
        let retained: [VaultConflict]
        let archived: [ArchivedOriginal]
        let downloads: HydrationLedger
    }

    private func sample() throws -> Sample? {
        try journal.locked {
            guard let binding = try files.binding(), !binding.disconnected,
                let checkpoint = try files.checkpoint(binding),
                try files.batch(binding) == nil, try files.mutations(binding).isEmpty,
                try files.intent(binding) == nil
            else { return nil }
            let downloads = try HydrationLedger.load(files, binding: binding)
            let retained = try files.get([VaultConflict].self, CloudPaths.preserved) ?? []
            let personal = try Personal.decode(journal.current(Journal.state))
            let archived = personal.pendingTrashDownloads.flatMap { $0.archive?.originals ?? [] }
            return .init(
                binding: binding, checkpoint: checkpoint, assets: try files.assets(),
                retained: retained, archived: archived, downloads: downloads)
        }
    }

    @discardableResult
    func reclaim(olderThan cutoff: Date?, originals selected: Set<String>? = nil) throws -> Int64 {
        try Task.checkCancellation()
        guard let state = try sample() else { return 0 }
        let depot = DiskVaultObjects(home: home, namespace: state.binding.id)
        var preservedGit = Set<String>(), preservedOriginals = Set<String>()
        let checkpoint = state.checkpoint
        for ticket in state.downloads.tickets.values {
            preservedGit.insert(ticket.blob.oid)
            preservedOriginals.insert(ticket.digest)
        }
        for conflict in checkpoint.conflicts + state.retained {
            for detail in [conflict.primaryFile] + (conflict.relatedFiles ?? []) {
                preservedGit.formUnion([detail.base, detail.local, detail.remote].compactMap { $0?.oid })
                for source in detail.originals?.values ?? [:].values {
                    preservedGit.insert(source.blob.oid)
                    preservedOriginals.insert(source.asset.contentHash.hex)
                }
            }
        }
        for source in state.archived {
            preservedGit.insert(source.blob.oid)
            preservedOriginals.insert(source.item.contentHash.hex)
        }
        for item in state.assets.items.values {
            preservedGit.insert(item.blob.oid)
            if !item.confirmed || item.transfer != nil || item.removed || item.conversion != nil {
                preservedOriginals.insert(item.attachment.contentHash.hex)
            }
        }
        var removed: Int64 = 0
        let fm = FileManager.default
        if checkpoint.conflicts.isEmpty {
            for item in state.assets.items.values where item.isLFS && item.isLocal && item.confirmed {
                try Task.checkCancellation()
                let digest = item.attachment.contentHash.hex
                guard !preservedOriginals.contains(digest), selected?.contains(digest) != false else { continue }
                let temporary = try depot.original(digest)
                guard fm.fileExists(atPath: temporary.path) else { continue }
                let live = try FileTree.target(item.path, root: root)
                guard let first = try? Stamp.inspect(live), first.size == item.size,
                    let second = try? Stamp.inspect(temporary), second.size == item.size,
                    try GitBlobHash.sha256(file: live) == digest, try GitBlobHash.sha256(file: temporary) == digest
                else { continue }
                try journal.locked {
                    guard try files.binding() == state.binding else { throw SyncIssue.changed }
                    guard try depot.original(digest) == temporary,
                        try FileTree.target(item.path, root: root) == live,
                        try Stamp.inspect(live) == first, try Stamp.inspect(temporary) == second
                    else { return }
                    try fm.removeItem(at: temporary)
                    removed += item.size
                }
            }
        }
        guard let cutoff else { return removed }
        if checkpoint.conflicts.isEmpty {
            removed += try retireDownloads(state, depot: depot, cutoff: cutoff)
        }
        // Do not use the file-protection set as the visited set for snapshot
        // manifests. A content blob could itself have a snapshot's hash.
        let handles = Set([checkpoint.confirmed, checkpoint.base, checkpoint.working])
        for reference in handles {
            preservedGit.insert(reference.oid)
            preservedGit.formUnion(try depot.snapshot(reference).files.values.map(\.oid))
        }
        let area = depot.directory.appendingPathComponent("Objects")
        try FileTree.directory(area)
        for prefix in try fm.contentsOfDirectory(atPath: area.path) where GitBlobHash.valid(prefix, length: 2) {
            try Task.checkCancellation()
            let shard = area.appendingPathComponent(prefix)
            try FileTree.directory(shard)
            for oid in try fm.contentsOfDirectory(atPath: shard.path)
            where GitBlobHash.valid(oid) && oid.hasPrefix(prefix) && !preservedGit.contains(oid) {
                try Task.checkCancellation()
                let object = VaultBlob(oid: oid, size: 0)
                let file = try depot.url(object)
                let stamp = try Stamp.inspect(file)
                guard stamp.moment.date < cutoff, try GitBlobHash.oid(file: file) == oid else { continue }
                try journal.locked {
                    guard try files.binding() == state.binding else { throw SyncIssue.changed }
                    guard try depot.url(object) == file, try Stamp.inspect(file) == stamp else { return }
                    try fm.removeItem(at: file)
                    removed += Int64(stamp.size)
                }
            }
        }
        let staging = depot.directory.appendingPathComponent("Staging")
        if fm.fileExists(atPath: staging.path) { removed += try DownloadStaging.reclaim(in: staging) }
        return removed
    }

    /// A receipt protects only its exact original, not every blob in the vault.
    /// Hash outside the edit lock. A matching ticket, version, inode and age
    /// are all required before removing an obsolete complete staging file.
    private func retireDownloads(_ state: Sample, depot: DiskVaultObjects, cutoff: Date) throws -> Int64 {
        var ledger = state.downloads
        ledger.pruneObsolete(against: state.assets)
        let retired = ledger.retired ?? [:]
        // Dropping only one of several claims on a shared stage also changes
        // the durable ledger, even while the stage itself remains current.
        guard ledger != state.downloads || !retired.isEmpty else { return 0 }
        var disposable = [UUID: DiskFile]()
        var absent = Set<UUID>()
        for (id, ticket) in retired {
            try Task.checkCancellation()
            do {
                let entry = try DownloadFiles(staging: depot.temporary(id))
                guard try entry.size(entry.staging) != nil else {
                    absent.insert(id)
                    continue
                }
                guard try Stamp.inspect(entry.staging).moment.date < cutoff else { continue }
                disposable[id] = try DiskFile(entry.staging, expected: ticket.digest)
            } catch is CancellationError { throw CancellationError() } catch {
                // Leave unfamiliar, linked, and mismatching files intact.
                continue
            }
        }
        guard ledger != state.downloads || !disposable.isEmpty || !absent.isEmpty else { return 0 }
        return try journal.locked {
            try Task.checkCancellation()
            guard try files.binding() == state.binding, try files.assets() == state.assets,
                try HydrationLedger.load(files, binding: state.binding) == state.downloads
            else {
                throw SyncIssue.changed
            }
            var removed: Int64 = 0
            for id in absent {
                let file = try depot.temporary(id)
                if !FileManager.default.fileExists(atPath: file.path) { ledger.retired?[id] = nil }
            }
            for (id, file) in disposable {
                guard let entry = try? DownloadFiles(staging: depot.temporary(id)), entry.staging == file.url,
                    (try? Stamp.inspect(file.url)) == file.stamp
                else { continue }
                try entry.remove(file.url)
                ledger.retired?[id] = nil
                removed += file.size
            }
            if ledger.retired?.isEmpty == true { ledger.retired = nil }
            if ledger != state.downloads {
                if let data = try ledger.encoded() {
                    try FileTree.write(data, path: CloudPaths.relative(CloudPaths.hydration), root: home)
                } else {
                    try files.remove(CloudPaths.hydration)
                }
            }
            return removed
        }
    }
}

extension Library {
    /// User-initiated cache release is distinct from the automatic sweep.
    /// Only an explicit action, or a new attachment that needs space, may
    /// evict the downloaded resident copies in the course directory.
    @discardableResult
    public nonisolated func clearVerifiedCache() async throws -> Int64 {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        let assets = try await cloudSummary().assets
        var count: Int64 = 0
        for item in assets where item.canEvict {
            try Task.checkCancellation()
            count += try await releaseEligibleCache(item.id)
        }
        let sweep = CloudMaintenance(root: root, home: home)
        do { count += try sweep.reclaim(olderThan: Date().addingTimeInterval(-86_400)) } catch SyncIssue.changed {
            return count
        }
        return count
    }
}
