import Foundation

#if canImport(CryptoKit)
import CryptoKit
import Darwin
#else
import COpenSSL
import Glibc
#endif

/// The SHA-1 prefix and digest here identify Git objects in a SHA-1 repository.
/// Git LFS always authenticates the unprefixed original against its SHA-256 ID.
public enum GitBlobHash {
    static func valid(_ hex: String, length: Int = 40) -> Bool {
        hex.utf8.count == length && hex.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func oid(_ data: Data) -> String {
        var digest = DigestState(git: true)
        digest.append(Data("blob \(data.count)\0".utf8))
        digest.append(data)
        return digest.finish()
    }

    public static func oid(file: URL) throws -> String { try hash(file, git: true) }
    public static func sha256(file: URL) throws -> String { try hash(file, git: false) }

    private static func hash(_ file: URL, git: Bool) throws -> String {
        var digest = DigestState(git: git)
        try read(
            file,
            header: { size in
                if git { digest.append(Data("blob \(size)\0".utf8)) }
            }, consume: { digest.append($0) })
        return digest.finish()
    }

    /// A descriptor pins the selected file throughout the stream. A replaced
    /// directory entry or a changed source invalidates the complete transfer.
    static func read(
        _ file: URL, cancellable: Bool = true, header: (Int) throws -> Void, consume: (Data) throws -> Void
    ) throws {
        if cancellable { try Task.checkCancellation() }
        guard file.isFileURL, (file.host ?? "").isEmpty, file.query == nil, file.fragment == nil,
            let stamp = try? Stamp.inspect(file), stamp.size >= 0
        else { throw CloudTransportError.invalidObject }
        let fd = file.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else { throw CloudTransportError.disk }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            UInt64(info.st_ino) == stamp.inode, UInt64(truncatingIfNeeded: info.st_dev) == stamp.device,
            info.st_size == stamp.size
        else { throw CloudTransportError.invalidObject }
        try header(stamp.size)
        var remaining = stamp.size
        // Reuse one native buffer. FileHandle.read bridges each block through
        // autoreleased NSData on macOS; a multi-GiB synchronous hash can retain
        // all of those objects until its surrounding run loop is drained.
        var block = Data(count: min(remaining, 768 * 1024))
        while remaining > 0 {
            if cancellable { try Task.checkCancellation() }
            let count = block.withUnsafeMutableBytes { bytes -> Int in
                #if canImport(Darwin)
                Darwin.read(fd, bytes.baseAddress, min(remaining, bytes.count))
                #else
                Glibc.read(fd, bytes.baseAddress, min(remaining, bytes.count))
                #endif
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw CloudTransportError.invalidObject }
            #if canImport(ObjectiveC)
            try autoreleasepool { try consume(block.prefix(count)) }
            #else
            try consume(block.prefix(count))
            #endif
            remaining -= count
        }
        guard (try? Stamp.inspect(file)) == stamp else { throw CloudTransportError.invalidObject }
    }

    struct DigestState {
        let git: Bool
        #if canImport(CryptoKit)
        private var sha1 = Insecure.SHA1()
        private var sha256 = SHA256()
        #else
        private var sha1 = SHA_CTX()
        private var sha256 = SHA256_CTX()
        #endif

        init(git: Bool) {
            self.git = git
            #if !canImport(CryptoKit)
            if git { SHA1_Init(&sha1) } else { SHA256_Init(&sha256) }
            #endif
        }

        mutating func append(_ data: Data) {
            #if canImport(CryptoKit)
            if git { sha1.update(data: data) } else { sha256.update(data: data) }
            #else
            data.withUnsafeBytes { bytes in
                if git {
                    _ = SHA1_Update(&sha1, bytes.baseAddress, bytes.count)
                } else {
                    _ = SHA256_Update(&sha256, bytes.baseAddress, bytes.count)
                }
            }
            #endif
        }

        mutating func finish() -> String {
            #if canImport(CryptoKit)
            let bytes = git ? Array(sha1.finalize()) : Array(sha256.finalize())
            #else
            var bytes = [UInt8](repeating: 0, count: git ? 20 : 32)
            if git { SHA1_Final(&bytes, &sha1) } else { SHA256_Final(&bytes, &sha256) }
            #endif
            let alphabet = Array("0123456789abcdef".utf8)
            return String(
                decoding: bytes.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] }, as: UTF8.self)
        }
    }
}
