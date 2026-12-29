import Foundation
import StudyCore

#if os(macOS)
import Darwin
#else
import Glibc
#endif

/// The envelope is a single file. Apart from the bounded KDF header, every
/// record, including filenames, lengths, digests and the EOF marker, is sealed.
/// No plaintext staging file is ever created on the destination volume.
enum EncryptedBackup {
    static let maximumFrame = 1 << 20
    #if DEBUG
    /// Synthetic ENOSPC boundary. The shipped application reads the volume.
    @TaskLocal static var availableBytes: Int64?
    #endif
    private static let magic = Data("ReviewPlanBackup\n".utf8)
    private static let end = Data([0])

    private struct Header: Codable {
        let version: Int
        let algorithm: String
        let kdf: String
        let iterations: Int
        let salt: Data

        init(salt: Data) {
            version = 1
            algorithm = "AES-256-GCM"
            kdf = "PBKDF2-HMAC-SHA256"
            iterations = BackupCipher.iterations
            self.salt = salt
        }
    }

    private struct Entry: Codable {
        let path: String
        let length: Int
    }

    private static func create(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CloudTransportError.disk }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func seal(_ inventory: BackupInventory, password: String, to url: URL) throws {
        let contentSize =
            inventory.streams.values.reduce(Int64(0)) { $0 + $1.size }
            + inventory.files.values.reduce(0) { $0 + Int64($1.count) }
        #if DEBUG
        if let availableBytes, availableBytes < contentSize { throw CloudTransportError.disk }
        #endif
        try DiskVaultObjects.checkSpace(contentSize, in: url.deletingLastPathComponent())
        let file = try create(url)
        defer { try? file.close() }
        var random = SystemRandomNumberGenerator()
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &random) })
        let raw = try encode(Header(salt: salt))
        let header = magic + UInt32(raw.count).backupBytes + raw
        var cipher = try BackupCipher(password: password, salt: salt, header: header)
        try file.write(contentsOf: header)
        func writeFrame(_ bytes: Data) throws {
            try Task.checkCancellation()
            let sealed = try cipher.transform(bytes, sealing: true)
            try file.write(contentsOf: UInt32(sealed.count).backupBytes)
            try file.write(contentsOf: sealed)
        }
        for path in inventory.paths.sorted() {
            try ContentPath.validate(path, internalPath: true)
            if let bytes = inventory.files[path] {
                try writeFrame(encode(Entry(path: path, length: bytes.count)))
                var offset = bytes.startIndex
                while offset < bytes.endIndex {
                    let next = min(bytes.endIndex, offset + maximumFrame)
                    try writeFrame(bytes[offset..<next])
                    offset = next
                }
            } else if let stream = inventory.streams[path] {
                guard try Stamp.inspect(stream.url) == stream.stamp else { throw SyncIssue.changed }
                try GitBlobHash.read(
                    stream.url,
                    header: { count in
                        guard count == stream.stamp.size else { throw SyncIssue.changed }
                        try writeFrame(encode(Entry(path: path, length: count)))
                    }, consume: writeFrame)
            } else {
                throw BackupCipher.invalid
            }
        }
        try writeFrame(end)
        try file.synchronize()
        try file.close()
        // Re-read the actual bytes via authenticated decryption. Digesting
        // without extracting avoids a temporary plaintext copy during export.
        let received = try read(url, password: password, extractingTo: nil)
        try inventory.verify(received)
    }

    private static func pooled<T>(_ operation: () throws -> T) rethrows -> T {
        #if os(macOS)
        return try autoreleasepool(invoking: operation)
        #else
        return try operation()
        #endif
    }

    @discardableResult
    static func read(_ url: URL, password: String, extractingTo directory: URL?) throws -> [String: String] {
        let stamp = try Stamp.inspect(url)
        guard stamp.size > magic.count + 4 else { throw BackupCipher.invalid }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CloudTransportError.disk }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            UInt64(info.st_ino) == stamp.inode, UInt64(truncatingIfNeeded: info.st_dev) == stamp.device,
            info.st_size == stamp.size
        else { throw SyncIssue.changed }

        var remaining = stamp.size
        func readExactly(_ count: Int) throws -> Data {
            guard count > 0, count <= remaining else { throw BackupCipher.invalid }
            var buffer = Data()
            while buffer.count < count {
                try Task.checkCancellation()
                guard let chunk = try file.read(upToCount: count - buffer.count), !chunk.isEmpty else {
                    throw BackupCipher.invalid
                }
                buffer.append(chunk)
            }
            remaining -= count
            return buffer
        }
        func length(_ limit: Int) throws -> Int {
            let size = try readExactly(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
            guard size <= limit else { throw BackupCipher.invalid }
            return size
        }
        guard try readExactly(magic.count) == magic else { throw BackupCipher.invalid }
        let raw = try readExactly(length(512))
        guard let header = try? JSONDecoder().decode(Header.self, from: raw),
            header.salt.count == 16, try raw == encode(Header(salt: header.salt))
        else { throw BackupCipher.invalid }
        var cipher = try BackupCipher(
            password: password, salt: header.salt, header: magic + UInt32(raw.count).backupBytes + raw)
        func readFrame() throws -> Data {
            try cipher.transform(readExactly(length(maximumFrame + 16)), sealing: false)
        }

        var seen = Set<String>()
        var received = [String: String]()
        while true {
            let metadata = try pooled(readFrame)
            if metadata == end { break }
            guard metadata.count <= 8192, let entry = try? JSONDecoder().decode(Entry.self, from: metadata),
                try encode(entry) == metadata, entry.length > 0, entry.length <= DiskFile.maximum,
                entry.length <= remaining, seen.count < 3 * ContentPath.maxFiles,
                seen.insert(ContentPath.key(entry.path)).inserted
            else { throw BackupCipher.invalid }
            try ContentPath.validate(entry.path, internalPath: true)
            let output = try directory.map { try create(FileTree.target(entry.path, root: $0, create: true)) }
            defer { try? output?.close() }
            var digest = GitBlobHash.DigestState(git: false)
            var left = entry.length
            while left > 0 {
                try pooled {
                    let bytes = try readFrame()
                    guard bytes.count <= left else { throw BackupCipher.invalid }
                    digest.append(bytes)
                    try output?.write(contentsOf: bytes)
                    left -= bytes.count
                }
            }
            try output?.close()
            received[entry.path] = digest.finish()
        }
        guard remaining == 0, try Stamp.inspect(url) == stamp else { throw BackupCipher.invalid }
        return received
    }
}

/// Held by RestorePlan until cancellation or commit. Source replacement is
/// checked separately because a preview references the private decoded copy.
final class BackupExtraction: Sendable {
    private let scratch: BackupScratch
    var url: URL { scratch.data }
    private let source: URL
    private let stamp: Stamp

    init(source: URL, password: String) throws {
        self.source = source
        stamp = try Stamp.inspect(source)
        scratch = try BackupScratch()
        try DiskVaultObjects.checkSpace(Int64(stamp.size), in: url)
        try EncryptedBackup.read(source, password: password, extractingTo: url)
        try checkSource()
    }

    func checkSource() throws {
        guard try Stamp.inspect(source) == stamp else { throw BackupCipher.invalid }
    }
}
