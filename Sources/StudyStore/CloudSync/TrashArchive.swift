import Foundation
import StudyCore

public enum TrashKind: String, Sendable, Codable {
    case course, unit, lesson, module, attachment

    public var title: String {
        switch self {
        case .course: "课程"
        case .unit: "单元"
        case .lesson: "课次"
        case .module: "模块"
        case .attachment: "附件"
        }
    }

    var level: Int {
        switch self {
        case .course: 1
        case .unit: 2
        case .lesson, .module, .attachment: 3
        }
    }
}

/// The same private "trash/<id>" inventory backs all recoverable file types.
/// No credential, security-scoped bookmark, local absolute path, or network
/// address is serialized here. Old lesson entries have no archive extension.
struct TrashArchive: Codable, Equatable, Sendable {
    var version: Int = 1
    let kind: TrashKind
    let parent: UUID?
    let subject: UUID
    var file: String?
    var originals = [ArchivedOriginal]()
    var links = [ArchivedLink]()
    var remote: ArchivedVersion?
    var undated: [String]?
    /// Nil denotes a pre-identity module archive, not an empty dependency list.
    var dependencies: [ArchivedDependency]?
}

struct ArchivedDependency: Codable, Equatable, Sendable {
    let id: UUID
    let relativePath: String
}

struct ArchivedOriginal: Codable, Equatable, Sendable {
    let path: String
    let lesson: UUID
    let item: VaultAttachment
    let blob: VaultBlob
    let time: FileMoment?
    let pendingStorageChoice: Bool?

    init(_ original: CloudAsset) {
        path = original.path
        lesson = original.lessonID
        item = original.attachment
        blob = original.blob
        time = original.moment
        pendingStorageChoice = original.pendingStorageChoice
    }

    /// Check original bytes, not just a separately supplied digest field.
    /// A large file keeps its streamed representation for both Git and LFS.
    func verify(data: Data?, stream: DiskFile?) throws {
        let invalid = ContentError(path, "附件编号、长度、版本或原件内容不符，已停止恢复。")
        try asset(at: path, online: false).validate()
        guard (data == nil) != (stream == nil), let digest = stream?.sha256 ?? data.map(Digest.of),
            digest == item.contentHash.hex, (stream?.size ?? Int64(data?.count ?? 0)) == item.byteLength
        else { throw invalid }
        if let data, data.count < 1024, data.starts(with: "version https://git-lfs.github.com/spec/".utf8) {
            throw CloudTransportError.invalidPointer
        }
        let expected: VaultBlob
        if item.storage.kind == "lfs" {
            let pointer = try LFSPointer(oid: digest, size: item.byteLength).data
            expected = .init(oid: GitBlobHash.oid(pointer), size: Int64(pointer.count))
        } else if let stream {
            expected = .init(oid: try GitBlobHash.oid(file: stream.url), size: stream.size)
        } else if let data {
            expected = .init(oid: GitBlobHash.oid(data), size: Int64(data.count))
        } else {
            throw invalid
        }
        guard blob == expected else { throw invalid }
    }

    func asset(at newPath: String, online: Bool) -> CloudAsset {
        CloudAsset(
            lessonID: lesson, path: newPath, attachment: item, blob: blob,
            availability: online ? .remoteOnly : .locallyModified, confirmed: online, moment: time,
            pendingStorageChoice: pendingStorageChoice)
    }
}

struct ArchivedLink: Codable, Equatable, Sendable {
    let module: UUID
    let path: String
    let cleaned: String
}

struct ArchivedVersion: Codable, Equatable, Sendable {
    let namespace: UUID
    let commit: String
}

extension TrashEntry {
    public var kind: TrashKind { archive?.kind ?? .lesson }
    public var subject: UUID { archive?.subject ?? lesson }
    public var originalPath: String { archive?.file ?? directory }
    public var needsOriginal: Bool { archive?.remote != nil }
    public var hasReferences: Bool { !(archive?.links.isEmpty ?? true) }

    func validateArchive() throws {
        let invalid = ContentError("回收站", "恢复信息不完整或版本不支持。已保留原件。")
        try ContentPath.validate(directory)
        guard directory.split(separator: "/").count == kind.level else { throw invalid }
        for (path, hash) in files {
            try ContentPath.validate(path)
            guard path.hasPrefix(directory + "/"),
                !path.split(separator: "/").contains(where: {
                    ContentPath.ignored(String($0))
                }), archive == nil || GitBlobHash.valid(hash, length: 64)
            else { throw invalid }
        }
        guard let archive else { return }
        guard archive.version == 1, !title.isEmpty, archive.kind == .module || archive.dependencies == nil else {
            throw invalid
        }
        switch kind {
        case .course, .unit, .lesson:
            guard archive.file == nil, archive.links.isEmpty, subject == lesson,
                (kind == .course) == (archive.parent == nil), files[directory + "/review.json"] != nil
            else { throw invalid }
        case .module:
            guard let path = archive.file, (path as NSString).deletingLastPathComponent == directory,
                path.lowercased().hasSuffix(".md"), archive.parent == lesson, files.count == 1,
                files[path] != nil, archive.links.isEmpty, archive.originals.isEmpty
            else { throw invalid }
            var seen = Set<UUID>(), names = Set<String>()
            for dependency in archive.dependencies ?? [] {
                try ContentPath.validate(dependency.relativePath)
                guard dependency.relativePath.hasPrefix("附件/"), dependency.id != subject, dependency.id != lesson,
                    seen.insert(dependency.id).inserted,
                    names.insert(ContentPath.key(dependency.relativePath)).inserted,
                    ContentPath.attachmentTypes.contains(
                        (dependency.relativePath as NSString).pathExtension.lowercased())
                else { throw invalid }
            }
        case .attachment:
            guard let path = archive.file, path.hasPrefix(directory + "/附件/"), archive.parent == lesson,
                archive.originals.count == 1, let item = archive.originals.first,
                item.lesson == lesson, item.path == path, item.item.id == subject,
                (files[path] == nil) == (archive.remote != nil)
            else { throw invalid }
            var names = Set<String>(), modules = Set<UUID>()
            for link in archive.links {
                guard (link.path as NSString).deletingLastPathComponent == directory,
                    (link.path as NSString).pathExtension.lowercased() == "md",
                    files[link.path] != nil, names.insert(link.path).inserted, modules.insert(link.module).inserted,
                    GitBlobHash.valid(link.cleaned, length: 64)
                else { throw invalid }
            }
            guard files.count == names.count + (archive.remote == nil ? 1 : 0) else { throw invalid }
        }
        if let remote = archive.remote {
            guard kind == .attachment, GitBlobHash.valid(remote.commit) else { throw invalid }
        }
        var paths = Set<String>(), assets = Set<UUID>()
        for original in archive.originals {
            let path = original.path
            try original.asset(at: path, online: archive.remote != nil).validate()
            guard path.hasPrefix(directory + "/"), paths.insert(ContentPath.key(path)).inserted,
                assets.insert(original.item.id).inserted,
                files[path] == original.item.contentHash.hex || (path == archive.file && archive.remote != nil)
            else { throw invalid }
        }
    }

    func privatePath(_ path: String) -> String { "private/trash/\(id)/" + path }
}

extension Personal {
    public var pendingTrashDownloads: [TrashEntry] { trash.filter(\.needsOriginal) }
}
