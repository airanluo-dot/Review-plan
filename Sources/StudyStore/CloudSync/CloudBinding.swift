import Foundation
import StudyCore

/// Tokens and security-scoped bookmarks are deliberately not representable here.
public struct CloudKey: Codable, Equatable, Hashable, Sendable {
    public let host: String
    public let userID: Int64
    public let repositoryID: Int64
    public let vaultID: UUID
    public let branch: String

    public static func == (a: Self, b: Self) -> Bool {
        a.host == b.host && a.userID == b.userID && a.repositoryID == b.repositoryID && a.vaultID == b.vaultID
            && a.branch.utf8.elementsEqual(b.branch.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(host)
        hasher.combine(userID)
        hasher.combine(repositoryID)
        hasher.combine(vaultID)
        hasher.combine(Data(branch.utf8))
    }

    init(repository: GitHubVaultRepository, vaultID: UUID, branch: String) {
        host = "github.com"
        userID = repository.userID
        repositoryID = repository.id
        self.vaultID = vaultID
        self.branch = branch
    }
}

public struct PersonalScope: Equatable, Codable, Sendable {
    public var progress: Bool
    public var boards: Bool
    public var times: Bool
    public var reading: Bool

    public init(progress: Bool = true, boards: Bool = true, times: Bool = true, reading: Bool = false) {
        self.progress = progress
        self.boards = boards
        self.times = times
        self.reading = reading
    }

    public static let none = PersonalScope(progress: false, boards: false, times: false)
}

public struct SyncOptions: Equatable, Codable, Sendable {
    public var automatic: Bool
    public var events: Bool
    public var personal: PersonalScope
    public var keepOffline: Bool
    public var cacheLimit: Int64
    public var transferLimit: Int64
    public var gitThreshold: Int64
    public var lfsObjectLimit: Int64

    public init(
        automatic: Bool = false, events: Bool = true, personal: PersonalScope = .init(), keepOffline: Bool = false,
        cacheLimit: Int64 = 4 << 30, transferLimit: Int64 = 2 << 30, gitThreshold: Int64 = 16 << 20,
        lfsObjectLimit: Int64 = 2 << 30
    ) {
        self.automatic = automatic
        self.events = events
        self.personal = personal
        self.keepOffline = keepOffline
        self.cacheLimit = cacheLimit
        self.transferLimit = transferLimit
        self.gitThreshold = gitThreshold
        self.lfsObjectLimit = lfsObjectLimit
    }

    func validated() throws -> Self {
        guard (1...100 << 20).contains(gitThreshold), (1...5 << 30).contains(lfsObjectLimit),
            (0...1 << 45).contains(cacheLimit), (0...1 << 45).contains(transferLimit)
        else { throw CloudTransportError.capacity }
        return self
    }

    var budget: VaultBudget {
        var budget = VaultBudget()
        budget.gitAttachmentThreshold = gitThreshold
        budget.maxLFSObjectBytes = lfsObjectLimit
        return budget
    }
}

public struct CloudBinding: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let key: CloudKey
    public let credentialContext: String
    public internal(set) var repository: GitHubVaultRepository
    public internal(set) var manifest: VaultManifest
    public internal(set) var options: SyncOptions
    /// A second Pause, even while already paused, cancels an in-flight
    /// reconnect. Unlike the outbox sequence, a normal edit never changes it.
    var connectionRevision: UUID? = UUID()
    public internal(set) var paused = false
    public internal(set) var disconnected = false
    /// Proof of the explicitly reviewed initial tree. It does not advance
    /// confirmedCommit or authorize writes and expires on the first apply.
    var reviewedRemote: VerifiedHistory?
    public internal(set) var confirmedCommit: String?
    public internal(set) var lastSync: Date?
    public internal(set) var retryAfter: Date?
    public internal(set) var sequence: UInt64 = 0
    public let deviceID: UUID
    public let migrationID: UUID
    public var personalAccess: CloudPersonalAccess { .init(repository: repository, manifest: manifest) }
    public var canSharePersonal: Bool { personalAccess == .available }
    public var personal: PersonalScope { personalAccess.scope(options.personal) }

    init(
        id: UUID = UUID(), repository: GitHubVaultRepository, manifest: VaultManifest,
        branch: String, options: SyncOptions, context: String, deviceID: UUID = UUID()
    ) throws {
        guard repository.id > 0, repository.userID > 0, !repository.nodeID.isEmpty,
            repository.installationID > 0, !context.isEmpty, !branch.isEmpty,
            ["private", "public"].contains(repository.visibility)
        else { throw CloudTransportError.identityChanged }
        guard repository.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
        self.id = id
        self.key = CloudKey(repository: repository, vaultID: manifest.vaultId, branch: branch)
        self.credentialContext = context
        self.repository = repository
        self.manifest = manifest
        self.options = try options.validated()
        self.deviceID = deviceID
        self.migrationID = UUID()
        if !canSharePersonal { self.options.personal = .none }
    }

    func check(_ current: GitHubVaultRepository, forWriting: Bool = false) throws {
        guard key.host == "github.com", key.vaultID == manifest.vaultId, current.id == key.repositoryID,
            current.userID == key.userID, current.nodeID == repository.nodeID,
            current.installationID == repository.installationID
        else { throw CloudTransportError.identityChanged }
        guard current.visibility == repository.visibility else { throw CloudTransportError.visibilityChanged }
        guard current.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
        if forWriting && !current.canWrite { throw CloudTransportError.forbidden }
    }

    func check(_ current: VaultManifest) throws {
        guard current.vaultId == key.vaultID,
            current.roots.map({ Data($0.utf8) }) == manifest.roots.map({ Data($0.utf8) })
        else {
            throw ContentError("资料库", "身份或目录布局已更换。请预览后重新连接，旧队列已保留。")
        }
        guard current.personalStatePolicy == manifest.personalStatePolicy,
            current.assetMode == manifest.assetMode
        else { throw ContentError("资料库", "云端同步策略已变化，请重新检查同步范围。") }
    }
}

public enum CloudPhase: Equatable, Sendable {
    case local, pending, checking, downloading, uploading, publishing, applying, synced, paused, disconnected
    case offline, authorization, conflict, blocked, rateLimited(Date)
}

public struct CloudProgress: Equatable, Sendable {
    public let phase: CloudPhase
    public let completed: Int
    public let total: Int?
    public init(_ phase: CloudPhase, completed: Int = 0, total: Int? = nil) {
        self.phase = phase
        self.completed = completed
        self.total = total
    }
}

public typealias CloudProgressHandler = @Sendable (CloudProgress) -> Void

public struct CloudMutation: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case save, remove, restore, privateEdit, external, migration, conversion
    }
    public struct Entry: Codable, Equatable, Sendable {
        public let path: String
        public let entities: [UUID]
        public let before: String?
        public let after: String?
        public let size: Int64
        let object: VaultBlob?
        /// Digest of a private per-field revision. This namespace is never
        /// resolved by the Git publisher or encoded into a remote snapshot.
        var privateRevision: String? = nil
    }
    public let id: UUID
    public let key: CloudKey
    public let revision: UInt64
    public let baseCommit: String?
    public let kind: Kind
    public let date: Date
    public let entries: [Entry]
    public var assetMoves: [String: String]? = nil
    var witnessedSnapshots: [VaultBlob]? = nil

    public var bytes: Int64 { entries.reduce(0) { $0 + $1.size } }
    var path: String { CloudPaths.queue + "/" + id.uuidString.lowercased() + ".json" }
}

enum CloudPaths {
    static let root = "private/Cloud/"
    static let binding = root + "binding.json"
    static let checkpoint = root + "checkpoint.json"
    static let batch = root + "batch.json"
    static let assets = root + "assets.json"
    static let queue = root + "Queue"
    static let hydration = root + "hydration.json"
    static let importIntent = root + "intake.json"
    static let decisions = root + "choices.json"
    static let preserved = root + "retained.json"
    static let target = root + "restore.json"
    static let migration = root + "location.json"
    static let provenance = root + "missing-times.json"
    static let allowed = Set([
        binding, checkpoint, batch, assets, hydration, importIntent, decisions, preserved, target, migration,
        provenance,
    ])
    static func isControl(_ path: String) -> Bool {
        if allowed.contains(path) { return true }
        guard path.hasPrefix(queue + "/"), path.hasSuffix(".json") else { return false }
        let id = String(path.dropFirst(queue.count + 1).dropLast(5))
        return UUID(uuidString: id)?.uuidString.lowercased() == id
    }

    static func relative(_ path: String) throws -> String {
        guard isControl(path) else { throw ContentError("同步", "同步记录路径无效，已停止写入") }
        return String(path.dropFirst(8))
    }
}

struct CloudFiles {
    let home: URL
    func bytes(_ path: String) throws -> Data? {
        try FileTree.value(CloudPaths.relative(path), root: home)
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String) throws -> T? {
        guard let data = try bytes(path) else { return nil }
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw ContentError("同步", "本机同步记录版本不兼容或损坏。已保留课程、原记录与待传内容。")
        }
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard data.count <= ContentPath.maxFile else { throw CloudTransportError.capacity }
        return data
    }

    func put<T: Encodable>(_ value: T, _ path: String) throws {
        try FileTree.write(Self.encode(value), path: CloudPaths.relative(path), root: home)
    }

    func remove(_ path: String) throws {
        try FileTree.write(nil, path: CloudPaths.relative(path), root: home)
    }

    func binding() throws -> CloudBinding? {
        let binding = try get(CloudBinding.self, CloudPaths.binding)
        if let binding {
            try binding.check(binding.repository)
            _ = try binding.options.validated()
        }
        return binding
    }

    func mutations(_ binding: CloudBinding) throws -> [CloudMutation] {
        let directory = home.appendingPathComponent("Cloud/Queue")
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        try FileTree.directory(directory)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var revisions = Set<UInt64>()
        return try names.filter { !$0.hasPrefix(".") }.map { name in
            let path = CloudPaths.queue + "/" + name
            guard let mutation = try get(CloudMutation.self, path), mutation.key == binding.key,
                mutation.path == path, mutation.revision <= binding.sequence,
                revisions.insert(mutation.revision).inserted
            else { throw ContentError("同步", "待传记录与这个账户或资料库不匹配，已暂停发送。") }
            return mutation
        }.sorted { $0.revision < $1.revision }
    }
}
