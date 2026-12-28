// Download ownership and checkpoints adapted from DropSpace DownloadManager
// and DownloadTaskRepository (Apache-2.0). See Docs/Sync/ThirdParty.
import Foundation

#if os(macOS)
import Darwin
#else
import Glibc
#endif

public enum DownloadKind: String, Codable, Sendable {
    case git, lfs, link, readOnly
}

/// A caller may describe why it needs an object, without persisting a path,
/// repository, URL, header, or token. The retry grant lasts for this task tree
/// only. It is never written into the job or inherited by unrelated operations.
public enum DownloadPurpose: String, Codable, Sendable {
    case synchronization, preview, original, history, conflict, inbox, trash, readOnly, link

    @TaskLocal public static var current: DownloadPurpose = .synchronization
    @TaskLocal public static var originalID: UUID?
    @TaskLocal public static var retryID: UUID?
}

public enum DownloadStatus: String, Codable, Sendable {
    case queued, running, paused, interrupted, failed, publishing, completed, cancelled
    public var terminal: Bool { self == .completed || self == .cancelled }
}

/// A local-only task record. No authenticated URL, GitHub location, signed
/// query, HTTP header, branch, repository file name, token or source code.
public struct DownloadJob: Codable, Identifiable, Sendable {
    let version: Int
    public let id: UUID
    let ownerKey: String
    let identity: String
    public let kind: DownloadKind
    private var source: DownloadPurpose?
    public private(set) var originalID: UUID?
    public var purpose: DownloadPurpose {
        switch kind {
        case .link: return .link
        case .readOnly: return .readOnly
        case .git, .lfs: return source ?? .synchronization
        }
    }
    public let created: Date
    public internal(set) var updated: Date
    public internal(set) var state: DownloadStatus
    public internal(set) var metrics: DownloadMetrics
    public internal(set) var problem: String?
    var target: DownloadTargetInfo?
    // Boolean only. The source itself is never encoded in this record.
    var savedSource: Bool?
    var eraseSource: Bool?
    public var remembersLink: Bool {
        kind == .link && !state.terminal && savedSource == true && eraseSource != true
    }
    var cleanupPending: Bool?
    var removalRequested: Bool?
    public var needsCleanup: Bool { cleanupPending == true }
    public var outputName: String? { target?.name }
    public var outputSHA256: String? { state == .completed ? target?.sha256 : nil }
    public var canReveal: Bool { state == .completed && target != nil }

    public func matches(_ item: CloudAsset) -> Bool {
        switch kind {
        case .git: return !item.isLFS && identity == Self.key(git: true, oid: item.blob.oid, size: item.blob.size)
        case .lfs:
            return item.isLFS
                && identity == Self.key(git: false, oid: item.attachment.contentHash.hex, size: item.size)
        case .link, .readOnly: return false
        }
    }

    static func key(git: Bool, oid: String, size: Int64, readOnly: Bool = false) -> String {
        let purpose = readOnly ? "read-only" : (git ? "git" : "lfs")
        return Digest.of(Data("\(purpose)/\(oid)/\(size)".utf8))
    }

    init(owner: DownloadOwner, kind: DownloadKind, identity: String, target: DownloadTargetInfo? = nil) {
        version = 1
        id = UUID()
        ownerKey = owner.key
        self.kind = kind
        self.identity = identity
        created = Date()
        updated = created
        state = .queued
        metrics = .init()
        self.target = target
        assignOrigin()
    }

    mutating func assignOrigin() {
        switch kind {
        case .link: source = .link
        case .readOnly: source = .readOnly
        case .git, .lfs:
            switch DownloadPurpose.current {
            case .link, .readOnly: source = .synchronization
            default: source = DownloadPurpose.current
            }
        }
        originalID = source == .original || source == .trash ? DownloadPurpose.originalID : nil
    }
}

struct DownloadTargetInfo: Codable, Sendable {
    var bookmark: Data
    let device: UInt64
    let inode: UInt64
    let stagingID: UUID
    let stagingInode: UInt64
    var name: String
    var fileDevice: UInt64?
    var fileInode: UInt64?
    var sha256: String?
    var length: Int64?
}

public enum DownloadJobError: Error, Equatable, LocalizedError {
    case unknown, busy, paused, storage, chooseAgain, wrongLink, invalidName, outputChanged, missingLink
    case unsafeURL, address, trust, redirect, unsuitable, invalidResponse, tooLarge, quarantine
    case protectedFolder, linkKeychain
    public var errorDescription: String? {
        switch self {
        case .unknown: return "找不到此资料库的下载任务。请刷新列表。"
        case .busy: return "另一窗口正在处理这个任务，请稍后重试。"
        case .paused: return "此文件已暂停。请到下载管理继续下载。"
        case .storage: return "无法保存下载记录。请检查可用空间和目录权限。"
        case .chooseAgain: return "无法访问上次选择的文件夹。请重新选择原目录。"
        case .wrongLink: return "此链接指向不同的文件。请使用原文件的链接，或新建下载。"
        case .invalidName: return "请使用不含路径分隔符的文件名，保留扩展名并避开隐藏文件。"
        case .outputChanged: return "下载文件已被移动、替换或修改，原文件不会被覆盖。"
        case .missingLink: return "请重新输入原文件的公开链接。普通下载记录不会保存链接或临时签名。"
        case .protectedFolder: return "请选择资料库和应用数据以外的文件夹，避免将下载结果直接混入课程。"
        case .linkKeychain: return "无法访问这个任务的钥匙串记录。可重新输入链接，或取消记住链接后重试。"
        case .unsafeURL: return "仅支持公开的 HTTPS 单文件链接，不接受内嵌账号、密码或非标准端口。"
        case .address: return "链接未解析到公网地址。已停止连接，请检查网址或网络设置。"
        case .trust: return "无法验证下载网站的 TLS 证书。"
        case .redirect: return "链接跳转到了其他位置。请确认最终的公开文件地址后再下载。"
        case .unsuitable: return "该网址返回了网页或要求登录。请提供无需登录的文件直链。"
        case .invalidResponse: return "服务器没有返回完整、可核对的文件。请重新下载。"
        case .tooLarge: return "文件超过单个原件 5 GiB 的本机下载上限。"
        case .quarantine: return "无法设置 macOS 下载隔离属性。请改选支持隔离属性的本地目录。"
        }
    }
}

private final class DownloadJobLease {
    private let file: FileHandle
    private let url: URL
    private let stamp: Stamp

    convenience init(owner: DownloadOwner, id: UUID) throws {
        try self.init(owner: owner, name: id.uuidString.lowercased())
    }

    init(owner: DownloadOwner, name: String) throws {
        let location = try FileTree.target(name + ".lock", root: owner.directory)
        let fd = open(location.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw DownloadJobError.storage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &info) == 0, info.st_size == 0, info.st_nlink == 1,
            let identity = try? Stamp.inspect(location), identity.inode == UInt64(info.st_ino),
            identity.device == UInt64(truncatingIfNeeded: info.st_dev)
        else { try? handle.close(); throw DownloadJobError.busy }
        file = handle
        url = location
        stamp = identity
    }

    deinit {
        if (try? Stamp.inspect(url)) == stamp { _ = unlink(url.path) }
        try? file.close()
    }
}

public struct DownloadHistoryPage: Sendable {
    public let entries: [DownloadJob]
    public let hasMore: Bool
    public let damaged: Int
    public let cleanupCount: Int
    public let live: Set<UUID>
}

/// Disk records are per task, never a shared read/modify/write JSON array.
/// Only a parent operation supplies credentials. The queue stores callbacks
/// while live and resolves fresh source authority on the next app launch.
public actor DownloadHistory {
    public static let shared = DownloadHistory()
    private struct Live {
        let ownerKey: String
        let lease: DownloadJobLease
        var worker: Task<CloudResponse, Error>?
        var waiter: CheckedContinuation<Void, Error>?
        var lastSave = ContinuousClock.now
        var interruptedByUser = false
        var observer: UUID?
    }

    private var rows = [DownloadOwner: [UUID: DownloadJob]]()
    private var damaged = [DownloadOwner: Int]()
    private var active = [UUID: Live]()
    private var pending = [String: UUID]()
    private var ordered = [DownloadOwner: [UUID]]()

    private func filename(_ id: UUID) -> String { id.uuidString.lowercased() + ".json" }

    /// An active owner's atomic checkpoint can land between lstat and
    /// open. A concurrent observer may retry that single private journal
    /// entry. The normal ID, ownership and range checks still run afterwards.
    private func checkpoint(_ url: URL) throws -> Data {
        for _ in 0..<2 {
            try Task.checkCancellation()
            do { return try FileTree.readFile(url, limit: 512 << 10) } catch is CancellationError {
                throw CancellationError()
            } catch { continue }
        }
        return try FileTree.readFile(url, limit: 512 << 10)
    }

    private func restore(_ owner: DownloadOwner) throws {
        guard rows[owner] == nil else { return }
        try FileTree.ensure(owner.directory)
        let names = try FileManager.default.contentsOfDirectory(atPath: owner.directory.path)
        var recovered = [UUID: DownloadJob]()
        var bad = 0
        for name in names where name.hasSuffix(".json") {
            do {
                guard let id = UUID(uuidString: String(name.dropLast(5))), name == filename(id) else {
                    throw DownloadJobError.storage
                }
                let url = try FileTree.target(name, root: owner.directory)
                let data = try checkpoint(url)
                var job = try JSONDecoder().decode(DownloadJob.self, from: data)
                guard job.version == 1, job.id == id, job.ownerKey == owner.key,
                    GitBlobHash.valid(job.identity, length: 64), (job.target != nil) == (job.kind == .link),
                    job.savedSource != true || job.kind == .link,
                    (0...5 << 30).contains(job.metrics.received), job.metrics.bytesPerSecond.isFinite,
                    (0...Double(Int64.max / 2)).contains(job.metrics.bytesPerSecond),
                    (0...256).contains(job.metrics.activeConnections),
                    job.metrics.total.map({ $0 >= 0 && $0 <= 5 << 30 }) ?? true
                else { throw DownloadJobError.storage }
                if [.running, .queued].contains(job.state), let lease = try? DownloadJobLease(owner: owner, id: id)
                {
                    defer { withExtendedLifetime(lease) {} }
                    job.state = .interrupted
                    job.metrics.activeConnections = 0
                    job.metrics.bytesPerSecond = 0
                    try write(job, owner: owner)
                }
                if !job.state.terminal, job.kind != .link {
                    pending[owner.key + job.identity] = id
                }
                recovered[id] = job
            } catch is CancellationError { throw CancellationError() } catch {
                // Preserve the unreadable row for diagnosis.
                bad += 1
            }
        }
        rows[owner] = recovered
        damaged[owner] = bad
    }

    /// Control commands from another process must not replace the active
    /// writer's checkpoint, even if this process still has an older row cached.
    private func idleLease(_ id: UUID, owner: DownloadOwner) throws -> DownloadJobLease? {
        guard active[id] == nil else { return nil }
        let lock = try DownloadJobLease(owner: owner, id: id)
        let path = try FileTree.target(filename(id), root: owner.directory)
        guard FileManager.default.fileExists(atPath: path.path) else {
            rows[owner]?[id] = nil
            throw DownloadJobError.unknown
        }
        let actual = try JSONDecoder().decode(DownloadJob.self, from: FileTree.readFile(path, limit: 512 << 10))
        guard actual.ownerKey == owner.key, actual.id == id,
            actual.updated == rows[owner]?[id]?.updated
        else { throw DownloadJobError.busy }
        return lock
    }

    private func write(_ job: DownloadJob, owner: DownloadOwner) throws {
        guard job.ownerKey == owner.key else { throw DownloadJobError.unknown }
        do {
            let data = try JSONEncoder().encode(job)
            guard data.count <= 512 << 10 else { throw DownloadJobError.storage }
            try FileTree.write(data, path: filename(job.id), root: owner.directory)
        } catch { throw DownloadJobError.storage }
    }

    private func save(_ job: DownloadJob, owner: DownloadOwner) throws {
        var updated = job
        updated.updated = Date()
        try write(updated, owner: owner)
        rows[owner, default: [:]][job.id] = updated
        ordered[owner] = nil
        if job.kind != .link {
            let key = owner.key + job.identity
            if job.state.terminal {
                if pending[key] == job.id { pending[key] = nil }
            } else {
                pending[key] = job.id
            }
        }
    }

    public func page(owner: DownloadOwner, limit: Int = 50) throws -> DownloadHistoryPage {
        try restore(owner)
        if ordered[owner] == nil {
            ordered[owner] = rows[owner, default: [:]].values.sorted { $0.updated > $1.updated }.map(\.id)
        }
        var terminal = 0, cleanup = 0
        var selected = [DownloadJob]()
        for id in ordered[owner] ?? [] {
            guard let job = rows[owner]?[id] else { continue }
            if job.needsCleanup || job.eraseSource == true { cleanup += 1 }
            guard job.removalRequested != true else { continue }
            if job.state.terminal {
                terminal += 1
                if terminal > max(0, limit) { continue }
            }
            selected.append(job)
        }
        let live = Set(selected.compactMap { active[$0.id]?.ownerKey == owner.key ? $0.id : nil })
        return .init(
            entries: selected, hasMore: terminal > limit, damaged: damaged[owner] ?? 0,
            cleanupCount: cleanup, live: live)
    }

    func job(_ id: UUID, owner: DownloadOwner) throws -> DownloadJob {
        try restore(owner)
        guard let row = rows[owner]?[id], row.ownerKey == owner.key,
            active[id] == nil || active[id]?.ownerKey == owner.key
        else { throw DownloadJobError.unknown }
        return row
    }

    public func clearFinished(owner: DownloadOwner, id: UUID? = nil) throws {
        try restore(owner)
        for item in rows[owner, default: [:]].values where item.state.terminal && (id == nil || id == item.id) {
            guard active[item.id] == nil else { continue }
            let lease = try idleLease(item.id, owner: owner)
            defer { withExtendedLifetime(lease) {} }
            if item.needsCleanup {
                var hidden = item
                hidden.removalRequested = true
                try save(hidden, owner: owner)
                continue
            }
            // No path in the destination bookmark is ever followed for this action.
            try FileTree.write(nil, path: filename(item.id), root: owner.directory)
            rows[owner]?[item.id] = nil
            ordered[owner] = nil
        }
    }

    func outstandingCleanup(_ owner: DownloadOwner) throws -> [DownloadJob] {
        try restore(owner)
        return rows[owner, default: [:]].values.filter {
            $0.kind == .link && $0.state.terminal && $0.needsCleanup && active[$0.id] == nil
        }
    }

    func cleaned(_ id: UUID, owner: DownloadOwner) throws {
        var item = try job(id, owner: owner)
        guard item.state.terminal, item.kind == .link, active[id] == nil else { throw DownloadJobError.busy }
        let lease = try idleLease(id, owner: owner)
        defer { withExtendedLifetime(lease) {} }
        if item.removalRequested == true {
            try FileTree.write(nil, path: filename(id), root: owner.directory)
            rows[owner]?[id] = nil
            ordered[owner] = nil
        } else if item.needsCleanup {
            item.cleanupPending = nil
            item.savedSource = nil
            item.eraseSource = nil
            try save(item, owner: owner)
        }
    }

    public func pause(_ id: UUID, owner: DownloadOwner) throws {
        var item = try job(id, owner: owner)
        guard [.running, .queued].contains(item.state), active[id] != nil else { throw DownloadJobError.busy }
        item.state = .paused
        // The worker may still be committing its durable range receipt.
        // Only run() can report the drained state after it has returned.
        item.metrics.bytesPerSecond = 0
        try save(item, owner: owner)
        active[id]?.interruptedByUser = true
        active[id]?.worker?.cancel()
    }

    /// true means the existing operation still owns the job. Otherwise the
    /// caller must restart it through its original per-vault coordinator.
    /// This variant leaves inactive jobs unchanged until the caller actually
    /// starts the matching operation under DownloadPurpose.$retryID.
    @discardableResult
    public func resumeIfActive(_ id: UUID, owner: DownloadOwner) throws -> Bool {
        let row = try job(id, owner: owner)
        guard !row.state.terminal else { throw DownloadJobError.busy }
        guard active[id] != nil else { return false }
        return try resume(id, owner: owner)
    }

    /// Reopening a history/inbox/legacy source still requires explicit user
    /// selection. Release only the user's pause. No transfer has started yet.
    public func allowRetryFromSource(_ id: UUID, owner: DownloadOwner) throws {
        var row = try job(id, owner: owner)
        guard row.kind != .link, active[id] == nil, pending[owner.key + row.identity] == id,
            [.paused, .interrupted, .failed].contains(row.state),
            let lock = try idleLease(id, owner: owner)
        else { throw DownloadJobError.busy }
        defer { withExtendedLifetime(lock) {} }
        guard row.state == .paused else { return }
        row.state = .interrupted
        row.metrics.activeConnections = 0
        row.metrics.bytesPerSecond = 0
        try save(row, owner: owner)
    }

    @discardableResult
    public func resume(_ id: UUID, owner: DownloadOwner) throws -> Bool {
        var item = try job(id, owner: owner)
        let lease = try idleLease(id, owner: owner)
        defer { withExtendedLifetime(lease) {} }
        guard
            [.paused, .failed, .interrupted, .queued].contains(item.state)
                || item.state == .publishing && active[id] == nil
        else { throw DownloadJobError.busy }
        item.state = .queued
        item.problem = nil
        try save(item, owner: owner)
        let signal = active[id]?.waiter
        active[id]?.waiter = nil
        signal?.resume()
        return active[id] != nil
    }

    public func cancel(_ id: UUID, owner: DownloadOwner) throws {
        var item = try job(id, owner: owner)
        let lease = try idleLease(id, owner: owner)
        defer { withExtendedLifetime(lease) {} }
        guard !item.state.terminal, item.state != .publishing else { throw DownloadJobError.busy }
        item.state = .cancelled
        if item.kind == .link { item.cleanupPending = true }
        item.metrics.bytesPerSecond = 0
        item.metrics.activeConnections = 0
        try save(item, owner: owner)
        active[id]?.worker?.cancel()
        wakeCancelled(id)
    }

    private func wakeCancelled(_ id: UUID) {
        let signal = active[id]?.waiter
        active[id]?.waiter = nil
        signal?.resume(throwing: CancellationError())
    }

    private func waitForResume(_ id: UUID) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                active[id]?.waiter = continuation
            }
        } onCancel: {
            Task { await self.wakeCancelled(id) }
        }
    }

    func beginObservation(_ id: UUID, owner: DownloadOwner, observer: UUID) {
        guard active[id]?.ownerKey == owner.key else { return }
        active[id]?.observer = observer
    }

    func observe(_ id: UUID, owner: DownloadOwner, observer: UUID, metrics: DownloadMetrics) {
        guard var item = rows[owner]?[id], item.state == .running || item.state == .paused,
            var live = active[id], live.ownerKey == owner.key, live.observer == observer,
            metrics.sequence > item.metrics.sequence
        else { return }
        let priorConnections = item.metrics.activeConnections
        item.metrics = metrics
        if item.state == .paused {
            item.metrics.activeConnections = max(priorConnections, metrics.activeConnections)
            item.metrics.bytesPerSecond = 0
        }
        rows[owner]?[id] = item
        if live.lastSave.duration(to: .now) >= .seconds(3) {
            live.lastSave = .now
            active[id] = live
            try? save(item, owner: owner)
        }
    }

    func enqueueLink(_ target: DownloadTargetInfo, identity: String, owner: DownloadOwner) throws -> UUID {
        try restore(owner)
        let item = DownloadJob(owner: owner, kind: .link, identity: identity, target: target)
        try save(item, owner: owner)
        return item.id
    }

    #if os(macOS)
    func rememberedIDs(_ owner: DownloadOwner, awaitingErase: Bool = false) throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: owner.directory.path) else { return [] }
        try restore(owner)
        return rows[owner, default: [:]].values.filter {
            $0.kind == .link && $0.savedSource == true && (!awaitingErase || $0.eraseSource == true)
        }.map(\.id)
    }

    /// The job lease guards changes from other processes. Record the intent
    /// before storing a secret, so a crash never leaves an unowned credential.
    func updateSource(
        _ id: UUID, owner: DownloadOwner, link: PublicDownloadLink?, storage: any DownloadSourceKeeping
    ) throws {
        var item = try job(id, owner: owner)
        guard item.kind == .link, item.target != nil, link == nil || !item.state.terminal,
            active[id] == nil || item.state == .paused || link == nil
        else { throw DownloadJobError.busy }
        let lease = try idleLease(id, owner: owner)
        defer { withExtendedLifetime(lease) {} }
        if let link {
            guard item.identity == link.identity else { throw DownloadJobError.wrongLink }
            let first = item.savedSource != true
            if first {
                item.savedSource = true
                try save(item, owner: owner)
            }
            do { try storage.replace(id, owner: owner, with: link) } catch {
                if first {
                    item.savedSource = nil
                    try? save(item, owner: owner)
                }
                throw DownloadJobError.linkKeychain
            }
            if item.eraseSource == true {
                item.eraseSource = nil
                try save(item, owner: owner)
            }
        } else if item.savedSource == true {
            // Never authorize a future lookup after the user chose Forget,
            // even if the Keychain is temporarily locked during logout.
            if item.eraseSource != true {
                item.eraseSource = true
                try save(item, owner: owner)
            }
            try storage.replace(id, owner: owner, with: nil)
            item.savedSource = nil
            item.eraseSource = nil
            try save(item, owner: owner)
        }
    }
    #endif

    func replaceBookmark(_ id: UUID, owner: DownloadOwner, bookmark: Data) throws {
        var item = try job(id, owner: owner)
        let lease = try idleLease(id, owner: owner)
        defer { withExtendedLifetime(lease) {} }
        guard item.kind == .link, active[id] == nil else { throw DownloadJobError.busy }
        item.target?.bookmark = bookmark
        try save(item, owner: owner)
    }

    func publishing(_ id: UUID, owner: DownloadOwner, target: DownloadTargetInfo) throws {
        var item = try job(id, owner: owner)
        guard item.kind == .link, item.state == .running || item.state == .publishing else {
            throw CancellationError()
        }
        item.target = target
        item.state = .publishing
        item.metrics.stage = .publishing
        try save(item, owner: owner)
    }

    func transport(
        owner: DownloadOwner, git: Bool, oid: String, size: Int64, readOnly: Bool = false,
        operation: @escaping @Sendable (UUID) async throws -> CloudResponse
    ) async throws -> CloudResponse {
        let identity = DownloadJob.key(git: git, oid: oid, size: size, readOnly: readOnly)
        // Two fresh processes can both see an empty directory before either
        // assigns a task UUID. Lock the immutable object identity first.
        try FileTree.ensure(owner.directory)
        let lease = try DownloadJobLease(owner: owner, name: "object-" + identity)
        defer { withExtendedLifetime(lease) {} }
        try restore(owner)
        var item: DownloadJob
        if let id = pending[owner.key + identity], let existing = rows[owner]?[id] {
            guard existing.state != .paused || DownloadPurpose.retryID == id else { throw DownloadJobError.paused }
            guard active[id] == nil else { throw DownloadJobError.busy }
            item = existing
        } else {
            item = DownloadJob(owner: owner, kind: readOnly ? .readOnly : (git ? .git : .lfs), identity: identity)
        }
        item.metrics.total = size
        if rows[owner]?[item.id] == nil { try save(item, owner: owner) }
        return try await run(item.id, owner: owner, operation: operation)
    }

    func run(
        _ id: UUID, owner: DownloadOwner,
        operation: @escaping @Sendable (UUID) async throws -> CloudResponse
    ) async throws -> CloudResponse {
        let initial = try job(id, owner: owner)
        guard active[id] == nil, !initial.state.terminal else { throw DownloadJobError.busy }
        guard let lock = try idleLease(id, owner: owner) else { throw DownloadJobError.busy }
        active[id] = Live(ownerKey: owner.key, lease: lock)
        defer { active[id] = nil }
        var retry = initial.kind != .link && initial.state == .paused && DownloadPurpose.retryID == id
        while true {
            try Task.checkCancellation()
            var item = try job(id, owner: owner)
            if item.state == .paused && !retry {
                try await waitForResume(id)
                continue
            }
            retry = false
            guard !item.state.terminal else { throw CancellationError() }
            if DownloadPurpose.retryID != id { item.assignOrigin() }
            item.state = .running
            item.problem = nil
            item.metrics.activeConnections = 0
            item.metrics.bytesPerSecond = 0
            item.metrics.stage = .queued
            item.metrics.sequence = 0
            try save(item, owner: owner)
            active[id]?.interruptedByUser = false
            let worker = Task { try await operation(id) }
            active[id]?.worker = worker
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            active[id]?.worker = nil
            active[id]?.observer = nil
            var record = try job(id, owner: owner)
            if record.state == .cancelled { throw CancellationError() }
            record.metrics.activeConnections = 0
            record.metrics.bytesPerSecond = 0
            if case .success(let response) = result, response.status == 200 {
                record.state = .completed
                if record.kind == .link { record.cleanupPending = true }
                record.metrics.stage = .completed
                if let size = record.target?.length ?? record.metrics.total {
                    record.metrics.total = size
                    record.metrics.received = size
                }
                try save(record, owner: owner)
                return response
            }
            if active[id]?.interruptedByUser == true, !Task.isCancelled {
                try save(record, owner: owner)
                continue
            }
            if record.state != .paused {
                record.state = Task.isCancelled ? .interrupted : .failed
            }
            if case .success(let response) = result {
                record.problem = "下载请求未能完成（HTTP \(response.status)）。请核对来源后重试。"
            }
            if case .failure(let failure) = result {
                if failure is CancellationError, record.state != .paused { record.state = .interrupted }
                if record.kind == .link, let origin = failure as? CloudTransportError {
                    switch origin {
                    case .http(let status): record.problem = "下载网站暂时无法提供文件（HTTP \(status)）。"
                    case .network, .offline: record.problem = "无法连接下载网站。请检查网络后重试。"
                    case .rateLimited(let until):
                        record.problem = "下载网站暂时限流。请在 \(until.formatted(date: .abbreviated, time: .standard)) 后重试。"
                    default: record.problem = origin.localizedDescription
                    }
                } else {
                    record.problem =
                        (failure as? DownloadJobError)?.localizedDescription
                        ?? (failure as? CloudTransportError)?.localizedDescription
                    #if os(macOS)
                    if let issue = failure as? CloudAuthError { record.problem = issue.localizedDescription }
                    #endif
                }
            }
            try save(record, owner: owner)
            return try result.get()
        }
    }
}
