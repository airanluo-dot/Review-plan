import Foundation
import StudyCore

/// A local receipt for exact remote versions that carried no original time.
/// It never substitutes a download, commit or epoch timestamp. The first
/// real authored change has a distinct version and its own file timestamp.
struct TimeProvenance: Codable, Equatable, Sendable {
    var unknown = [String: String]()

    func data() throws -> Data? { try unknown.isEmpty ? nil : CloudFiles.encode(self) }

    func unresolved(_ catalog: Catalog, tree: Tree, revisions: [String: String]) throws -> Set<String> {
        var result = Set<String>()
        for (identity, digest) in unknown {
            try Task.checkCancellation()
            guard let path = catalog.filesByIdentity[identity] else { continue }
            if identity.hasPrefix("module:") {
                guard GitBlobHash.valid(digest), let bytes = tree.files[path] else { throw SyncIssue.changed }
                if (tree.pagedVersions[path]?.oid ?? GitBlobHash.oid(bytes)) == digest { result.insert(path) }
            } else if identity.hasPrefix("asset:") {
                guard GitBlobHash.valid(digest, length: 64) else { throw SyncIssue.changed }
                if revisions[path] == digest { result.insert(path) }
            } else {
                throw SyncIssue.changed
            }
        }
        return result
    }

    static func forBackup(tree: Tree, snapshot: Snapshot) throws -> Self {
        guard !tree.unknownOriginalTimes.isEmpty else { return .init() }
        var copy = Self()
        for (identity, path) in snapshot.catalog.filesByIdentity where tree.unknownOriginalTimes.contains(path) {
            if identity.hasPrefix("module:"), let bytes = tree.files[path] {
                copy.unknown[identity] = tree.pagedVersions[path]?.oid ?? GitBlobHash.oid(bytes)
            } else if let version = snapshot.assetRevisions[path] {
                copy.unknown[identity] = version
            } else {
                throw SyncIssue.changed
            }
        }
        return copy
    }
}

extension CloudFiles {
    func provenance() throws -> TimeProvenance {
        try get(TimeProvenance.self, CloudPaths.provenance) ?? .init()
    }
}

extension Library {
    /// A date can be assigned even to an unhydrated attachment. Restrict a
    /// previously undated choice to the exact library generation displayed.
    public func assignMissingTime(path: String, generation: UUID, to date: Date) throws -> Snapshot {
        guard EventClock.valid(date) else { throw ContentError(path, "日期超出支持范围") }
        return try mutate("补充资料时间", privateOnly: true) { current, copy in
            guard current.generation == generation, current.undated.contains(path), current.fileTimes[path] == nil,
                let key = current.catalog.filesByIdentity.first(where: { $0.value.utf8.elementsEqual(path.utf8) })?
                    .key,
                let part = key.split(separator: "/").first?.split(separator: ":").last,
                let id = UUID(uuidString: String(part)), let role = current.catalog.roles[id]
            else {
                throw ContentError(path, "资料或时间已有变化。请重新选择。")
            }
            try copy.personal.observe(id, as: role)
            if copy.personal.eventTimes == nil { copy.personal.eventTimes = [:] }
            copy.personal.eventTimes?[key] = date
        }
    }
}

extension WorkingCopy {
    /// Keep unknown provenance across metadata-only changes, including typed
    /// link updates. A true content edit intentionally has no preserved time.
    mutating func retainTimeProvenance(
        from current: Snapshot, in updated: Catalog, tree: Tree, files cloud: CloudFiles
    ) throws {
        guard
            !tree.unknownOriginalTimes.isEmpty || !incomingWithoutTimes.isEmpty
                || extraAfter[CloudPaths.assets] != nil,
            extraBefore[CloudPaths.provenance] == nil, extraAfter[CloudPaths.provenance] == nil
        else { return }
        let old = try cloud.provenance()
        guard !old.unknown.isEmpty || !incomingWithoutTimes.isEmpty else { return }
        let decoder = JSONDecoder()
        let previous = try extraBefore[CloudPaths.assets].map {
            try decoder.decode(CloudAssets.self, from: $0).byKey()
        }
        let proposed = try extraAfter[CloudPaths.assets].map {
            try decoder.decode(CloudAssets.self, from: $0).byKey()
        }
        // Rebuild from live receipts. A removed path or changed version must
        // never mark a later, even byte-identical, replacement as undated.
        var value = TimeProvenance()
        for (key, path) in current.catalog.filesByIdentity where tree.unknownOriginalTimes.contains(path) {
            let nextKey = assetMoves[key] ?? key
            guard let next = updated.filesByIdentity[nextKey], let digest = old.unknown[key] else { continue }
            if key.hasPrefix("asset:") {
                if let prior = previous?[key], proposed?[nextKey]?.id != prior.id { continue }
                let version =
                    streams[next]?.sha256 ?? files[next].map(Digest.of)
                    ?? proposed?[nextKey]?.attachment.contentHash.hex
                    ?? tree.virtual[path]?.attachment.contentHash.hex
                if version == digest { value.unknown[nextKey] = digest }
            } else if key.hasPrefix("module:"), let data = files[next] {
                if tree.files[path] == data {
                    value.unknown[nextKey] = digest
                } else if let instant = times["content/" + next], instant == tree.stamps[path]?.moment {
                    value.unknown[nextKey] = GitBlobHash.oid(data)
                }
            }
        }
        for key in incomingWithoutTimes {
            guard let path = updated.filesByIdentity[key] else { continue }
            if key.hasPrefix("module:"), let data = files[path] {
                value.unknown[key] = GitBlobHash.oid(data)
            } else if key.hasPrefix("asset:") {
                value.unknown[key] = streams[path]?.sha256 ?? files[path].map(Digest.of)
            }
        }
        if old != value {
            extraBefore[CloudPaths.provenance] = try cloud.bytes(CloudPaths.provenance)
            extraAfter[CloudPaths.provenance] = try value.data()
        }
    }
}
