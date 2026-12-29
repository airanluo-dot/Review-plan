import Foundation
import StudyCore

#if canImport(CryptoKit)
import Darwin
import CryptoKit
#else
import Glibc
import COpenSSL
#endif

public typealias Files = [String: Data]

public enum Digest {
    public static func of(_ bytes: Data) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: bytes)
        #else
        var digest = [UInt8](repeating: 0, count: Int(SHA256_DIGEST_LENGTH))
        _ = bytes.withUnsafeBytes { SHA256($0.bindMemory(to: UInt8.self).baseAddress, bytes.count, &digest) }
        #endif
        let table = Array("0123456789abcdef".utf8)
        var result = [UInt8]()
        result.reserveCapacity(64)
        for byte in digest {
            result.append(table[Int(byte >> 4)])
            result.append(table[Int(byte & 15)])
        }
        return String(decoding: result, as: UTF8.self)
    }
}

/// Use the native, non-following stat rather than a cached Foundation URL value.
/// The ctime catches in-place edits that preserve byte count and mtime.
struct Stamp: Equatable, Codable, Sendable {
    let size: Int
    let modifiedSeconds: Int
    let modifiedNanos: Int
    let changeSeconds: Int
    let changeNanos: Int
    let device: UInt64
    let inode: UInt64
    let isDirectory: Bool

    static func inspect(_ url: URL, allowingDirectory: Bool = false) throws -> Stamp {
        var info = stat()
        let code = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return lstat(path, &info)
        }
        guard code == 0 else { throw ContentError(url.lastPathComponent, "无法读取文件属性，请检查位置与权限") }
        return try checked(info, name: url.lastPathComponent, allowingDirectory: allowingDirectory)
    }

    static func listed(_ path: String, name: String) throws -> Stamp {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw ContentError(name, "文件已移动或无法读取，请重新检查。") }
        return try checked(info, name: name, allowingDirectory: true)
    }

    private static func checked(_ info: stat, name: String, allowingDirectory: Bool) throws -> Stamp {
        let type = info.st_mode & mode_t(S_IFMT)
        let directory = type == mode_t(S_IFDIR)
        guard type == mode_t(S_IFREG) || (allowingDirectory && directory) else {
            throw ContentError(name, "拒绝链接、设备或非普通文件")
        }
        #if os(Linux)
        let modified = info.st_mtim
        let changed = info.st_ctim
        #else
        let modified = info.st_mtimespec
        let changed = info.st_ctimespec
        #endif
        return Stamp(
            size: Int(info.st_size), modifiedSeconds: modified.tv_sec, modifiedNanos: modified.tv_nsec,
            changeSeconds: changed.tv_sec, changeNanos: changed.tv_nsec,
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino), isDirectory: directory)
    }
}

struct Tree {
    var files = Files()
    var stamps = [String: Stamp]()
    var loose = Files()
    var virtual = [String: CloudAsset]()
    var streams = [String: DiskFile]()
    var verifiedModules = [String: StudyModule]()
    var pagedVersions = [String: VaultBlob]()
    var unknownOriginalTimes = Set<String>()

    /// Swift string equality deliberately treats canonical Unicode variants
    /// as equivalent. File URLs can still point to distinct on-disk entries.
    func matchesStamps(_ expected: [String: Stamp]) -> Bool {
        guard stamps.count == expected.count else { return false }
        return stamps.allSatisfy { path, stamp in
            guard let i = expected.index(forKey: path) else { return false }
            return expected[i].value == stamp && expected[i].key.utf8.elementsEqual(path.utf8)
        }
    }

    /// The directory walk has freshly validated every path, file type, size
    /// and stamp. Supply a delta only when the entire managed path set is
    /// byte-for-byte unchanged and all changes are existing module bodies.
    func documentChanges(since old: Tree) throws -> Files? {
        guard files.count == old.files.count else { return nil }
        var changes = Files()
        for (path, value) in files {
            try Task.checkCancellation()
            guard let index = old.files.index(forKey: path),
                old.files[index].key.utf8.elementsEqual(path.utf8)
            else { return nil }
            if old.stamps[path] == stamps[path] || old.files[index].value == value { continue }
            guard path.lowercased().hasSuffix(".md"), path.split(separator: "/").count == 4 else { return nil }
            changes[path] = value
        }
        return changes
    }
}

public enum FileTree {
    static let fm = FileManager.default
    static func directory(_ url: URL) throws {
        let type = try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeDirectory else { throw ContentError(url.path, "请选择普通文件夹，不能是符号链接") }
    }

    static func ensure(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try directory(url)
    }

    /// Open only a local regular file, pinned by descriptor, and check the
    /// directory entry again after reading. Never map a mutable file into memory.
    public static func readFile(_ url: URL, limit: Int = ContentPath.maxFile) throws -> Data {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw ContentError(url.lastPathComponent, "只允许读取本地文件")
        }
        return try bytes(url, matching: Stamp.inspect(url), limit: limit, cancellable: true)
    }

    static func bytes(_ url: URL, matching stamp: Stamp, limit: Int, cancellable: Bool) throws -> Data {
        let name = url.lastPathComponent
        guard stamp.size >= 0, stamp.size <= min(limit, ContentPath.maxFile) else {
            throw ContentError(name, "文件过大")
        }
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { throw ContentError(name, "无法读取原件，请检查目录授权及文件权限") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            UInt64(info.st_ino) == stamp.inode, UInt64(truncatingIfNeeded: info.st_dev) == stamp.device,
            info.st_size == stamp.size
        else {
            throw ContentError(name, "原件已更换，请重新扫描")
        }
        var result = Data(count: stamp.size)
        try result.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                if cancellable { try Task.checkCancellation() }
                let count = pread(
                    fd, buffer.baseAddress!.advanced(by: offset),
                    min(buffer.count - offset, 1 << 20), off_t(offset))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ContentError(name, "文件被截断，请检查原件") }
                offset += count
            }
        }
        guard try Stamp.inspect(url) == stamp else { throw ContentError(name, "文件仍在修改，请稍后重新扫描") }
        return result
    }

    static func list(
        _ root: URL, previous: Tree? = nil, includeAll: Bool = false, streaming: Bool = false,
        importing: Bool = false, pageStore: DiskVaultObjects? = nil
    ) throws -> Tree {
        try directory(root)
        var tree = Tree()
        var total = 0
        var visited = 0
        var seen = Set<String>()
        func visit(_ directory: URL, _ prefix: String) throws {
            let children = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for url in children {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                if !includeAll && ContentPath.ignored(name) { continue }
                if includeAll && name == ".DS_Store" { continue }
                let path = prefix + name
                try ContentPath.validate(path, internalPath: includeAll)
                visited += 1
                guard visited <= ContentPath.maxFiles * (includeAll ? 6 : 2),
                    seen.insert(ContentPath.key(path)).inserted
                else {
                    throw ContentError(path, "目录过大或文件名冲突")
                }
                let stamp = try Stamp.inspect(url, allowingDirectory: true)
                if stamp.isDirectory {
                    try visit(url, path + "/")
                    continue
                }
                if streaming
                    && ImportBatch.stream(path, size: stamp.size, importing: importing, archive: includeAll)
                {
                    tree.stamps[path] = stamp
                    if let file = previous?.streams[path], file.stamp == stamp,
                        file.url.path.utf8.elementsEqual(url.path.utf8)
                    {
                        tree.streams[path] = file
                    } else {
                        let file = try DiskFile(url)
                        if !includeAll || !LearningMedia.validPath(path) {
                            try file.validateAttachment(path: path)
                        }
                        tree.streams[path] = file
                    }
                    continue
                }
                total += stamp.size
                guard stamp.size > 0 else { throw ContentError(path, "空文件或文件仍在写入") }
                let text = ["md", "txt", "json"].contains(url.pathExtension.lowercased())
                guard stamp.size <= (text && !includeAll ? ContentPath.maxText : ContentPath.maxFile),
                    total <= ContentPath.maxTotal * (includeAll ? 3 : 1)
                else { throw ContentError(path, "资料超过容量上限") }
                tree.stamps[path] = stamp
                if !includeAll, let previous, previous.stamps[path] == stamp,
                    let index = previous.stamps.index(forKey: path),
                    previous.stamps[index].key.utf8.elementsEqual(path.utf8)
                {
                    if let bytes = previous.files[path] {
                        tree.files[path] = bytes
                        tree.verifiedModules[path] = previous.verifiedModules[path]
                        tree.pagedVersions[path] = previous.pagedVersions[path]
                        continue
                    }
                    if let bytes = previous.loose[path] { tree.loose[path] = bytes; continue }
                }
                let data = try bytes(url, matching: stamp, limit: ContentPath.maxFile, cancellable: true)
                if let pageStore, total > 12 << 20, data.count >= 8 << 10,
                    path.split(separator: "/").count == 4, path.lowercased().hasSuffix(".md"),
                    data.starts(with: "<!-- module ".utf8)
                {
                    let ref = try pageStore.store(data)
                    let page = try pageStore.page(for: ref, verified: true)
                    let module = try pageStore.pagedModule(data, page: page, path: path)
                    tree.files[path] = page
                    tree.pagedVersions[path] = ref
                    tree.verifiedModules[path] = module
                } else if !includeAll, try isLoose(path, data: data) {
                    tree.loose[path] = data
                } else {
                    tree.files[path] = data
                }
            }
        }
        try visit(root, "")
        if includeAll {
            guard tree.stamps.count <= 3 * ContentPath.maxFiles else { throw CloudTransportError.capacity }
            try ContentPath.validateFiles(tree.files, archive: true)
        } else if tree.stamps.count > ContentPath.maxFiles {
            throw ContentError(root.path, "文件数量超过上限")
        }
        return tree
    }

    // A loose original is opaque until explicitly adopted. Classification must
    // agree between scanning and restore, even if a media decoder rejects it.
    static func isLoose(_ path: String, data: Data) throws -> Bool {
        let parts = path.components(separatedBy: "/")
        let ext = (path as NSString).pathExtension.lowercased()
        guard !parts.contains(where: ContentPath.ignored), parts.last != ContentPath.metadata,
            !(parts.count >= 5 && parts[3] == "附件"),
            ContentPath.attachmentTypes.contains(ext), !data.starts(with: "<!-- module".utf8)
        else { return false }
        if ext == "md", String(decoding: data, as: UTF8.self).contains("<!-- block ") {
            throw ContentError(path, "文件缺少模块头。请恢复原 UUID。")
        }
        return true
    }

    /// Standalone validation never creates a Library, lock, page cache or
    /// personal record. Originals are streamed and validated before their
    /// logical paths are allowed to satisfy content v1 references.
    public static func catalog(_ root: URL) throws -> Catalog {
        let tree = try list(root, streaming: true)
        let all = try tree.files.merging(tree.loose) { _, _ in throw CloudTransportError.invalidObject }
        let catalog = try Catalog(files: all, logicalAttachments: Set(tree.streams.keys))
        for file in tree.streams.values {
            try Task.checkCancellation()
            guard try Stamp.inspect(file.url) == file.stamp else { throw CloudTransportError.invalidObject }
        }
        return catalog
    }

    public static func read(_ root: URL) throws -> Files {
        let tree = try list(root)
        return tree.files.merging(tree.loose) { left, _ in left }
    }

    /// Every component must be a real directory. Never follow an existing link, even on rollback.
    static func target(_ path: String, root: URL, create: Bool = false) throws -> URL {
        try ContentPath.validate(path, internalPath: true)
        try directory(root)
        let parts = path.components(separatedBy: "/")
        var current = root
        for part in parts.dropLast() {
            current.appendPathComponent(part, isDirectory: true)
            if create && !fm.fileExists(atPath: current.path) {
                // Multiple verified blobs may share a fan-out directory.
                // EEXIST is safe only after confirming a real directory below.
                guard mkdir(current.path, 0o700) == 0 || errno == EEXIST else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                try directory(current)
            }
            if fm.fileExists(atPath: current.path) { try directory(current) }
        }
        current.appendPathComponent(parts.last!)
        if let attrs = try? fm.attributesOfItem(atPath: current.path),
            attrs[.type] as? FileAttributeType != .typeRegular
        {
            throw ContentError(path, "目标不是普通文件，已停止写入")
        }
        return current
    }

    static func value(_ path: String, root: URL) throws -> Data? {
        let file = try target(path, root: root)
        guard fm.fileExists(atPath: file.path) else { return nil }
        // Journal recovery must finish even if the initiating task was cancelled.
        return try bytes(file, matching: Stamp.inspect(file), limit: ContentPath.maxFile, cancellable: false)
    }

    static func write(_ data: Data?, path: String, root: URL, time: FileMoment? = nil) throws {
        let file = try target(path, root: root, create: data != nil)
        if let data, let time {
            let temp = file.deletingLastPathComponent().appendingPathComponent(".review-write-\(UUID())")
            try data.write(to: temp, options: .withoutOverwriting)
            defer { try? fm.removeItem(at: temp) }
            try time.install(on: temp)
            guard rename(temp.path, file.path) == 0 else {
                throw ContentError(path, "无法提交副本，请检查文件权限")
            }
        } else if let data {
            try data.write(to: file, options: .atomic)
        } else if fm.fileExists(atPath: file.path) {
            try fm.removeItem(at: file)
        }
    }

    static func writeNew(_ files: Files, to root: URL, times: FileMoments = [:]) throws {
        for (path, data) in files {
            try Task.checkCancellation()
            let url = try target(path, root: root, create: true)
            try data.write(to: url, options: .withoutOverwriting)
            try times[path]?.install(on: url)
        }
    }

    static func disjoint(_ a: URL, _ b: URL) throws {
        let x = ContentPath.key(a.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
        let y = ContentPath.key(b.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
        guard !x.hasPrefix(y), !y.hasPrefix(x) else {
            throw ContentError(a.path, "私人目录、备份和资料库必须彼此分离")
        }
    }
}
