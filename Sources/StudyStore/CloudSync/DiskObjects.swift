import Foundation
import StudyCore

#if os(Linux)
import Glibc
#else
import Darwin
import CoreGraphics
import ImageIO
#endif

/// A pinned version, never a URL accepted from a remote JSON record. Stamps are
/// rechecked on both ends of a stream, including when copying across volumes.
struct DiskFile: Equatable, Sendable {
    static let threshold = 4 << 20
    static let maximum = 5 << 30
    let url: URL
    let stamp: Stamp
    let sha256: String

    var size: Int64 { Int64(stamp.size) }

    init(_ url: URL, expected: String? = nil, cancellable: Bool = true) throws {
        let stamp = try Stamp.inspect(url)
        guard stamp.size <= Self.maximum else { throw CloudTransportError.capacity }
        let digest = try Self.stream(url, matching: stamp, into: nil, cancellable: cancellable)
        guard expected == nil || expected == digest else { throw CloudTransportError.invalidObject }
        self.url = url
        self.stamp = stamp
        self.sha256 = digest
    }

    private static func stream(
        _ source: URL, matching stamp: Stamp, into target: FileHandle?, cancellable: Bool
    ) throws -> String {
        guard source.isFileURL, (source.host ?? "").isEmpty, source.query == nil, source.fragment == nil,
            stamp.size >= 0, stamp.size <= maximum
        else { throw CloudTransportError.invalidObject }
        var sha = GitBlobHash.DigestState(git: false)
        try GitBlobHash.read(
            source, cancellable: cancellable,
            header: { size in
                guard size == stamp.size else { throw CloudTransportError.invalidObject }
            },
            consume: { bytes in
                sha.append(bytes)
                try target?.write(contentsOf: bytes)
            })
        guard try Stamp.inspect(source) == stamp else { throw CloudTransportError.invalidObject }
        return sha.finish()
    }

    func copy(
        to destination: URL, time: FileMoment? = nil, cancellable: Bool = true,
        replacing expected: Stamp? = nil
    ) throws {
        let parent = destination.deletingLastPathComponent()
        try FileTree.directory(parent)
        let temporary = parent.appendingPathComponent(".review-write-\(UUID())")
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CloudTransportError.disk }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? FileManager.default.removeItem(at: temporary) }
        guard try Self.stream(url, matching: stamp, into: output, cancellable: cancellable) == sha256 else {
            throw CloudTransportError.invalidObject
        }
        try output.synchronize()
        try output.close()
        try (time ?? stamp.moment).install(on: temporary)
        if let expected {
            guard try Stamp.inspect(destination) == expected, rename(temporary.path, destination.path) == 0 else {
                throw ContentError(destination.lastPathComponent, "原件已变化，已停止写入。请刷新后重新核对。")
            }
        } else {
            // No replacement is permitted for a file created by an external
            // writer after the preflight.
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    func validateAttachment(path: String) throws {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ContentPath.attachmentTypes.contains(ext), size > 0, try Stamp.inspect(url) == stamp else {
            throw ContentError(path, "附件为空、类型不支持或正在修改。")
        }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CloudTransportError.disk }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let header = try file.read(upToCount: 32) ?? Data()
        let valid: Bool
        switch ext {
        case "txt", "md":
            var carry = Data()
            try GitBlobHash.read(
                url,
                header: { count in
                    guard count == stamp.size else { throw CloudTransportError.invalidObject }
                },
                consume: { chunk in
                    // At most three bytes can belong to a scalar split across
                    // reads. Validate all preceding bytes with strict UTF-8.
                    let bytes = carry.isEmpty ? chunk : carry + chunk
                    guard !bytes.contains(0) else { throw ContentError(path, "文本含非法空字符") }
                    var cut = bytes.endIndex
                    if let start = bytes.suffix(4).lastIndex(where: { $0 & 0xc0 != 0x80 }) {
                        let lead = bytes[start]
                        let expected = lead < 128 ? 1 : (lead < 224 ? 2 : (lead < 240 ? 3 : 4))
                        if bytes.endIndex - start < expected { cut = start }
                    }
                    guard String(data: bytes[..<cut], encoding: .utf8) != nil else {
                        throw ContentError(path, "请使用 UTF-8 编码的附件")
                    }
                    carry = Data(bytes[cut...])
                })
            valid = carry.isEmpty
        case "pdf":
            try file.seek(toOffset: UInt64(max(0, stamp.size - 4096)))
            let tail = try file.read(upToCount: 4096) ?? Data()
            valid =
                header.starts(with: "%PDF-".utf8) && tail.range(of: Data("%%EOF".utf8)) != nil
                && tail.range(of: Data("startxref".utf8)) != nil
        case "jpg", "jpeg": valid = header.starts(with: [0xff, 0xd8, 0xff])
        case "png": valid = header.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        case "gif": valid = header.starts(with: "GIF8".utf8)
        case "webp": valid = header.dropFirst(8).starts(with: "WEBP".utf8)
        case "heic", "heif", "m4a": valid = header.dropFirst(4).starts(with: "ftyp".utf8)
        case "tif", "tiff": valid = header.starts(with: [73, 73, 42, 0]) || header.starts(with: [77, 77, 0, 42])
        case "wav": valid = header.starts(with: "RIFF".utf8) && header.dropFirst(8).starts(with: "WAVE".utf8)
        case "caf": valid = header.starts(with: "caff".utf8)
        default: valid = true
        }
        guard valid else { throw ContentError(path, "附件损坏或格式与扩展名不符") }
        #if os(macOS)
        if ext == "pdf" {
            guard let pdf = CGPDFDocument(url as CFURL), pdf.isEncrypted || pdf.numberOfPages > 0 else {
                throw ContentError(path, "无法读取 PDF 文档结构")
            }
        } else if ["png", "jpeg", "jpg", "tiff", "tif", "gif", "heif", "heic", "webp"].contains(ext) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let image = CGImageSourceCreateWithURL(url as CFURL, options), CGImageSourceGetCount(image) > 0,
                let info = CGImageSourceCopyPropertiesAtIndex(image, 0, options) as? [CFString: Any],
                let w = (info[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                let h = (info[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                (1...65536).contains(w), (1...65536).contains(h), w * h <= 268435456
            else { throw ContentError(path, "图片结构损坏或像素总数过大") }
        }
        #endif
        guard try Stamp.inspect(url) == stamp else { throw CloudTransportError.invalidObject }
    }
}

/// The only durable handles in batches are verified object IDs, never absolute
/// file paths or signed transfer URLs. Snapshots are cheap dictionaries of refs.
struct DiskVaultObjects: VaultObjects {
    #if DEBUG
    /// Used only by the local interruption fixture. No external input
    /// or failure injection is accepted by the shipped application.
    @TaskLocal static var writeBoundary: (@Sendable (String) -> Void)?
    #endif
    let home: URL
    let namespace: UUID
    private var prefix: String { "Cloud/Data/" + namespace.uuidString.lowercased() + "/" }
    var fm: FileManager { .default }

    func url(_ blob: VaultBlob, create: Bool = false) throws -> URL {
        guard GitBlobHash.valid(blob.oid), blob.size >= 0, blob.size <= ContentPath.maxFile else {
            throw CloudTransportError.invalidObject
        }
        return try keyedURL(blob.oid, kind: "Objects", create: create)
    }

    func original(_ oid: String, create: Bool = false) throws -> URL {
        guard GitBlobHash.valid(oid, length: 64) else { throw CloudTransportError.invalidObject }
        return try keyedURL(oid, kind: "Originals", create: create)
    }

    func temporary(_ id: UUID = UUID()) throws -> URL {
        try FileTree.target(prefix + "Staging/\(id.uuidString.lowercased())", root: home, create: true)
    }

    func checkSpace(_ count: Int64) throws {
        try Self.checkSpace(count, in: home)
    }

    static func checkSpace(_ count: Int64, in directory: URL) throws {
        let space = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard count >= 0, let free = (space[.systemFreeSize] as? NSNumber)?.int64Value,
            free - (16 << 20) >= count
        else { throw CloudTransportError.disk }
    }

    func has(_ blob: VaultBlob, verify: Bool = true) throws -> Bool {
        let file = try url(blob)
        guard fm.fileExists(atPath: file.path), try Stamp.inspect(file).size == blob.size else { return false }
        if !verify { return true }
        return try GitBlobHash.oid(file: file) == blob.oid
    }

    func read(_ blob: VaultBlob) throws -> Data {
        let bytes = try FileTree.readFile(url(blob), limit: Int(blob.size))
        guard bytes.count == blob.size, GitBlobHash.oid(bytes) == blob.oid else {
            throw CloudTransportError.invalidObject
        }
        return bytes
    }

    func store(_ data: Data) throws -> VaultBlob {
        let ref = VaultBlob(oid: GitBlobHash.oid(data), size: Int64(data.count))
        if try !has(ref) {
            let destination = try url(ref, create: true)
            try data.write(to: destination, options: .atomic)
            #if DEBUG
            Self.writeBoundary?("object")
            #endif
        }
        return ref
    }

    /// Small in-memory attachments use the identical storage decision as
    /// streamed ones. An LFS original never becomes a Git upload candidate
    /// simply because its size fits in the editor's memory budget.
    func stage(_ data: Data, lfs: Bool) throws -> VaultBlob {
        guard lfs else { return try store(data) }
        let digest = Digest.of(data)
        let size = Int64(data.count)
        let destination = try original(digest, create: true)
        if fm.fileExists(atPath: destination.path) {
            guard try Stamp.inspect(destination).size == data.count,
                try GitBlobHash.sha256(file: destination) == digest
            else { throw CloudTransportError.invalidObject }
        } else {
            try checkSpace(size)
            try data.write(to: destination, options: .atomic)
            #if DEBUG
            Self.writeBoundary?("lfs")
            #endif
        }
        return try store(LFSPointer(oid: digest, size: size).data)
    }

    func stage(_ file: DiskFile, lfs: Bool) throws -> VaultBlob {
        let ref: VaultBlob
        let destination: URL
        if lfs {
            ref = try store(LFSPointer(oid: file.sha256, size: file.size).data)
            destination = try original(file.sha256, create: true)
        } else {
            ref = VaultBlob(oid: try GitBlobHash.oid(file: file.url), size: file.size)
            destination = try url(ref, create: true)
        }
        if fm.fileExists(atPath: destination.path) {
            guard try GitBlobHash.sha256(file: destination) == file.sha256 else {
                throw CloudTransportError.invalidObject
            }
        } else {
            try checkSpace(file.size)
            try file.copy(to: destination)
            #if DEBUG
            Self.writeBoundary?(lfs ? "lfs" : "git-original")
            #endif
        }
        return ref
    }

    func install(_ temporary: URL, as blob: VaultBlob) throws {
        guard try Stamp.inspect(temporary).size == blob.size, try GitBlobHash.oid(file: temporary) == blob.oid
        else {
            throw CloudTransportError.invalidObject
        }
        let destination = try url(blob, create: true)
        guard rename(temporary.path, destination.path) == 0 else { throw CloudTransportError.disk }
        #if DEBUG
        Self.writeBoundary?("imported")
        #endif
    }
}

extension DiskVaultObjects {
    /// All variable components here are UUIDs or validated hex digests.
    /// Use non-following stat for every directory, including EEXIST races.
    private func keyedURL(_ digest: String, kind: String, create: Bool) throws -> URL {
        var path = home.path
        var status = stat()
        guard lstat(path, &status) == 0 && status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { throw CloudTransportError.disk }
        for component in ["Cloud", "Data", namespace.uuidString.lowercased(), kind, String(digest.prefix(2))] {
            path += "/" + component
            if lstat(path, &status) != 0 {
                guard errno == ENOENT else { throw CloudTransportError.disk }
                if !create { continue }
                guard mkdir(path, 0o700) == 0 || errno == EEXIST, lstat(path, &status) == 0 else {
                    throw CloudTransportError.disk
                }
            }
            guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw CloudTransportError.disk }
        }
        path += "/" + digest
        if lstat(path, &status) == 0 {
            guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), status.st_nlink == 1 else {
                throw CloudTransportError.disk
            }
        } else if errno != ENOENT {
            throw CloudTransportError.disk
        }
        return URL(fileURLWithPath: path, isDirectory: false)
    }

    /// Map only the verified, immutable object store. The mutable content root
    /// is read through a pinned descriptor. Replacing an object always uses a
    /// new inode so a previously issued snapshot stays valid.
    func page(for blob: VaultBlob, verified: Bool = false) throws -> Data {
        if blob.size < 8192 { return try read(blob) }
        let file = try url(blob)
        let proof = try Stamp.inspect(file)
        if !verified, try GitBlobHash.oid(file: file) != blob.oid { throw CloudTransportError.invalidObject }
        let fd = open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CloudTransportError.disk }
        defer { close(fd) }
        var info = stat()
        let length = Int(blob.size)
        guard fstat(fd, &info) == 0, info.st_size == length, info.st_nlink == 1,
            UInt64(info.st_ino) == proof.inode, UInt64(truncatingIfNeeded: info.st_dev) == proof.device,
            try Stamp.inspect(file) == proof,
            info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            let start = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0),
            start != MAP_FAILED
        else { throw CloudTransportError.disk }
        let bytes = Data(bytesNoCopy: start, count: length, deallocator: .unmap)
        // Keep a cold mapping. Hashing the entire mapping here or eagerly
        // folding its text would fault every page back into the catalog.
        _ = madvise(start, length, MADV_RANDOM)
        return bytes
    }
}

extension DiskVaultObjects {
    func pagedModule(_ data: Data, page: Data, path: String) throws -> StudyModule {
        try boundedFileWork {
            guard let string = String(data: data, encoding: .utf8) else {
                throw ContentError(path, "需要 UTF-8 Markdown")
            }
            return try Markdown.parse(string, at: path).holdingPage(page)
        }
    }
}

@inline(__always)
func boundedFileWork<T>(_ work: () throws -> T) rethrows -> T {
    #if canImport(ObjectiveC)
    try autoreleasepool(invoking: work)
    #else
    try work()
    #endif
}
