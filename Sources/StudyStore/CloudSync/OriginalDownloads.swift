import Foundation
import StudyCore

/// Each destination has its own asset identity. Equal immutable versions may
/// share one transfer in this account, library and batch only.
private struct OriginalVersion: Hashable, Sendable {
    let blob: VaultBlob
    let digest: String
    let size: Int64
    let lfs: Bool

    init(_ asset: CloudAsset) {
        blob = asset.blob
        digest = asset.attachment.contentHash.hex
        size = asset.size
        lfs = asset.isLFS
    }
}

private struct HydrationJob: Sendable {
    let stage: UUID
    let items: [CloudAsset]

    func ticket(for item: CloudAsset, in binding: CloudBinding) -> HydrationTicket {
        .init(key: binding.key, asset: item.id, blob: item.blob, digest: item.attachment.contentHash.hex, id: stage)
    }
}

struct HydrationLedger: Codable, Equatable, Sendable {
    var version = 1
    var tickets = [UUID: HydrationTicket]()
    // Keyed by staging UUID. Keep provenance for superseded, already
    // materialized stages until a later sweep can recheck the exact bytes.
    var retired: [UUID: HydrationTicket]?

    static func load(_ files: CloudFiles, binding: CloudBinding) throws -> Self {
        guard let data = try files.bytes(CloudPaths.hydration) else { return Self() }
        let ledger: Self
        if let previous = try? JSONDecoder().decode(HydrationTicket.self, from: data) {
            ledger = .init(tickets: [previous.asset: previous])
        } else {
            ledger = try JSONDecoder().decode(Self.self, from: data)
        }
        guard ledger.version == 1 else { throw CloudTransportError.invalidObject }
        var identities = [UUID: HydrationTicket]()
        for (id, ticket) in ledger.tickets {
            guard ticket.key == binding.key, ticket.asset == id, GitBlobHash.valid(ticket.digest, length: 64),
                GitBlobHash.valid(ticket.blob.oid), ticket.blob.size > 0
            else { throw CloudTransportError.invalidObject }
            if let other = identities.updateValue(ticket, forKey: ticket.id) {
                guard other.blob == ticket.blob, other.digest == ticket.digest else {
                    throw CloudTransportError.invalidObject
                }
            }
        }
        for (id, ticket) in ledger.retired ?? [:] {
            guard ticket.id == id, ticket.key == binding.key, identities[id] == nil,
                GitBlobHash.valid(ticket.digest, length: 64), GitBlobHash.valid(ticket.blob.oid),
                ticket.blob.size > 0
            else { throw CloudTransportError.invalidObject }
        }
        return ledger
    }

    /// A stage shared by several equal originals remains live until its last
    /// destination is retired. Installed stages have their own journal cleanup.
    mutating func rememberDisplaced(_ prior: [UUID: HydrationTicket]) {
        guard !prior.isEmpty else { return }
        let retained = Set(tickets.values.map(\.id))
        for item in prior.values where !retained.contains(item.id) {
            if retired == nil { retired = [:] }
            retired?[item.id] = item
        }
    }

    mutating func pruneObsolete(against assets: CloudAssets) {
        let prior = tickets
        tickets = prior.filter { id, ticket in
            guard let row = assets.items[id] else { return false }
            return !row.removed && !row.isLocal && row.blob == ticket.blob
                && row.attachment.contentHash.hex == ticket.digest
        }
        rememberDisplaced(prior)
    }

    func encoded() throws -> Data? {
        try tickets.isEmpty && retired?.isEmpty != false ? nil : CloudFiles.encode(self)
    }
}

private struct HydrationResult: Sendable {
    let job: HydrationJob
    let result: Result<DiskFile, Error>
}

/// Ownership is one cross-process publication lease. Within the lease the
/// downloader controls network permits, the journal installs verified results,
/// and normal editing never waits for an HTTP connection.
extension CloudCoordinator {
    @discardableResult
    public func hydrate(_ id: UUID) async throws -> URL {
        let urls = try await hydrateOriginals([id])
        guard let value = urls[id] else { throw SyncIssue.changed }
        return value
    }

    @discardableResult
    public func hydrateOriginals(_ ids: [UUID], protecting keep: Set<UUID> = []) async throws -> [UUID: URL] {
        guard !ids.isEmpty else { return [:] }
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        let binding = try active()
        try recoverPriorTransfers(binding)
        do { return try await materialize(ids, protecting: keep, binding: binding) } catch {
            try retainRestriction(error, for: binding)
            throw error
        }
    }

    private func materialize(_ ids: [UUID], protecting keep: Set<UUID>, binding: CloudBinding)
        async throws -> [UUID: URL]
    {
        let selected = Set(ids)
        let source = try journal.locked { () -> ([CloudAsset], VaultSnapshot, HydrationLedger) in
            guard let checkpoint = try files.checkpoint(binding), try files.batch(binding) == nil else {
                throw SyncIssue.protected
            }
            let assets = try files.assets()
            let items = try selected.map { id -> CloudAsset in
                guard let item = assets.items[id], item.id == id, !item.removed else { throw SyncIssue.changed }
                try item.validate()
                return item
            }.sorted { $0.path < $1.path }
            return (
                items, try reader(binding).objects.snapshot(checkpoint.confirmed),
                try HydrationLedger.load(files, binding: binding)
            )
        }
        var urls = [UUID: URL]()
        var groups = [OriginalVersion: [CloudAsset]]()
        var destinations: Int64 = 0, transfers: Int64 = 0
        var existing = [UUID: (CloudAsset, DiskFile)]()
        for item in source.0 {
            try Task.checkCancellation()
            let output = try FileTree.target(item.path, root: library.root)
            urls[item.id] = output
            let ref = source.1.files[binding.manifest.contentRoot + "/" + item.path]
            guard item.confirmed, ref == item.blob else { throw SyncIssue.protected }
            if FileManager.default.fileExists(atPath: output.path) {
                let file = try DiskFile(output)
                guard file.size == item.size, file.sha256 == item.attachment.contentHash.hex else {
                    throw SyncIssue.protected
                }
                if !item.isLocal {
                    try verifyExisting(file, item: item, objects: reader(binding).objects)
                    existing[item.id] = (item, file)
                }
                continue
            }
            guard !item.isLFS || item.size <= binding.options.lfsObjectLimit else {
                throw SyncIssue.originalLimit(item.size)
            }
            let version = OriginalVersion(item)
            if groups[version] == nil { transfers += item.size }
            destinations += item.size
            groups[version, default: []].append(item)
        }
        guard transfers <= binding.options.transferLimit else { throw SyncIssue.transferBudget(transfers) }
        if !existing.isEmpty { try confirmExisting(existing, binding: binding) }
        if groups.isEmpty { return urls }

        let repo = try await verified(binding.repository)
        try binding.check(repo)
        let loader = reader(binding, repo: repo)
        try await library.reserveCache(
            destinations, protecting: selected.union(keep), limit: binding.options.cacheLimit)
        var jobs = [HydrationJob]()
        for (version, items) in groups {
            let previous = items.compactMap { source.2.tickets[$0.id] }.first {
                $0.blob == version.blob && $0.digest == version.digest
            }
            jobs.append(.init(stage: previous?.id ?? UUID(), items: items))
        }
        jobs.sort { ($0.items.first?.path ?? "") < ($1.items.first?.path ?? "") }
        let total = jobs.reduce(0) { $0 + $1.items.count }
        var completed = 0
        var failure: Error?
        progress(.init(.downloading, completed: 0, total: total))
        // Keep at most 12 verified versions staged, then update the registry
        // and all corresponding local files together. Avoid encoding an entire
        // large registry for every individual attachment.
        for start in stride(from: 0, to: jobs.count, by: 12) {
            _ = try active(binding)
            let chunk = Array(jobs[start..<min(start + 12, jobs.count)])
            let stageBytes = chunk.reduce(Int64(0)) { $0 + ($1.items.first?.size ?? 0) }
            let installBytes = chunk.reduce(Int64(0)) { $0 + $1.items.reduce(0, { $0 + $1.size }) }
            try loader.objects.checkSpace(stageBytes + installBytes)
            try DiskVaultObjects.checkSpace(installBytes, in: library.root)
            try begin(chunk, binding: binding)
            do {
                let results = try await AcceleratedDownload.$scope.withValue(binding.id) {
                    try await self.transfer(chunk, binding: binding, loader: loader)
                }
                _ = try active(binding)
                try install(results, binding: binding)
                for result in results {
                    switch result.result {
                    case .success: completed += result.job.items.count
                    case .failure(let error): failure = failure ?? error
                    }
                }
                progress(.init(.downloading, completed: completed, total: total))
            } catch {
                markInterrupted(chunk, binding: binding, error: error)
                throw error
            }
        }
        if let failure { throw failure }
        return urls
    }

    private func checkOwner(_ binding: CloudBinding) throws {
        guard let value = try files.binding(), value.key == binding.key, value.id == binding.id,
            value.credentialContext == context, value.options == binding.options,
            value.connectionRevision == binding.connectionRevision, !value.paused, !value.disconnected,
            try files.batch(value) == nil
        else { throw SyncIssue.changed }
    }

    /// A user may independently restore the exact file while a transfer was
    /// interrupted. Adopt its verified bytes without making it disposable.
    private func confirmExisting(_ values: [UUID: (CloudAsset, DiskFile)], binding: CloudBinding) throws {
        try journal.locked {
            try checkOwner(binding)
            var table = try files.assets()
            var ledger = try HydrationLedger.load(files, binding: binding)
            let previous = ledger.tickets
            for (id, pair) in values {
                guard table.items[id] == pair.0, try Stamp.inspect(pair.1.url) == pair.1.stamp else {
                    throw SyncIssue.changed
                }
                table.items[id]?.availability = .available
                table.items[id]?.confirmed = true
                table.items[id]?.cacheCopy = false
                table.items[id]?.transfer = nil
                table.items[id]?.lastAccess = Date()
                table.items[id]?.error = nil
                ledger.tickets[id] = nil
            }
            ledger.rememberDisplaced(previous)
            try saveResidency("核对已有原件", table: table, ledger: ledger)
        }
    }

    private func begin(_ jobs: [HydrationJob], binding: CloudBinding) throws {
        try journal.locked {
            try checkOwner(binding)
            var assets = try files.assets()
            var ledger = try HydrationLedger.load(files, binding: binding)
            let previous = ledger.tickets
            for job in jobs {
                for item in job.items {
                    guard assets.items[item.id] == item else { throw SyncIssue.changed }
                    ledger.tickets[item.id] = job.ticket(for: item, in: binding)
                    assets.items[item.id]?.availability = .downloading
                    assets.items[item.id]?.transfer = job.stage
                    assets.items[item.id]?.error = nil
                }
            }
            ledger.rememberDisplaced(previous)
            try saveResidency("准备下载原件", table: assets, ledger: ledger)
        }
    }

    private func transfer(_ jobs: [HydrationJob], binding: CloudBinding, loader: CloudReader)
        async throws -> [HydrationResult]
    {
        try await withThrowingTaskGroup(of: HydrationResult.self) { group in
            var iterator = jobs.makeIterator()
            var results = [HydrationResult]()
            func submit() {
                guard let job = iterator.next() else { return }
                group.addTask {
                    try Task.checkCancellation()
                    do {
                        let file = try await DownloadPurpose.$current.withValue(.original) {
                            try await DownloadPurpose.$originalID.withValue(job.items.first?.id) {
                                try await self.fetch(job, binding: binding, loader: loader)
                            }
                        }
                        return .init(job: job, result: .success(file))
                    } catch is CancellationError {
                        // Cancelling one task from Downloads must not cancel
                        // independent siblings or discard completed originals.
                        try Task.checkCancellation()
                        return .init(job: job, result: .failure(CancellationError()))
                    } catch let reason as CloudTransportError {
                        switch reason {
                        case .rateLimited, .unauthorized, .offline, .identityChanged, .visibilityChanged,
                            .installationRequired, .forbidden, .organizationPolicy:
                            throw reason
                        default: return .init(job: job, result: .failure(reason))
                        }
                    } catch {
                        #if os(macOS)
                        if error is CloudAuthError { throw error }
                        #endif
                        return .init(job: job, result: .failure(error))
                    }
                }
            }
            for _ in 0..<3 { submit() }
            while let result = try await group.next() {
                try Task.checkCancellation()
                results.append(result)
                submit()
            }
            return results
        }
    }

    private func fetch(_ job: HydrationJob, binding: CloudBinding, loader: CloudReader) async throws -> DiskFile {
        guard let item = job.items.first else { throw SyncIssue.changed }
        _ = try active(binding)
        let stage = try loader.objects.temporary(job.stage)
        var source: DiskFile?
        if FileManager.default.fileExists(atPath: stage.path) {
            let existing = try DiskFile(stage)
            if existing.sha256 == item.attachment.contentHash.hex && existing.size == item.size {
                try verifyExisting(existing, item: item, objects: loader.objects)
                source = existing
            } else {
                guard try Stamp.inspect(stage) == existing.stamp else { throw SyncIssue.changed }
                try FileManager.default.removeItem(at: stage)
            }
        }
        let file: DiskFile
        if let source {
            file = source
        } else {
            file = try await loader.downloadOriginal(item, branch: binding.key.branch, to: stage)
        }
        for other in job.items.dropFirst() {
            if (other.path as NSString).pathExtension != (item.path as NSString).pathExtension {
                try file.validateAttachment(path: other.path)
            }
        }
        return file
    }

    private func verifyExisting(_ file: DiskFile, item: CloudAsset, objects: DiskVaultObjects) throws {
        guard file.size == item.size, file.sha256 == item.attachment.contentHash.hex else {
            throw CloudTransportError.invalidObject
        }
        if item.isLFS {
            guard try LFSPointer(data: objects.read(item.blob)) == LFSPointer(oid: file.sha256, size: file.size)
            else { throw CloudTransportError.invalidPointer }
        } else {
            guard try GitBlobHash.oid(file: file.url) == item.blob.oid else {
                throw CloudTransportError.invalidObject
            }
        }
        if file.size < 1024,
            try FileTree.readFile(file.url).starts(with: "version https://git-lfs.github.com/spec/".utf8)
        {
            throw CloudTransportError.invalidPointer
        }
        try file.validateAttachment(path: item.path)
    }

    private func install(_ results: [HydrationResult], binding: CloudBinding) throws {
        try journal.locked {
            try checkOwner(binding)
            var table = try files.assets()
            var ledger = try HydrationLedger.load(files, binding: binding)
            var copies = [String: StreamPatch]()
            var times = FileMoments()
            var cleanup = [InstalledDownload]()
            for result in results {
                let job = result.job
                for item in job.items {
                    let output = try FileTree.target(item.path, root: library.root)
                    guard let current = table.items[item.id], current.transfer == job.stage,
                        current.blob == item.blob, current.path == item.path, !current.removed,
                        current.attachment == item.attachment, current.confirmed,
                        !FileManager.default.fileExists(atPath: output.path),
                        ledger.tickets[item.id]?.id == job.stage
                    else { throw SyncIssue.changed }
                    table.items[item.id]?.transfer = nil
                    switch result.result {
                    case .failure(let error):
                        table.items[item.id]?.availability = .failed
                        table.items[item.id]?.error = Self.downloadMessage(error)
                    case .success(let file):
                        let key = "content/" + item.path
                        guard file.sha256 == item.attachment.contentHash.hex, file.size == item.size,
                            copies[key] == nil
                        else { throw CloudTransportError.invalidObject }
                        copies[key] = .init(after: file, immutableSource: true)
                        times[key] = item.moment
                        table.items[item.id]?.availability = .available
                        table.items[item.id]?.cacheCopy = true
                        table.items[item.id]?.lastAccess = Date()
                        table.items[item.id]?.error = nil
                        ledger.tickets[item.id] = nil
                    }
                }
                if case .success(let file) = result.result {
                    cleanup.append(.init(namespace: binding.id, id: job.stage, stamp: file.stamp))
                }
            }
            try saveResidency(
                "安装已核对的原件", table: table, ledger: ledger,
                streams: copies, times: times, cleanup: cleanup)
        }
    }

    private func saveResidency(
        _ title: String, table: CloudAssets, ledger: HydrationLedger,
        streams: [String: StreamPatch] = [:], times: FileMoments = [:], cleanup: [InstalledDownload] = []
    ) throws {
        var before = Files(), after = Files()
        before[CloudPaths.assets] = try files.bytes(CloudPaths.assets)
        before[CloudPaths.hydration] = try files.bytes(CloudPaths.hydration)
        after[CloudPaths.assets] = try CloudFiles.encode(table)
        after[CloudPaths.hydration] = try ledger.encoded()
        try journal.commit(
            title: title, before: before, after: after, times: times,
            streams: streams, recordSync: false, residencyOnly: true, installedDownloads: cleanup)
    }

    private static func downloadMessage(_ error: Error) -> String {
        (error as? CloudTransportError)?.localizedDescription
            ?? (error as? SyncIssue)?.localizedDescription
            ?? (error is CancellationError ? "已暂停下载，可以继续。" : "原件未能完整下载，请重试。")
    }

    private func markInterrupted(_ jobs: [HydrationJob], binding: CloudBinding, error: Error) {
        try? journal.locked {
            guard let value = try files.binding(), value.id == binding.id, value.key == binding.key else { return }
            var table = try files.assets()
            for job in jobs {
                for item in job.items where table.items[item.id]?.transfer == job.stage {
                    table.items[item.id]?.availability = .failed
                    table.items[item.id]?.transfer = nil
                    table.items[item.id]?.error = Self.downloadMessage(error)
                }
            }
            try files.put(table, CloudPaths.assets)
        }
    }

    public func downloadPinned() async throws {
        let summary = try await library.cloudSummary()
        let requested = summary.assets.filter {
            $0.availability == .downloading
                || (!$0.isLocal && ($0.pinned || summary.binding?.options.keepOffline == true))
        }
        if !requested.isEmpty { _ = try await hydrateOriginals(requested.map(\.id)) }
    }
}
