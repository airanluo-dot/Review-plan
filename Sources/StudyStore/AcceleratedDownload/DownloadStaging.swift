// Adapted for ReviewPlan from DropSpace 762419298d (Apache-2.0).
// Original download engine derived from NovaClip (MIT). See Docs/Sync/ThirdParty.
// Modified for scoped GitHub/LFS requests, pinned objects and native backpressure.
import Foundation

#if canImport(Darwin)
import Darwin
private let openFile = { (path: String, flags: Int32, mode: mode_t) in Darwin.open(path, flags, mode) }
#else
import Glibc
private let openFile = { (path: String, flags: Int32, mode: mode_t) in Glibc.open(path, flags, mode) }
#endif

/// The same exclusive lock protects a transfer, its checkpoint and cleanup.
/// The lock is an empty, app-owned file. Never truncate or remove an occupied
/// path. The inode check also catches a waiter that opened a retired lock.
final class DownloadStagingLease {
    private let file: FileHandle
    private let url: URL
    private let inode: UInt64
    private let device: UInt64

    init(_ files: DownloadFiles) throws {
        guard files.isNamedTransfer else { throw CloudTransportError.unsafeRoute }
        let file = try files.open(files.staging, updating: true)
        guard flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            try? file.close()
            throw DownloadStagingError.inUse
        }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_nlink == 1, info.st_size == 0,
            let entry = try? Stamp.inspect(files.staging), entry.inode == UInt64(info.st_ino),
            entry.device == UInt64(truncatingIfNeeded: info.st_dev)
        else {
            try? file.close()
            throw CloudTransportError.invalidObject
        }
        self.file = file
        url = files.staging
        device = entry.device
        inode = entry.inode
    }

    deinit {
        if let current = try? Stamp.inspect(url), current.inode == inode, current.device == device,
            current.size == 0
        {
            _ = unlink(url.path)
        }
        try? file.close()
    }
}

enum DownloadStagingError: LocalizedError {
    case inUse
    var errorDescription: String? { "该原件正在另一窗口下载。请在传输完成后重试。" }
}

/// A cleanup request is not a cancellation. Active and resumable downloads,
/// unknown files, hard links and symbolic links stay untouched.
public enum DownloadStaging {
    public static func clean(_ staging: URL) throws {
        try cleanSidecars(staging)
    }

    public static func cleanSidecars(_ staging: URL) throws {
        let files = try DownloadFiles(staging: staging)
        let lease: DownloadStagingLease
        do { lease = try DownloadStagingLease(files) } catch DownloadStagingError.inUse { return }
        defer { withExtendedLifetime(lease) {} }
        // The only discardable interval directory has no retained bytes.
        // Preserve uncertain or unfamiliar metadata during cache reclamation.
        if try DownloadRangeFile.retainsData(files) { return }
        try files.cleanRanges()
    }

    static func managed(_ directory: URL) -> Bool {
        let parts = directory.resolvingSymlinksInPath().pathComponents
        if parts.count >= 4, parts.suffix(4).starts(with: ["Cloud", "Data"]),
            UUID(uuidString: parts[parts.count - 2]) != nil, parts.last == "Staging"
        {
            return true
        }
        return parts.count >= 3 && parts.suffix(3).starts(with: ["ReviewPlan", "ReadOnly"])
            && GitBlobHash.valid(directory.lastPathComponent, length: 64)
    }

    /// Reclaim abandoned writes only in the staging directory handed to the
    /// downloader. The handle lock also protects a still-active sleepy GET.
    @discardableResult
    public static func reclaim(in directory: URL, now: Date = Date()) throws -> Int64 {
        guard directory.isFileURL, (directory.host ?? "").isEmpty, directory.query == nil,
            directory.fragment == nil,
            managed(directory), try Stamp.inspect(directory, allowingDirectory: true).isDirectory
        else { throw CloudTransportError.unsafeRoute }
        let files = try DownloadFiles(staging: directory.appendingPathComponent(".review-maintenance"))
        let parent = files.staging.deletingLastPathComponent()
        let cutoff = now.addingTimeInterval(-24 * 60 * 60)
        var removed: Int64 = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: parent.path) {
            try Task.checkCancellation()
            let url = parent.appendingPathComponent(name)
            guard let stamp = try? Stamp.inspect(url, allowingDirectory: true), stamp.moment.date < cutoff else {
                continue
            }
            if stamp.isDirectory, name.hasSuffix(".ranges"), name.hasPrefix(".review-") {
                let entry = try DownloadFiles(staging: url.deletingPathExtension())
                if entry.isNamedTransfer { try? cleanSidecars(entry.staging) }
                continue
            }
            guard !stamp.isDirectory, isAbandonedCandidate(name),
                let handle = try? files.open(url, reading: true)
            else { continue }
            defer { try? handle.close() }
            var info = stat()
            guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0, fstat(handle.fileDescriptor, &info) == 0,
                info.st_nlink == 1, UInt64(info.st_ino) == stamp.inode,
                UInt64(truncatingIfNeeded: info.st_dev) == stamp.device, try Stamp.inspect(url) == stamp
            else { continue }
            try files.remove(url)
            removed += Int64(stamp.size)
        }
        return removed
    }

    static func isAbandonedCandidate(_ name: String) -> Bool {
        let token: Substring
        if name.hasPrefix(".review-object-"), name.hasSuffix(".part") {
            token = name.dropFirst(".review-object-".count).dropLast(".part".count)
        } else if name.hasPrefix(".review-probe-") {
            token = name.dropFirst(".review-probe-".count)
        } else {
            return false
        }
        return UUID(uuidString: String(token)) != nil
    }
}

/// One low-cost, best-effort sweep per active library per day. No timer or
/// recursive filesystem search is needed, and no application data is indexed.
actor DownloadMaintenance {
    static let shared = DownloadMaintenance()
    private var last = [String: Date]()

    func visit(_ directory: URL, now: Date = Date()) {
        let key = Digest.of(Data(directory.path.utf8))
        guard now.timeIntervalSince(last[key] ?? .distantPast) >= 86_400 else { return }
        if last.count > 1_024 { last.removeAll() }
        last[key] = now
        _ = try? DownloadStaging.reclaim(in: directory, now: now)
    }
}

struct DownloadFiles: Sendable {
    let staging: URL
    private let directory: Stamp
    var isNamedTransfer: Bool {
        let name = staging.lastPathComponent
        guard name.hasPrefix(".review-") else { return false }
        let oid = String(name.dropFirst(".review-".count))
        return GitBlobHash.valid(oid) || GitBlobHash.valid(oid, length: 64)
    }
    var ranges: URL { staging.appendingPathExtension("ranges") }
    var identity: URL { ranges.appendingPathComponent("identity.json") }
    var body: URL { ranges.appendingPathComponent("body.bin") }
    init(staging: URL) throws {
        guard staging.isFileURL, (staging.host ?? "").isEmpty, staging.query == nil,
            staging.fragment == nil, !["", ".", ".."].contains(staging.lastPathComponent),
            try Stamp.inspect(staging.deletingLastPathComponent(), allowingDirectory: true).isDirectory
        else { throw CloudTransportError.invalidObject }
        // Resolve the parent only (including macOS's /var alias). The staging
        // file and its range directory themselves must never be links.
        let parent = staging.deletingLastPathComponent().resolvingSymlinksInPath()
        directory = try Stamp.inspect(parent, allowingDirectory: true)
        self.staging = parent.appendingPathComponent(staging.lastPathComponent)
        try check(self.staging)
    }
    func part(_ index: Int) -> URL { ranges.appendingPathComponent(String(format: "part-%02d.bin", index)) }
    func check(_ url: URL) throws {
        let parent = staging.deletingLastPathComponent()
        let root = parent.path
        guard let pinned = try? Stamp.inspect(parent, allowingDirectory: true),
            pinned.isDirectory, pinned.inode == directory.inode, pinned.device == directory.device,
            url.isFileURL, url.path.utf8.starts(with: (root + "/").utf8),
            url.standardizedFileURL.path.utf8.elementsEqual(url.path.utf8)
        else { throw CloudTransportError.invalidObject }
        var current = url
        while current.path != root {
            var info = stat()
            if lstat(current.path, &info) == 0 {
                let kind = info.st_mode & S_IFMT
                guard kind == S_IFREG || kind == S_IFDIR, kind != S_IFREG || info.st_nlink == 1 else {
                    throw CloudTransportError.invalidObject
                }
            } else if errno != ENOENT {
                throw Self.posix()
            }
            current.deleteLastPathComponent()
        }
    }
    func size(_ url: URL) throws -> Int64? {
        try check(url); var info = stat()
        guard lstat(url.path, &info) == 0 else { if errno == ENOENT { return nil }; throw Self.posix() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CloudTransportError.invalidObject }
        return Int64(info.st_size)
    }
    func open(_ url: URL, append: Bool = false, reading: Bool = false, updating: Bool = false) throws -> FileHandle
    {
        try check(url)
        let flags =
            (reading ? O_RDONLY : (updating ? O_RDWR : O_WRONLY) | O_CREAT | (append ? O_APPEND : 0)) | O_NOFOLLOW
            | O_CLOEXEC | O_NONBLOCK
        let fd = openFile(url.path, flags, 0o600)
        guard fd >= 0 else { throw Self.posix() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            close(fd); throw CloudTransportError.invalidObject
        }
        if !reading && !append && !updating && ftruncate(fd, 0) != 0 {
            let error = Self.posix(); close(fd); throw error
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    func remove(_ url: URL) throws {
        guard try size(url) != nil else { return }
        guard unlink(url.path) == 0 || errno == ENOENT else { throw Self.posix() }
    }
    /// Reuse the resolved parent when a caller opens a journal or receipt
    /// through a profile alias such as /var. The file itself cannot be a link.
    static func readFile(_ url: URL, maximum: Int) throws -> Data? {
        let files = try Self(staging: url)
        return try files.read(files.staging, maximum: maximum)
    }
    func read(_ url: URL, maximum: Int = 16384) throws -> Data? {
        guard let size = try size(url) else { return nil }
        guard size < maximum else { throw CloudTransportError.invalidObject }
        let input = try open(url, reading: true); defer { try? input.close() }
        let data = try input.read(upToCount: maximum) ?? Data()
        guard data.count == size else { throw CloudTransportError.invalidObject }
        return data
    }
    func write<T: Encodable>(_ value: T, to target: URL, cancellable: Bool = true) throws {
        try check(target)
        let temporary = target.deletingLastPathComponent().appendingPathComponent(
            ".download-state-" + UUID().uuidString)
        defer { unlink(temporary.path) }
        let handle = try CloudObjectWriter.create(temporary)
        defer { try? handle.close() }
        try handle.write(contentsOf: JSONEncoder().encode(value))
        try handle.synchronize()
        try handle.close()
        try check(target)
        if cancellable { try Task.checkCancellation() }
        guard rename(temporary.path, target.path) == 0 else { throw Self.posix() }
        let fd = openFile(
            target.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0)
        guard fd >= 0 else { throw Self.posix() }; defer { close(fd) }
        guard fsync(fd) == 0 else { throw Self.posix() }
    }
    func prepareRanges() throws {
        try check(ranges)
        guard mkdir(ranges.path, 0o700) == 0 || errno == EEXIST else { throw Self.posix() }
        var info = stat()
        guard lstat(ranges.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw CloudTransportError.invalidObject
        }
        try check(ranges)
    }
    func cleanRanges() throws {
        try check(ranges)
        guard FileManager.default.fileExists(atPath: ranges.path) else { return }
        let directory = try FileManager.default.contentsOfDirectory(atPath: ranges.path)
        let known = ([identity, body] + (0..<256).map(part)).filter { directory.contains($0.lastPathComponent) }
        // Validate all known paths before deleting the first one.
        for url in known { _ = try size(url) }
        for url in known { try remove(url) }
        if try FileManager.default.contentsOfDirectory(atPath: ranges.path).isEmpty,
            rmdir(ranges.path) != 0
        {
            throw Self.posix()
        }
    }
    func rangeBytes() throws -> Int64 {
        try check(ranges)
        guard FileManager.default.fileExists(atPath: ranges.path) else { return 0 }
        var total: Int64 = 0
        let known = Set((0..<256).map { part($0).lastPathComponent } + [body.lastPathComponent])
        for name in try FileManager.default.contentsOfDirectory(atPath: ranges.path) where known.contains(name) {
            let (sum, overflow) = total.addingReportingOverflow(try size(ranges.appendingPathComponent(name)) ?? 0)
            guard !overflow else { throw CloudTransportError.invalidObject }; total = sum
        }
        return total
    }
    func requireSpace(_ bytes: Int64) throws {
        let (required, overflow) = bytes.addingReportingOverflow(64 * 1024 * 1024)
        guard bytes >= 0, !overflow else { throw CloudTransportError.invalidObject }
        let attributes = try FileManager.default.attributesOfFileSystem(
            forPath: staging.deletingLastPathComponent().path)
        guard let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value >= required else {
            throw CloudTransportError.disk
        }
    }
    private static func posix() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
