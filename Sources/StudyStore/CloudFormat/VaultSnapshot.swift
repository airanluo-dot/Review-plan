import Foundation
import StudyCore

/// Git objects and LFS objects never share an identifier space. A snapshot
/// holds only Git references, including the small blob spelling an LFS pointer.
public struct VaultBlob: Codable, Hashable, Sendable {
    public let oid: String
    public let size: Int64

    public init(oid: String, size: Int64) {
        self.oid = oid
        self.size = size
    }
}

/// A disk-backed, content-addressed store. An unavailable original is legal
/// until it is needed. Text, protocol records and pointers must be readable.
public protocol VaultObjects: Sendable {
    func read(_ blob: VaultBlob) throws -> Data
    func store(_ data: Data) throws -> VaultBlob
}

public struct VaultSnapshot: Codable, Equatable, Sendable {
    public var files: [String: VaultBlob]
    /// A local synthetic base for a disputed first connection still needs a
    /// parseable manifest to describe its roots. It has no common metadata.
    /// Never serialized into a remote file or used as an upload condition.
    var unbasedManifest: Bool?

    public init(files: [String: VaultBlob] = [:]) { self.files = files }

    public func manifest(using objects: any VaultObjects) throws -> VaultManifest {
        guard let ref = files[VaultManifest.path] else {
            throw ContentError(VaultManifest.path, "没有找到资料库说明文件，不能按空库处理。")
        }
        return try VaultManifest.decode(objects.readChecked(ref, limit: Int64(ContentPath.maxText)))
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.unbasedManifest == rhs.unbasedManifest, lhs.files.count == rhs.files.count else { return false }
        return lhs.files.allSatisfy { path, ref in
            guard let key = rhs.files.index(forKey: path) else { return false }
            return path.utf8.elementsEqual(rhs.files[key].key.utf8) && rhs.files[key].value == ref
        }
    }
}

extension VaultObjects {
    func readChecked(_ blob: VaultBlob, limit: Int64) throws -> Data {
        try Task.checkCancellation()
        guard blob.size >= 0, blob.size <= limit, VaultWire.gitOID(blob.oid) else {
            throw ContentError("资料库", "对象格式或长度超出当前读取限制。")
        }
        let data = try read(blob)
        guard data.count == blob.size, GitBlobHash.oid(data) == blob.oid else {
            throw ContentError("资料库", "对象字节与固定版本不一致，已保留上次可用内容。")
        }
        return data
    }
}

/// Product limits, not claims about an account's GitHub plan.
public struct VaultBudget: Sendable, Codable, Equatable {
    public var maxFiles = 100_000
    public var maxEntities = 500_000
    public var maxReferences = 1_000_000
    public var maxGitBytes: Int64 = 1 << 30
    public var maxParsedBytes: Int64 = 1 << 30
    public var maxBlobBytes: Int64 = 100 << 20
    public var maxTextBytes: Int64 = Int64(ContentPath.maxText)
    public var maxBoardBytes: Int64 = 32 << 20
    public var maxLFSObjectBytes: Int64 = 2 << 30
    public var maxLFSBytes: Int64 = 1 << 40
    public var gitAttachmentThreshold: Int64 = 16 << 20

    public init() {}
}

public struct VaultEntity: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    /// course, unit, lesson, module, block or attachment.
    public let kind: String
    public let parentId: UUID?
    /// A repository-relative Git path. Blocks share their module's blob.
    public let path: String
    public let blob: VaultBlob
}

public struct VaultIndex: Sendable {
    public let manifest: VaultManifest
    public internal(set) var entities = [UUID: VaultEntity]()
    public internal(set) var attachments = [UUID: VaultAttachment]()
    public internal(set) var registries = [UUID: VaultRegistry]()
    public internal(set) var claims = [UUID: VaultIntake]()
    public internal(set) var receipts = [UUID: VaultIntake]()
    public internal(set) var tombstones = [UUID: VaultTombstone]()
    public internal(set) var restores = [UUID: VaultRestore]()
    /// The caller verifies ancestry before supplying these pinned trees.
    public internal(set) var historyRequirements = [String: Set<String>]()
    /// An intake's claimed record or consumed receipt must not already exist
    /// in the purported, still-unclaimed source commit.
    public internal(set) var historyExclusions = [String: Set<String>]()
    public internal(set) var gitBytes: Int64 = 0
    public internal(set) var parsedBytes: Int64 = 0
    public internal(set) var lfsBytes: Int64 = 0
    public internal(set) var fileCount = 0
    public internal(set) var rawInbox = [String: VaultBlob]()
    public internal(set) var statePaths = [String: UUID]()
    public internal(set) var registryPaths = [UUID: String]()
    public internal(set) var fileTimePaths = [UUID: String]()
    public internal(set) var referenceCount = 0
    var assetIDs = [String: UUID]()
    var stateSubjects = [String: VaultSubject]()
    var stateOwners = [String: UUID]()
    var boardIdentities = Set<UUID>()
    var eventBlobs = [UUID: VaultBlob]()
    var operationPaths = [UUID: String]()
    var operationBlobs = [UUID: VaultBlob]()
    var intakeBlobs = [UUID: VaultBlob]()
    var intakePaths = [UUID: String]()
    var openDeletes = [VaultSubject: [UUID]]()
    var subjectPaths = [VaultSubject: String]()
    var references = [UUID: Set<String>]()
}

public struct VaultFormat: Sendable {
    public let objects: any VaultObjects
    public let budget: VaultBudget

    public init(objects: any VaultObjects, budget: VaultBudget = .init()) {
        self.objects = objects
        self.budget = budget
    }
}

public enum VaultChoice: String, Codable, Sendable, CaseIterable {
    case local, remote, both
}

public enum VaultVersionSide: String, Codable, Sendable, CaseIterable {
    case base, local, remote
}

public struct VaultConflictOriginal: Codable, Sendable, Equatable {
    public let lessonID: UUID
    public let path: String
    public let blob: VaultBlob
    public let asset: VaultAttachment
}

public struct VaultConflict: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let groupID: String
    /// All dependent paths in the three snapshots, including operations.
    public let paths: [String]
    public let reason: String
    public let basePath: String?
    public let localPath: String?
    public let remotePath: String?
    public let base: VaultBlob?
    public let local: VaultBlob?
    public let remote: VaultBlob?
    /// Complete versioned asset references make retained conflicts readable
    /// even after a later snapshot has changed the registry or filename.
    public internal(set) var originals: [String: VaultConflictOriginal]?
    public internal(set) var relatedFiles: [VaultConflictFile]?
    /// The combined operation sets would release every deletion, but neither
    /// side contains a live version. Require explicit recovery from history.
    public internal(set) var needsHistoricalVersion: Bool?
}

public struct VaultMerge: Codable, Sendable, Equatable {
    /// Unresolved dependency groups remain exactly as they appear on GitHub.
    public let candidate: VaultSnapshot
    /// The same groups remain exactly as edited on disk.
    public let working: VaultSnapshot
    public let conflicts: [VaultConflict]

    /// Keep the last common ancestor for conflicted groups only. Treating the
    /// whole published tree as their new ancestor would silently choose local
    /// on the next pass, even though the user made no decision.
    public func rebasedForConflicts(previous: VaultSnapshot?) -> VaultSnapshot {
        var result = candidate
        for conflict in conflicts {
            for path in conflict.paths {
                if path == VaultManifest.path, previous == nil || previous?.unbasedManifest == true {
                    result.unbasedManifest = true
                } else {
                    result.files[path] = previous?.files[path]
                }
            }
        }
        return result
    }
}

public enum VaultDestination: Sendable, Equatable, Codable {
    case lesson(UUID)
    case newLesson(unitId: UUID, title: String)
    case newCourse(course: String, unit: String, lesson: String)
}

public struct VaultIntakeChange: Sendable, Equatable, Codable {
    public let snapshot: VaultSnapshot
    public let intake: VaultIntake
    /// SHA-256 → source blob for ordinary Git files explicitly converted to LFS.
    public let lfsSources: [String: VaultBlob]
}
