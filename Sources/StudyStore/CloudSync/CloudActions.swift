import Foundation
import StudyCore

public struct CloudVersion: Identifiable, Sendable {
    public let id: UUID
    public let kind: String
    public let path: String
    public let category: String?
    public let changed: Bool
    public let current: String?
    public let historical: String?
    public var key: String { (category ?? kind) + "/" + id.uuidString }
}

public struct CloudHistoryItem: Sendable {
    public let commit: String
    public let expectedHead: String
    public let versions: [CloudVersion]
}

public struct CloudComparison: Sendable {
    public let base: String
    public let local: String
    public let remote: String
}

extension Library {
    public func pauseCloud(_ pause: Bool, disconnect: Bool = false) throws {
        try journal.locked {
            guard var binding = try cloud.binding() else { throw SyncIssue.unbound }
            guard pause || !binding.disconnected else { throw SyncIssue.reviewRequired }
            binding.connectionRevision = UUID()
            binding.paused = pause || disconnect
            if disconnect { binding.disconnected = true }
            try cloud.put(binding, CloudPaths.binding)
        }
    }

    public func updateSyncOptions(_ options: SyncOptions) throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try journal.locked {
            guard var binding = try cloud.binding() else { throw SyncIssue.unbound }
            guard binding.canSharePersonal || options.personal == .none else {
                throw CloudTransportError.visibilityChanged
            }
            guard binding.options.personal == options.personal else { throw SyncIssue.reviewRequired }
            binding.options = try options.validated()
            try cloud.put(binding, CloudPaths.binding)
        }
    }

    public func chooseConflict(_ conflict: VaultConflict, choice: VaultChoice?) throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try journal.locked {
            guard let binding = try cloud.binding(), let checkpoint = try cloud.checkpoint(binding),
                checkpoint.conflicts.contains(conflict), try cloud.batch(binding) == nil
            else {
                throw SyncIssue.stalePreview
            }
            let prior = try cloud.get(CloudDecision.self, CloudPaths.decisions)
            var decisions =
                prior?.commit == checkpoint.commit && prior?.revision == binding.sequence
                ? prior?.choices ?? [:] : [:]
            decisions[conflict.id] = choice
            if decisions.isEmpty { try cloud.remove(CloudPaths.decisions); return }
            try cloud.put(
                CloudDecision(
                    key: binding.key, commit: checkpoint.commit,
                    revision: binding.sequence, choices: decisions,
                    conflictIDs: checkpoint.conflicts.map(\.id)), CloudPaths.decisions)
        }
    }

    public func retainedConflicts() throws -> [VaultConflict] {
        try journal.locked { try cloud.get([VaultConflict].self, CloudPaths.preserved) ?? [] }
    }

    public func conflictChoices() throws -> [String: VaultChoice] {
        try journal.locked {
            guard let binding = try cloud.binding(),
                let prior = try cloud.get(CloudDecision.self, CloudPaths.decisions),
                prior.commit == binding.confirmedCommit, prior.revision == binding.sequence
            else { return [:] }
            return prior.choices
        }
    }

    public func compareConflict(_ conflict: VaultConflict) throws -> CloudComparison {
        try journal.locked {
            guard let binding = try cloud.binding(), let checkpoint = try cloud.checkpoint(binding),
                try checkpoint.conflicts.contains(conflict)
                    || cloud.get([VaultConflict].self, CloudPaths.preserved)?.contains(conflict) == true
            else { throw SyncIssue.stalePreview }
            let objects = DiskVaultObjects(home: home, namespace: binding.id)
            func description(_ blob: VaultBlob?, _ name: String?) throws -> String {
                guard let blob else { return "此版本没有该项" }
                return try objects.describe(blob, path: name ?? "资料")
            }
            return try .init(
                base: description(conflict.base, conflict.basePath),
                local: description(conflict.local, conflict.localPath),
                remote: description(conflict.remote, conflict.remotePath))
        }
    }

    public func cloudReadingPositions() throws -> [UUID: [UUID: ReadingPosition]] {
        try journal.locked {
            guard let binding = try cloud.binding(), binding.personal.reading,
                let checkpoint = try cloud.checkpoint(binding)
            else { return [:] }
            let objects = DiskVaultObjects(home: home, namespace: binding.id)
            var result = try VaultFormat(objects: objects).readingPositions(
                in: objects.snapshot(checkpoint.confirmed))
            result[binding.deviceID] = nil
            return result
        }
    }
}

extension DiskVaultObjects {
    func describe(_ blob: VaultBlob, path: String) throws -> String {
        if blob.size < 1024, try has(blob), let pointer = try? LFSPointer(data: read(blob)) {
            return "LFS 原件 · " + ByteCountFormatter.string(fromByteCount: pointer.size, countStyle: .file)
                + " · SHA-256 " + pointer.oid.prefix(12)
        }
        if blob.size <= ContentPath.maxText, try has(blob),
            ["md", "txt", "json"].contains((path as NSString).pathExtension.lowercased())
        {
            let bytes = try read(blob)
            if let value = try? JSONSerialization.jsonObject(with: bytes),
                let formatted = try? JSONSerialization.data(
                    withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            {
                return String(decoding: formatted, as: UTF8.self)
            }
            if let text = String(data: bytes, encoding: .utf8) { return text }
        }
        let count = ByteCountFormatter.string(fromByteCount: blob.size, countStyle: .file)
        return "\(path)\n\(count) · \(blob.oid.prefix(12))"
    }
}

extension CloudCoordinator {
    public func reconnect() async throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        let binding = try active(allowedPaused: true)
        do {
            let repository = try await verified(binding.repository)
            _ = try active(binding, allowedPaused: true)
            let loader = reader(binding, repo: repository)
            let head = try await loader.head(binding.key.branch)
            if let previous = binding.confirmedCommit,
                try await !transport.isAncestor(repository, ancestor: previous, descendant: head.oid)
            {
                throw SyncIssue.historyRewritten
            }
            _ = try active(binding, allowedPaused: true)
            _ = try await DownloadPurpose.$current.withValue(.preview) {
                try await AcceleratedDownload.$scope.withValue(binding.id) {
                    try await loader.read(head, binding: binding)
                }
            }
            try journal.locked {
                try Task.checkCancellation()
                guard var latest = try files.binding(), latest.key == binding.key, latest.id == binding.id,
                    latest.credentialContext == context, latest.options == binding.options,
                    latest.connectionRevision == binding.connectionRevision,
                    latest.paused == binding.paused, latest.disconnected == binding.disconnected,
                    latest.confirmedCommit == binding.confirmedCommit
                else { throw SyncIssue.changed }
                if let retry = latest.retryAfter, retry > Date() {
                    throw CloudTransportError.rateLimited(until: retry)
                }
                try latest.check(repository)
                latest.repository = repository
                latest.disconnected = false
                latest.paused = false
                latest.connectionRevision = UUID()
                try files.put(latest, CloudPaths.binding)
            }
        } catch {
            try retainRestriction(error, for: binding)
            throw error
        }
    }

    private func enqueue(_ binding: CloudBinding, expectedHead: String, action: CloudIntent.Action) throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try journal.locked {
            try Task.checkCancellation()
            guard let latest = try files.binding(), latest.key == binding.key, latest.id == binding.id,
                latest.credentialContext == context, latest.options == binding.options,
                latest.connectionRevision == binding.connectionRevision, !latest.paused, !latest.disconnected,
                let checkpoint = try files.checkpoint(latest), checkpoint.commit == expectedHead,
                try files.batch(latest) == nil, try files.intent(latest) == nil
            else { throw SyncIssue.stalePreview }
            guard checkpoint.conflicts.isEmpty else { throw SyncIssue.unresolved }
            if case .restore = action, try !files.mutations(latest).isEmpty { throw SyncIssue.stalePreview }
            guard latest.repository.canWrite else { throw SyncIssue.readOnly }
            let operation = CloudIntent(id: UUID(), key: binding.key, expectedHead: expectedHead, operation: action)
            try files.put(operation, CloudPaths.importIntent)
        }
    }

    public func cancelPendingChoice() throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        let binding = try active(allowedPaused: true, honorRateLimit: false)
        try journal.locked {
            guard try files.batch(binding) == nil else { throw SyncIssue.busy }
            try files.remove(CloudPaths.importIntent)
        }
    }

    public func claim(_ selected: [String: VaultBlob], expectedHead: String? = nil) async throws -> CloudSummary {
        let binding = try active()
        guard let head = binding.confirmedCommit, !selected.isEmpty else { throw SyncIssue.reviewRequired }
        guard expectedHead == nil || expectedHead == head else { throw SyncIssue.stalePreview }
        guard binding.repository.canWrite else { throw SyncIssue.readOnly }
        try await validateInboxSelection(selected, binding: binding)
        try enqueue(binding, expectedHead: head, action: .claim(selected))
        return try await synchronize()
    }

    public func promote(
        _ claim: VaultIntake, to destination: VaultDestination,
        names: [String: String] = [:]
    ) async throws -> CloudSummary {
        let binding = try active()
        guard claim.vaultId == binding.key.vaultID, claim.status == "claimed",
            let head = binding.confirmedCommit
        else { throw SyncIssue.invalidReceipt }
        try enqueue(binding, expectedHead: head, action: .promote(claim, destination, names))
        return try await synchronize()
    }

    /// Use the same privacy and retry gates for optional history and
    /// comparison requests as for scheduled synchronization. A preview is
    /// no longer current if the binding changed while its bytes arrived.
    func readBound<T: Sendable>(
        _ purpose: DownloadPurpose, matching expected: CloudBinding? = nil,
        _ operation: (CloudBinding, CloudReader) async throws -> T
    ) async throws -> T {
        let binding = try active(expected)
        do {
            return try await DownloadPurpose.$current.withValue(purpose) {
                try await AcceleratedDownload.$scope.withValue(binding.id) {
                    let fresh = try await verified(binding.repository)
                    try binding.check(fresh)
                    let value = try await operation(binding, reader(binding, repo: fresh))
                    let now = try active(binding)
                    guard now.confirmedCommit == binding.confirmedCommit else { throw SyncIssue.stalePreview }
                    return value
                }
            }
        } catch {
            try retainRestriction(error, for: binding)
            throw error
        }
    }

    public func history(page: Int = 1) async throws -> [CloudCommit] {
        try await readBound(.history) { binding, loader in
            try await transport.history(loader.repository, branch: binding.key.branch, page: page)
        }
    }

    public func previewHistory(_ commit: String) async throws -> CloudHistoryItem {
        try await readBound(.history) { binding, loader in
            try await versionList(commit, binding: binding, loader: loader)
        }
    }

    private func versionList(_ commit: String, binding: CloudBinding, loader: CloudReader) async throws
        -> CloudHistoryItem
    {
        let repository = loader.repository
        guard let checkpoint = try files.checkpoint(binding),
            try await transport.isAncestor(repository, ancestor: commit, descendant: checkpoint.commit)
        else {
            throw SyncIssue.untrustedHistory
        }
        let past = try await loader.read(.init(oid: commit), binding: binding)
        let current = try loader.objects.snapshot(checkpoint.confirmed)
        let index = try loader.format.validate(current)
        var result = [CloudVersion]()
        var changedParents = Set<UUID>()
        for id in Set(index.entities.keys).union(past.index.entities.keys)
        where index.entities[id] != past.index.entities[id] {
            for map in [index.entities, past.index.entities] {
                var ancestor = map[id]?.parentId
                while let parent = ancestor {
                    changedParents.insert(parent)
                    ancestor = map[parent]?.parentId
                }
            }
        }
        func add(_ id: UUID, kind: String, category: String?, path: String, old: VaultBlob, live: String?) throws {
            let new = live.flatMap { current.files[$0] }
            // Detailed bodies are read on selection. History rows never
            // preload every Markdown document into view state.
            result.append(
                .init(
                    id: id, kind: kind, path: path, category: category,
                    changed: new != old || path != live || (category == nil && changedParents.contains(id)),
                    current: live, historical: path))
        }
        for item in past.index.entities.values where item.kind != "block" {
            try add(
                item.id, kind: item.kind, category: nil, path: item.path, old: item.blob,
                live: index.entities[item.id]?.path)
        }
        for (path, owner) in past.index.statePaths {
            guard let scope = past.index.stateSubjects[path]?.scope, let blob = past.snapshot.files[path],
                (scope == "entries" && binding.personal.progress) || (scope == "boards" && binding.personal.boards)
                    || (scope == "time-overrides" && binding.personal.times)
            else { continue }
            try add(
                owner, kind: scope, category: scope, path: path, old: blob,
                live: current.files[path] == nil ? nil : path)
        }
        return .init(
            commit: commit, expectedHead: checkpoint.commit,
            versions: result.sorted { $0.changed == $1.changed ? $0.path < $1.path : $0.changed })
    }

    public func compareHistory(_ item: CloudHistoryItem, version: CloudVersion, includePersonal: Bool = false)
        async throws -> CloudComparison
    {
        try await readBound(.history) { binding, loader in
            try await historicalChanges(
                item, version: version, includePersonal: includePersonal, binding: binding, loader: loader)
        }
    }

    private func historicalChanges(
        _ item: CloudHistoryItem, version: CloudVersion, includePersonal: Bool,
        binding: CloudBinding, loader: CloudReader
    ) async throws -> CloudComparison {
        guard let checkpoint = try files.checkpoint(binding), checkpoint.commit == item.expectedHead,
            item.versions.contains(where: { $0.key == version.key && $0.path == version.path })
        else {
            throw SyncIssue.stalePreview
        }
        let past = try await loader.read(.init(oid: item.commit), binding: binding)
        let now = try loader.objects.snapshot(checkpoint.confirmed)
        let selected = try loader.format.restore(
            snapshot: now, historical: past.snapshot, entityID: version.id,
            baseCommit: checkpoint.commit, includePersonal: includePersonal, privateCategory: version.category,
            personalScope: binding.personal)
        let changes = try delta(remote: now, candidate: selected, objects: loader.objects)
        let list = changes.map { ($0.oid == nil ? "移除  " : "恢复  ") + $0.path }.joined(separator: "\n")
        let current = try version.current.flatMap { path in
            try now.files[path].map { try loader.objects.describe($0, path: path) }
        }
        let historical = try past.snapshot.files[version.path].map {
            try loader.objects.describe($0, path: version.path)
        }
        return .init(base: list, local: current ?? "当前已不存在", remote: historical ?? "无历史内容")
    }

    public func restore(_ item: CloudHistoryItem, version: CloudVersion, includePersonal: Bool = false) async throws
        -> CloudSummary
    {
        let binding = try active()
        guard item.versions.contains(where: { $0.key == version.key && $0.path == version.path }),
            !includePersonal || binding.canSharePersonal
        else { throw SyncIssue.stalePreview }
        try enqueue(
            binding, expectedHead: item.expectedHead,
            action: .restore(
                commit: item.commit, entity: version.id,
                includePersonal: includePersonal, category: version.category))
        return try await synchronize()
    }
}
