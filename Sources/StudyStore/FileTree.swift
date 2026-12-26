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
struct Stamp: Equatable {
    let size: Int
    let modifiedSeconds: Int
    let modifiedNanos: Int
    let changeSeconds: Int
    let changeNanos: Int
    let inode: UInt64
    let isDirectory: Bool

    static func inspect(_ url: URL, allowingDirectory: Bool = false) throws -> Stamp {
        var info = stat()
        let code = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return lstat(path, &info)
        }
        guard code == 0 else { throw ContentError(url.lastPathComponent, "无法读取文件属性，请检查位置与权限") }
        let type = info.st_mode & mode_t(S_IFMT)
        let directory = type == mode_t(S_IFDIR)
        guard type == mode_t(S_IFREG) || (allowingDirectory && directory) else {
            throw ContentError(url.lastPathComponent, "拒绝链接、设备或非普通文件")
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
            inode: UInt64(info.st_ino), isDirectory: directory)
    }
}

struct Tree {
    var files = Files()
    var stamps = [String: Stamp]()
    var loose = Files()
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

    static func list(_ root: URL, previous: Tree? = nil, includeAll: Bool = false) throws -> Tree {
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
                total += stamp.size
                guard stamp.size > 0 else { throw ContentError(path, "空文件或文件仍在写入") }
                let text = ["md", "txt", "json"].contains(url.pathExtension.lowercased())
                guard stamp.size <= (text && !includeAll ? ContentPath.maxText : ContentPath.maxFile),
                    total <= ContentPath.maxTotal * (includeAll ? 3 : 1)
                else { throw ContentError(path, "资料超过容量上限") }
                let data: Data
                if let previous, previous.stamps[path] == stamp, let bytes = previous.files[path] {
                    data = bytes
                } else {
                    data = try Data(contentsOf: url)
                    guard stamp == (try Stamp.inspect(url)), data.count == stamp.size else {
                        throw ContentError(path, "文件仍在写入，请稍后重新扫描")
                    }
                }
                tree.stamps[path] = stamp
                tree.files[path] = data
            }
        }
        try visit(root, "")
        if includeAll {
            try ContentPath.validateFiles(tree.files, archive: true)
        } else if tree.files.count > ContentPath.maxFiles {
            throw ContentError(root.path, "文件数量超过上限")
        }
        if !includeAll {
            for (path, data) in tree.files {
                let parts = path.components(separatedBy: "/")
                guard parts.last != ContentPath.metadata, !path.contains("/附件/") else { continue }
                let ext = (path as NSString).pathExtension.lowercased()
                let marked = data.starts(with: "<!-- module".utf8)
                if ContentPath.attachmentTypes.contains(ext), !marked {
                    // Only plain documents are loose. A damaged managed document cannot silently get a new ID.
                    if ext == "md", String(decoding: data, as: UTF8.self).contains("<!-- block ") {
                        throw ContentError(path, "文件缺少模块头。请恢复原 UUID。")
                    }
                    tree.loose[path] = data
                    tree.files[path] = nil
                }
            }
        }
        return tree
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
                try fm.createDirectory(
                    at: current, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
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
        guard try Stamp.inspect(file).size <= ContentPath.maxFile else { throw ContentError(path, "文件过大") }
        return try Data(contentsOf: file)
    }

    static func write(_ data: Data?, path: String, root: URL) throws {
        let file = try target(path, root: root, create: data != nil)
        if let data {
            try data.write(to: file, options: .atomic)
        } else if fm.fileExists(atPath: file.path) {
            try fm.removeItem(at: file)
        }
    }

    static func writeNew(_ files: Files, to root: URL) throws {
        for (path, data) in files {
            try Task.checkCancellation()
            let url = try target(path, root: root, create: true)
            try data.write(to: url, options: .withoutOverwriting)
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
