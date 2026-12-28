import Foundation
import StudyCore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// Kept across suspension of network calls. This is deliberately independent
/// of write.lock: an editor can commit L2 while a publisher is awaiting C.
final class CloudLease: @unchecked Sendable {
    let descriptor: Int32
    init(_ home: URL, name: String = "sync") throws {
        try FileTree.ensure(home)
        let path = try FileTree.target("Cloud/\(name).lock", root: home, create: true)
        let fd = open(path.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CloudTransportError.disk }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw SyncIssue.busy
        }
        descriptor = fd
    }
    deinit {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }
}

public enum SyncIssue: Error, LocalizedError, Equatable {
    case busy, paused, unbound, changed, reviewRequired, stalePreview, historyRewritten, unresolved, protected
    case missing(String), waitingForDownload([String]), transferBudget(Int64), originalLimit(Int64), noManifest,
        notInitialized
    case readOnly, incompleteMigration, invalidReceipt, untrustedHistory, tooManyUpdates
    case lfsAccessDenied(uploading: Bool)

    public var errorDescription: String? {
        switch self {
        case .busy: return "此资料库正在另一项操作中。完成后可以重试。"
        case .paused: return "同步已暂停，待上传内容仍保留在本机。"
        case .unbound: return "请先选择并连接 GitHub 资料库。"
        case .changed: return "资料或绑定已经变化，待上传内容已保留，请重新检查。"
        case .reviewRequired: return "请预览并确认首次合并的范围。"
        case .stalePreview: return "预览后资料有变化，请刷新预览再确认。"
        case .historyRewritten: return "远端分支历史已改变。已停止写入，请先检查历史并重新预览基线。"
        case .unresolved: return "请先处理相关冲突，再进行这项操作。"
        case .protected: return "附件仍在使用、离线固定或有未确认的修改。原件已保留。"
        case .missing(let path): return "\(path) 在本机消失或被外部移动，未据此删除云端版本。请找回原件或明确选择处理方式。"
        case .waitingForDownload(let paths):
            return "请先下载 \(paths.count) 份原件后继续。包括\(paths.prefix(3).joined(separator: "、"))。"
        case .lfsAccessDenied(let uploading):
            let action = uploading ? "上传" : "下载"
            return "仓库权限已核对，但 Git LFS 拒绝\(action)原件。请检查 LFS 访问权限和组织策略，再重试。普通文档仍可同步。"
        case .originalLimit(let count):
            return
                "这份原件有 \(ByteCountFormatter.string(fromByteCount: count, countStyle: .file))，超过本机的单个 LFS 原件上限。请在“附件与空间”核对限制。"
        case .transferBudget(let count):
            return
                "预计传输 \(ByteCountFormatter.string(fromByteCount: count, countStyle: .file))，已超过本机设置的限额。请核对用量后调整设置。"
        case .noManifest: return "没有 ReviewPlan 资料库说明文件。普通课程仓库仍可通过只读来源导入。"
        case .notInitialized: return "仓库已创建，尚未完成初始化。请核对授权范围后继续。"
        case .readOnly: return "这个仓库只允许读取。本机修改已保留，请检查 GitHub 读写权限。"
        case .incompleteMigration: return "资料库位置已更换。请从资料库列表重新打开，避免写入旧位置。"
        case .invalidReceipt: return "收件箱文件或回执已经变化，已停止本次整理。请刷新。"
        case .untrustedHistory: return "找不到可确认的历史版本。请重新载入当前分支。"
        case .tooManyUpdates: return "其他设备正在频繁提交修改。请稍后重试，队列已保留。"
        }
    }
}

struct CloudInboxOutline: Codable, Sendable {
    let raw: [String: VaultBlob]
    let claims: [VaultIntake]

    init(remote: VaultSnapshot, manifest: VaultManifest, objects: DiskVaultObjects) throws {
        let prefix = manifest.inboxRoot + "/"
        var files = [String: VaultBlob](), claims = [VaultIntake]()
        for (path, ref) in remote.files where path.hasPrefix(prefix) {
            let parts = path.dropFirst(prefix.count).split(separator: "/")
            if parts.count >= 2, UUID(uuidString: String(parts[0])) != nil {
                if parts[1] == "intake.json", parts.count == 2 {
                    claims.append(
                        try VaultIntake.decode(objects.readChecked(ref, limit: Int64(ContentPath.maxText))))
                    continue
                }
                if parts[1] == "original" { continue }
            }
            files[path] = ref
        }
        self.raw = files
        self.claims = claims.sorted { $0.id.uuidString < $1.id.uuidString }
    }
}

struct CloudCheckpoint: Codable, Sendable {
    let key: CloudKey
    let commit: String
    let tree: String
    var etag: String?
    /// Complete confirmed snapshot, plus a per-conflict common base and the
    /// expected projection. These handles name immutable verified JSON blobs.
    let confirmed: VaultBlob
    var base: VaultBlob
    var working: VaultBlob
    let conflicts: [VaultConflict]
    let migrationCompleted: Bool
    // Keep the status bar out of the full tree parser on every autosave.
    // Validation and promotion still consult the pinned snapshot.
    var inbox: CloudInboxOutline?
    // A local-only seal of the exact profile at application time. Never sent
    // to Git. An older checkpoint simply takes the full projection path.
    var appliedProfile: String?
    var historyProof: VerifiedHistory?
}

struct CloudDecision: Codable, Sendable {
    let key: CloudKey
    let commit: String
    let revision: UInt64
    let choices: [String: VaultChoice]
    let conflictIDs: [String]
}

struct PreparedObject: Codable, Sendable {
    let binding: CloudKey
    let assetID: UUID
    let assetRevision: VaultBlob
    let pointer: LFSPointer
    let observedAt: Date
    let transferAttemptID: UUID
    let evidence: LFSUploadEvidence
    let batchID: UUID
}

struct CloudBatch: Codable, Sendable {
    enum Phase: String, Codable, Sendable {
        case planned, objectsReady, treeCreated, commitCreated, submitted, published, pull
    }
    var phase: Phase
    let id: UUID
    let key: CloudKey
    let scope: PersonalScope
    let expectedHead: String
    let expectedTree: String
    let etag: String?
    let capturedRevision: UInt64
    let capturedIDs: Set<UUID>
    let local: VaultBlob
    let remote: VaultBlob
    let candidate: VaultBlob
    let working: VaultBlob
    let nextBase: VaultBlob
    let conflicts: [VaultConflict]
    let fast: Bool
    let intent: UUID?
    var writeBlocked = false
    var deferredPaths: Set<String>?
    var prepared = [UUID: PreparedObject]()
    var uploaded = Set<String>()
    var tree: String?
    var commit: String?
}

struct CloudIntent: Codable, Sendable {
    let id: UUID
    let key: CloudKey
    let expectedHead: String
    let operation: Action

    enum Action: Codable, Sendable {
        case claim([String: VaultBlob])
        case promote(VaultIntake, VaultDestination, [String: String])
        case restore(commit: String, entity: UUID, includePersonal: Bool, category: String?)
    }
}

struct CloudWorkingSet: Sendable {
    let snapshot: VaultSnapshot
    let assets: CloudAssets
    let signature: VaultBlob
    let source: Tree
    let personal: Personal
    let privateBytes: Data?
    let mutations: [CloudMutation]
}

public struct CloudSummary: Sendable {
    public let binding: CloudBinding?
    public let pending: [CloudMutation]
    public let conflicts: [VaultConflict]
    public let assets: [CloudAsset]
    public let publication: PublicationReview?
    public var pendingBatch: Bool { publication != nil }
    public let pendingOperation: Bool
    public let inbox: [String: VaultBlob]
    public let claims: [VaultIntake]
    public let localSize: Int64
    public let cacheSize: Int64
    public let failedCount: Int
    public let pendingSize: Int64
    public var phase: CloudPhase {
        guard let binding else { return .local }
        if binding.disconnected { return .disconnected }
        if binding.paused { return .paused }
        if let retry = binding.retryAfter, retry > Date() { return .rateLimited(retry) }
        if !conflicts.isEmpty { return .conflict }
        if failedCount > 0 { return .blocked }
        if assets.contains(where: { $0.availability == .downloading }) { return .downloading }
        if pendingBatch || pendingOperation || !pending.isEmpty || binding.confirmedCommit == nil
            || assets.contains(where: { $0.availability == .locallyModified || $0.availability == .uploading })
        {
            return .pending
        }
        return .synced
    }
}

extension DiskVaultObjects {
    func save(_ snapshot: VaultSnapshot) throws -> VaultBlob { try store(CloudFiles.encode(snapshot)) }

    func snapshot(_ reference: VaultBlob) throws -> VaultSnapshot {
        try JSONDecoder().decode(VaultSnapshot.self, from: read(reference))
    }
}

extension CloudFiles {
    func checkpoint(_ binding: CloudBinding) throws -> CloudCheckpoint? {
        let record = try get(CloudCheckpoint.self, CloudPaths.checkpoint)
        guard record?.commit == binding.confirmedCommit, record == nil || record?.key == binding.key else {
            throw SyncIssue.changed
        }
        return record
    }

    func batch(_ binding: CloudBinding) throws -> CloudBatch? {
        let value = try get(CloudBatch.self, CloudPaths.batch)
        guard value == nil || (value?.key == binding.key && value?.scope == binding.personal) else {
            throw SyncIssue.changed
        }
        return value
    }

    func intent(_ binding: CloudBinding) throws -> CloudIntent? {
        let value = try get(CloudIntent.self, CloudPaths.importIntent)
        guard value == nil || value?.key == binding.key else { throw SyncIssue.changed }
        return value
    }
}

extension Library {
    var cloud: CloudFiles { .init(home: home) }

    public func cloudSummary() throws -> CloudSummary {
        try journal.locked {
            let binding = try cloud.binding()
            let pending = try binding.map(cloud.mutations) ?? []
            let checkpoint = try binding.flatMap(cloud.checkpoint)
            let batch = try binding.flatMap(cloud.batch)
            let intent = try binding.flatMap(cloud.intent)
            var inbox = [String: VaultBlob]()
            var claims = [VaultIntake]()
            if let binding, let checkpoint {
                let objects = DiskVaultObjects(home: home, namespace: binding.id)
                let outline =
                    try checkpoint.inbox
                    ?? CloudInboxOutline(
                        remote: objects.snapshot(checkpoint.confirmed), manifest: binding.manifest, objects: objects
                    )
                inbox = outline.raw
                claims = outline.claims
            }
            var table = try cloud.assets()
            if let binding,
                table.items.values.contains(where: { $0.transfer != nil || $0.availability == .downloading })
            {
                // Acquiring this lock is nonblocking. While another process
                // holds it, its download is live, even if no bytes are arriving.
                if let lease = try? CloudLease(home) {
                    defer { withExtendedLifetime(lease) {} }
                    try cloud.recoverDownloads(in: &table, binding: binding)
                }
            }
            var assets = table.items.values.filter { !$0.removed }
            let dirty = Set(pending.flatMap(\.entries).filter { $0.after != nil }.map(\.path))
            for index in assets.indices {
                let path = assets[index].path
                if batch?.prepared[assets[index].id] != nil, !assets[index].confirmed {
                    assets[index].availability = .uploading
                } else if dirty.contains("content/" + path), assets[index].isLocal {
                    assets[index].availability = .locallyModified
                }
                if assets[index].isLocal {
                    let url = try FileTree.target(path, root: root)
                    if !FileManager.default.fileExists(atPath: url.path) { assets[index].availability = .missing }
                }
            }
            assets.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            let entries = pending.flatMap(\.entries)
            var sizes = [String: Int64]()
            for row in entries {
                // Report a local estimate for the selected fields and unique
                // file versions. Never label it provider billing information.
                if row.path == Journal.state {
                    for id in row.entities.prefix(1) { sizes["state/" + id.uuidString] = row.size }
                } else {
                    sizes[row.path] = row.size
                }
            }
            return .init(
                binding: binding, pending: pending, conflicts: checkpoint?.conflicts ?? [], assets: assets,
                publication: binding.flatMap { owner in batch.map { PublicationReview($0, binding: owner) } },
                pendingOperation: intent != nil, inbox: inbox,
                claims: claims,
                localSize: assets.filter(\.isLocal).reduce(0) { $0 + $1.size },
                cacheSize: assets.filter { $0.cacheCopy && $0.isLocal }.reduce(0) { $0 + $1.size },
                failedCount: assets.filter {
                    $0.availability == .failed || $0.availability == .missing || $0.error != nil
                }.count,
                pendingSize: sizes.values.reduce(0, +))
        }
    }
}
