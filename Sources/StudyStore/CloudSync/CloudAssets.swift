import Foundation
import StudyCore

public enum CloudAvailability: String, Codable, Sendable {
    case remoteOnly, downloading, available, evicted, locallyModified, uploading, failed, missing
}

public struct CloudAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { attachment.id }
    public internal(set) var lessonID: UUID
    public var path: String
    public var attachment: VaultAttachment
    public var blob: VaultBlob
    public var availability: CloudAvailability
    public var pinned = false
    public var lastAccess = Date()
    public var error: String?
    public var confirmed = false
    /// Only copies materialized by the downloader ever qualify for eviction.
    /// A user importing a local original does not consent to losing it.
    public var cacheCopy = false
    var moment: FileMoment?
    var transfer: UUID?
    var removed = false
    var conversion: String?
    /// Local-only indexing has not selected a provider storage mode yet.
    var pendingStorageChoice: Bool?
    public var size: Int64 { attachment.byteLength }
    public var isLFS: Bool { attachment.storage.kind == "lfs" }
    public var isLocal: Bool {
        [.available, .locallyModified, .uploading].contains(availability)
    }
    public var transferIsActive: Bool {
        transfer != nil || availability == .downloading || availability == .uploading
    }
    public var canEvict: Bool {
        availability == .available && confirmed && cacheCopy && !pinned && transfer == nil && conversion == nil
    }
    var key: String { Self.key(lessonID, attachment.relativePath) }
    static func key(_ lesson: UUID, _ relative: String) -> String { "asset:\(lesson)/\(relative)" }

    func validate() throws {
        try ContentPath.validate(path)
        let parts = path.split(separator: "/")
        guard parts.count >= 5, parts.dropFirst(3).joined(separator: "/") == attachment.relativePath,
            !parts.contains(where: { ContentPath.ignored(String($0)) }), size > 0, size <= DiskFile.maximum,
            GitBlobHash.valid(blob.oid), blob.size >= 0,
            blob.size <= ContentPath.maxFile || (!confirmed && availability == .locallyModified && !isLFS),
            isLFS
                || (blob.size == size
                    && (attachment.storage.gitBlobOid == nil || attachment.storage.gitBlobOid == blob.oid)),
            !isLFS || attachment.contentHash.hex == attachment.storage.lfsOid,
            moment?.isValid != false
        else { throw CloudTransportError.invalidObject }
    }
}

struct CloudAssets: Codable, Equatable, Sendable {
    var items = [UUID: CloudAsset]()

    func byKey() throws -> [String: CloudAsset] {
        var result = [String: CloudAsset]()
        for (id, asset) in items where !asset.removed {
            try asset.validate()
            guard asset.id == id, result.updateValue(asset, forKey: asset.key) == nil else {
                throw CloudTransportError.invalidObject
            }
        }
        return result
    }

    /// A missing hydrated original is ambiguous. It is never turned into
    /// a user deletion by a cache sweep or by the directory event observer.
    func virtual(in files: Files, streams: [String: DiskFile], bound: Bool) throws -> [String: CloudAsset] {
        // An old online-only registry can outlive the binding (e.g. a
        // recovered profile). Its links remain readable and complete exports
        // still need the original. Never invent remote status for a missing
        // file that the local-only index last saw on disk.
        guard !items.isEmpty, bound || items.values.contains(where: { !$0.removed && !$0.isLocal }) else {
            return [:]
        }
        let folders = try Self.lessons(in: files)
        var result = [String: CloudAsset]()
        for var asset in items.values where !asset.removed && (bound || !asset.isLocal) {
            guard let folder = folders[asset.lessonID] else { continue }
            let path = folder + "/" + asset.attachment.relativePath
            guard files[path] == nil, streams[path] == nil else { continue }
            asset.path = path
            try asset.validate()
            if asset.isLocal || !bound { asset.availability = .missing }
            guard result.updateValue(asset, forKey: path) == nil else { throw CloudTransportError.invalidObject }
        }
        return result
    }

    static func lessons(in files: Files) throws -> [UUID: String] {
        var result = [UUID: String]()
        for (path, data) in files where path.hasSuffix("/review.json") && path.split(separator: "/").count == 4 {
            let id = try Header.read(data, at: path).id
            guard result.updateValue((path as NSString).deletingLastPathComponent, forKey: id) == nil else {
                throw ContentError(path, "课次身份重复")
            }
        }
        return result
    }
}

extension CloudFiles {
    func assets() throws -> CloudAssets {
        try get(CloudAssets.self, CloudPaths.assets) ?? CloudAssets()
    }
}

extension Tree {
    var logicalPaths: Set<String> { Set(virtual.keys).union(streams.keys) }

    /// Includes the version for an online-only original, without touching a
    /// non-existent file or handing an empty placeholder to the decoder.
    func origin(_ path: String) -> String? {
        if let file = streams[path] { return file.sha256 }
        if let record = virtual[path] { return record.attachment.contentHash.hex }
        return files[path].map(Digest.of)
    }
}

extension WorkingCopy {
    /// Files larger than the in-memory attachment threshold follow their
    /// lesson by UUID during a rename, including an ancestor rename.
    mutating func rehomeOriginals(_ current: Snapshot) throws {
        guard !streams.isEmpty else { return }
        let folders = try CloudAssets.lessons(in: files)
        let old = Dictionary(uniqueKeysWithValues: current.catalog.lessons.map { ($0.path, $0.id) })
        for (path, file) in streams {
            let prefix = path.split(separator: "/").prefix(3).joined(separator: "/")
            guard let lesson = old[prefix], let proposed = folders[lesson], prefix != proposed else { continue }
            let target = proposed + path.dropFirst(prefix.count)
            guard streams[target] == nil, files[target] == nil else { throw ContentError(target, "附件目标名称已占用") }
            streams[target] = file
            streams[path] = nil
        }
    }
}
