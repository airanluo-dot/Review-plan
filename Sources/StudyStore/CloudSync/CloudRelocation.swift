import Foundation
import StudyCore

#if os(macOS)
import Darwin
#else
import Glibc
#endif

/// Only the private, per-library directory knows the current authority.
/// The app's encoded location contains its security-scoped bookmark. Neither a
/// sync candidate nor a user export ever traverses these two relocation files.
public enum CloudRelocation {
    struct Receipt: Codable {
        let version: Int
        let operation: UUID
        let directoryID: String
        let descriptor: Data
    }

    struct Intent: Codable {
        let version: Int
        let operation: UUID
        let sourceID: String
        let parentID: String
        let target: String
        let request: Data
        var stagedID: String?
        var stagingName: String { ".reviewplan-move-" + operation.uuidString }
    }

    static let pending = "Cloud/location-pending.json"
    private static let limit = 1 << 20

    /// Keep the volume UUID + file number convention of the original app.
    /// On filesystems without a persistent volume UUID, fail closed on remount.
    public static func directoryID(_ url: URL) throws -> String {
        let stamp = try Stamp.inspect(url, allowingDirectory: true)
        guard stamp.isDirectory else { throw SyncIssue.incompleteMigration }
        #if os(macOS)
        let volume =
            (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
            ?? "volume-\(stamp.device)"
        #else
        let volume = "volume-\(stamp.device)"
        #endif
        return Digest.of(Data("\(volume)/\(stamp.inode)".utf8))
    }

    static func receipt(in home: URL) throws -> Receipt? {
        guard FileManager.default.fileExists(atPath: home.path) else { return nil }
        guard let data = try CloudFiles(home: home).bytes(CloudPaths.migration) else { return nil }
        guard data.count <= limit * 2, let value = try? JSONDecoder().decode(Receipt.self, from: data),
            value.version == 1, !value.descriptor.isEmpty, value.descriptor.count <= limit
        else { throw SyncIssue.incompleteMigration }
        return value
    }

    public static func committed(in home: URL) throws -> Data? {
        try receipt(in: home)?.descriptor
    }

    /// Pin the first successfully opened directory as well as migrated
    /// locations. Replacing an external directory while the app stays open
    /// cannot hand the replacement the previous owner's private queue.
    public static func register(_ descriptor: Data, root: URL, home: URL, expected: String) throws {
        guard !descriptor.isEmpty, descriptor.count <= limit, try directoryID(root) == expected else {
            throw SyncIssue.incompleteMigration
        }
        if let current = try receipt(in: home) {
            guard current.directoryID == expected else { throw SyncIssue.incompleteMigration }
            return
        }
        try Journal(root: root, home: home).locked {
            guard try directoryID(root) == expected else { throw SyncIssue.incompleteMigration }
            if try receipt(in: home) == nil {
                let record = Receipt(version: 1, operation: UUID(), directoryID: expected, descriptor: descriptor)
                try CloudFiles(home: home).put(record, CloudPaths.migration)
            }
        }
    }

    /// Called with write.lock held and *before* ordinary journal recovery. A
    /// suspended old window must never replay a transaction against the old root.
    static func requireCurrent(_ root: URL, home: URL) throws {
        guard let current = try receipt(in: home) else { return }
        guard try directoryID(root) == current.directoryID else { throw SyncIssue.incompleteMigration }
    }

    static func intent(in home: URL) throws -> Intent? {
        guard let bytes = try FileTree.value(pending, root: home) else { return nil }
        guard bytes.count <= limit * 2, let value = try? JSONDecoder().decode(Intent.self, from: bytes),
            value.version == 1, !value.request.isEmpty, value.request.count <= limit,
            !value.target.contains("/")
        else { throw SyncIssue.incompleteMigration }
        try ContentPath.validate(value.target)
        if try receipt(in: home)?.operation == value.operation { return nil }
        return value
    }

    static func save(_ intent: Intent, in home: URL) throws {
        guard !intent.request.isEmpty, intent.request.count <= limit else { throw SyncIssue.incompleteMigration }
        try FileTree.write(JSONEncoder().encode(intent), path: pending, root: home)
    }

    static func commit(_ intent: Intent, root: URL, home: URL, descriptor: Data) throws {
        guard !descriptor.isEmpty, descriptor.count <= limit, let id = intent.stagedID,
            try directoryID(root) == id
        else { throw SyncIssue.incompleteMigration }
        let receipt = Receipt(version: 1, operation: intent.operation, directoryID: id, descriptor: descriptor)
        // One atomically replaced record is the commit point. UserDefaults is
        // only an index, so an exit before it is refreshed cannot split ownership.
        try CloudFiles(home: home).put(receipt, CloudPaths.migration)
    }
}

public struct PendingLibraryMove: Sendable {
    public let id: UUID
    public let request: Data
    public let folder: String
    public let staging: String
}

enum RelocationInterruption: Equatable {
    case prepared, stagingCreated, copied(Int), verified, installed, committed
}

extension Library {
    public func pendingRelocation() throws -> PendingLibraryMove? {
        try journal.locked {
            guard let change = try CloudRelocation.intent(in: home) else { return nil }
            return PendingLibraryMove(
                id: change.operation, request: change.request,
                folder: change.target, staging: change.stagingName)
        }
    }

    /// A caller can release an abandoned, non-authoritative copy explicitly.
    /// Never delete a file/folder just because a previous process created it.
    public func abandonRelocation(_ id: UUID) throws {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        try journal.locked {
            guard let intent = try CloudRelocation.intent(in: home), intent.operation == id else {
                throw SyncIssue.incompleteMigration
            }
            try FileTree.write(nil, path: CloudRelocation.pending, root: home)
        }
    }

    /// Destination is a *new* child of the selected parent. The original is
    /// always left intact. AppKit bookmarks are made only for the verified copy.
    public func relocate(
        to destination: URL, request: Data, resuming: UUID? = nil,
        descriptor: @Sendable (URL) throws -> Data,
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) throws -> Data {
        try relocate(
            to: destination, request: request, resuming: resuming, descriptor: descriptor,
            progress: progress, availableBytes: nil, interrupt: { _ in })
    }

    func relocate(
        to destination: URL, request: Data, resuming: UUID? = nil,
        descriptor: @Sendable (URL) throws -> Data,
        progress: @Sendable (Int, Int) -> Void = { _, _ in },
        availableBytes: Int64?, interrupt: (RelocationInterruption) throws -> Void
    ) throws -> Data {
        let lease = try CloudLease(home)
        defer { withExtendedLifetime(lease) {} }
        return try journal.locked {
            try Task.checkCancellation()
            let fm = FileManager.default
            guard destination.isFileURL, (destination.host ?? "").isEmpty,
                destination.query == nil, destination.fragment == nil
            else { throw SyncIssue.incompleteMigration }
            let target = destination.standardizedFileURL
            let folder = target.lastPathComponent
            try ContentPath.validate(folder)
            guard !ContentPath.ignored(folder) else { throw SyncIssue.incompleteMigration }
            let parent = target.deletingLastPathComponent()
            try FileTree.disjoint(root, target)
            try FileTree.disjoint(home, target)
            try FileTree.directory(parent)
            let sourceID = try CloudRelocation.directoryID(root)
            let parentID = try CloudRelocation.directoryID(parent)
            let previous = try CloudRelocation.intent(in: home)
            if let previous {
                guard resuming == previous.operation, previous.parentID == parentID, previous.sourceID == sourceID,
                    previous.target.utf8.elementsEqual(folder.utf8), previous.request == request
                else { throw ContentError("", "尚有未完成的位置迁移，请先继续或保留副本并取消。") }
            } else if resuming != nil {
                throw SyncIssue.incompleteMigration
            }
            var change =
                previous
                ?? CloudRelocation.Intent(
                    version: 1, operation: UUID(), sourceID: sourceID, parentID: parentID,
                    target: folder, request: request, stagedID: nil)
            let stage = parent.appendingPathComponent(change.stagingName, isDirectory: true)
            let installed = fm.fileExists(atPath: target.path)
            if installed {
                guard let expected = change.stagedID, !fm.fileExists(atPath: stage.path),
                    try CloudRelocation.directoryID(target) == expected
                else { throw ContentError(folder, "目标已存在，未覆盖任何文件。请选择另一个文件夹。") }
            }
            // The normal snapshot parser checks all UUIDs, virtual originals
            // and authoring data. No pointer materialization is required here.
            _ = try reload()
            let pinned = tree.stamps
            let paths = pinned.keys.sorted()
            guard paths.count <= ContentPath.maxFiles else { throw CloudTransportError.capacity }
            let location = installed ? target : stage
            if let stagedID = change.stagedID {
                guard try CloudRelocation.directoryID(location) == stagedID else {
                    throw SyncIssue.incompleteMigration
                }
            } else if fm.fileExists(atPath: location.path) {
                // A process may die after mkdir but before persisting its
                // directory identity. Reuse only the empty, owner-private
                // location named by our earlier, UUID-bound intent.
                guard previous != nil, !installed else { throw SyncIssue.incompleteMigration }
                let attributes = try fm.attributesOfItem(atPath: location.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory,
                    (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                    (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700,
                    try fm.contentsOfDirectory(atPath: location.path).isEmpty
                else { throw SyncIssue.incompleteMigration }
                change.stagedID = try CloudRelocation.directoryID(location)
                try CloudRelocation.save(change, in: home)
            }
            let alreadyPresent = change.stagedID == nil ? [:] : try Self.moveStamps(location, staged: true)
            guard Set(alreadyPresent.keys).isSubset(of: Set(paths)) else { throw SyncIssue.changed }
            let required = paths.reduce(Int64(0)) { sum, path in
                sum + (alreadyPresent[path] == nil ? Int64(pinned[path]?.size ?? 0) : 0)
            }
            let free = try availableBytes ?? Self.freeBytes(parent)
            guard free >= required else {
                throw ContentError(
                    "",
                    "目标位置空间不足。还需 \(ByteCountFormatter.string(fromByteCount: required - free, countStyle: .file))。原位置未改变。"
                )
            }
            if previous == nil { try CloudRelocation.save(change, in: home) }
            try interrupt(.prepared)
            if change.stagedID == nil {
                try fm.createDirectory(
                    at: stage, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
                try interrupt(.stagingCreated)
                change.stagedID = try CloudRelocation.directoryID(stage)
                try CloudRelocation.save(change, in: home)
            }
            var verified = [String: Stamp]()
            progress(0, paths.count)
            for (index, path) in paths.enumerated() {
                try Task.checkCancellation()
                guard let expected = pinned[path], try CloudRelocation.directoryID(location) == change.stagedID
                else {
                    throw SyncIssue.changed
                }
                let source = try FileTree.target(path, root: root)
                let file = try tree.streams[path] ?? DiskFile(source)
                guard file.stamp == expected else { throw SyncIssue.changed }
                let output = try FileTree.target(path, root: location, create: !installed)
                if alreadyPresent[path] == nil {
                    guard !installed else { throw SyncIssue.changed }
                    try file.copy(to: output)
                }
                let received = try DiskFile(output, expected: file.sha256)
                guard received.size == file.size, received.stamp.moment == file.stamp.moment else {
                    throw ContentError(path, "目标卷未能原样保留文件长度和时间。原位置未改变。")
                }
                verified[path] = received.stamp
                progress(index + 1, paths.count)
                try interrupt(.copied(index + 1))
            }
            func verify(_ destination: URL) throws {
                guard try CloudRelocation.directoryID(parent) == parentID,
                    try CloudRelocation.directoryID(root) == sourceID,
                    try CloudRelocation.directoryID(destination) == change.stagedID,
                    try Tree(stamps: Self.moveStamps(root, staged: false)).matchesStamps(pinned),
                    try Tree(stamps: Self.moveStamps(destination, staged: true)).matchesStamps(verified)
                else { throw SyncIssue.changed }
            }
            try verify(location)
            try interrupt(.verified)
            try Task.checkCancellation()
            if !installed {
                // Atomic directory rename with no replacement, even if another
                // process creates the requested target after preflight.
                #if os(macOS)
                guard renamex_np(stage.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw ContentError(folder, "无法切换到新位置。原资料和已复制的文件均已保留。")
                }
                #else
                try fm.moveItem(at: stage, to: target)
                #endif
            }
            try interrupt(.installed)
            let locationData = try descriptor(target)
            try verify(target)
            try Task.checkCancellation()
            try CloudRelocation.commit(change, root: target, home: home, descriptor: locationData)
            try interrupt(.committed)
            // Harmless if interrupted here. The receipt supersedes the intent.
            try? FileTree.write(nil, path: CloudRelocation.pending, root: home)
            return locationData
        }
    }

    private static func freeBytes(_ parent: URL) throws -> Int64 {
        let values = try FileManager.default.attributesOfFileSystem(forPath: parent.path)
        guard let bytes = values[.systemFreeSize] as? NSNumber else { throw CloudTransportError.disk }
        return bytes.int64Value
    }

    /// Metadata-only repeat scan. This detects directory replacement, source
    /// edits, missing files and unexpected extra files without retaining a second
    /// copy of the whole library or opening symlinks.
    private static func moveStamps(_ directory: URL, staged: Bool) throws -> [String: Stamp] {
        var files = [String: Stamp]()
        var seen = Set<String>()
        func visit(_ parent: URL, prefix: String) throws {
            try FileTree.directory(parent)
            for url in try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                if ContentPath.ignored(name) {
                    if !staged { continue }
                    guard name == ".DS_Store" else { throw SyncIssue.changed }
                    _ = try Stamp.inspect(url)
                    continue
                }
                let path = prefix + name
                try ContentPath.validate(path)
                guard seen.count < ContentPath.maxFiles * 2, seen.insert(ContentPath.key(path)).inserted else {
                    throw SyncIssue.changed
                }
                let meta = try Stamp.inspect(url, allowingDirectory: true)
                if meta.isDirectory { try visit(url, prefix: path + "/") } else { files[path] = meta }
            }
        }
        try visit(directory, prefix: "")
        return files
    }
}
