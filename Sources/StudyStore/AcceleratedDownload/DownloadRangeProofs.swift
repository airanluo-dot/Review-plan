import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A checkpoint records digests of bytes received from the validated responses,
/// not digests first computed from the (possibly changed) file on restart.
/// Each retained span has its own proof so a bad span can be fetched alone.
struct DownloadRangeProof: Codable, Sendable {
    let from: Int64
    let end: Int64  // exclusive
    let sha256: String

    static func plan(length: Int64, spans: [Self]) throws -> DownloadRangePlan {
        var position: Int64 = 0
        var holes = [HTTPByteRange]()
        for span in spans {
            guard position <= span.from, span.from < span.end, span.end <= length,
                GitBlobHash.valid(span.sha256, length: 64)
            else { throw CloudTransportError.invalidObject }
            if position < span.from { holes.append(.init(from: position, to: span.from - 1)) }
            position = span.end
        }
        if position < length { holes.append(.init(from: position, to: length - 1)) }
        return try DownloadRangePlan(length: length, missing: holes)
    }

    /// The caller validates all offsets before reading. Pin the descriptor for
    /// this scan and refuse a file whose directory entry changes during it.
    static func verified(_ spans: [Self], files: DownloadFiles, stamp: Stamp) throws -> [Self] {
        let file = try files.open(files.body, reading: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, UInt64(info.st_ino) == stamp.inode,
            UInt64(truncatingIfNeeded: info.st_dev) == stamp.device, info.st_size == stamp.size
        else { throw CloudTransportError.invalidObject }
        var block = Data(count: min(768 << 10, stamp.size))
        var verified = [Self]()
        for span in spans {
            var digest = GitBlobHash.DigestState(git: false)
            var offset = span.from
            while offset < span.end {
                try Task.checkCancellation()
                let count = block.withUnsafeMutableBytes { bytes in
                    pread(file.fileDescriptor, bytes.baseAddress, min(bytes.count, Int(span.end - offset)), off_t(offset))
                }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw CloudTransportError.disk }
                digest.append(block.prefix(count))
                offset += Int64(count)
            }
            if digest.finish() == span.sha256 { verified.append(span) }
        }
        guard try Stamp.inspect(files.body) == stamp else { throw CloudTransportError.invalidObject }
        return verified
    }
}

/// Running hashes cover non-overlapping, sequentially written spans. Copying
/// the digest state for a periodic checkpoint never finalizes a live writer.
final class DownloadRangeProofs: @unchecked Sendable {
    private struct Active {
        let from: Int64
        var digest = GitBlobHash.DigestState(git: false)
    }
    private let retained: [DownloadRangeProof]
    private let lock = NSLock()
    private var writing = [Int64: Active]()

    init(_ retained: [DownloadRangeProof]) {
        self.retained = retained
    }

    func append(_ data: Data, at offset: Int64) throws {
        guard !data.isEmpty else { return }
        try lock.withLock {
            let end = offset + Int64(data.count)
            guard writing[end] == nil else { throw CloudTransportError.invalidObject }
            var span = writing.removeValue(forKey: offset) ?? Active(from: offset)
            span.digest.append(data)
            writing[end] = span
        }
    }

    func snapshot() -> [DownloadRangeProof] {
        let active = lock.withLock { writing }
        var spans = retained
        for (end, span) in active {
            var digest = span.digest
            spans.append(DownloadRangeProof(from: span.from, end: end, sha256: digest.finish()))
        }
        return spans.sorted { $0.from < $1.from }
    }
}
