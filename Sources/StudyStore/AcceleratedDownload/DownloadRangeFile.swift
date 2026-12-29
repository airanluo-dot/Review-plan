// Adapted from DropSpace RangeDownloadFile and VerifiedDownloadAssembly.
// Copyright 2026 Airan Luo, Apache-2.0. See Docs/Sync/ThirdParty.
import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// No URL or header is persisted. Refreshing a signed action can continue
/// only for the same object, length, provider scope and strong validator.
struct DownloadRangeFile: Sendable {
    private struct Receipt: Codable {
        let version: Int
        let identity: String
        let written: Int64
        let missing: [HTTPByteRange]
        let device: UInt64
        let inode: UInt64
        let spans: [DownloadRangeProof]

        func plan(length: Int64) -> DownloadRangePlan? {
            guard version == 2, GitBlobHash.valid(identity, length: 64), spans.count <= 4_096,
                let plan = try? DownloadRangeProof.plan(length: length, spans: spans),
                plan.missing == missing, plan.written == written
            else { return nil }
            return plan
        }
    }

    private static func readReceipt(_ files: DownloadFiles) throws -> Receipt? {
        // Reject links and non-files before deciding whether a bad checkpoint
        // can be replaced. A truncated or oversized receipt cannot pin a job.
        guard let size = try files.size(files.identity), size < 1 << 20,
            let data = try files.read(files.identity, maximum: 1 << 20)
        else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: data)
    }

    static func retainsData(_ files: DownloadFiles) throws -> Bool {
        try files.check(files.ranges)
        guard FileManager.default.fileExists(atPath: files.ranges.path) else { return false }
        let names = try FileManager.default.contentsOfDirectory(atPath: files.ranges.path)
        guard names.allSatisfy({ ["body.bin", "identity.json"].contains($0) }) else { return true }
        guard let size = try files.size(files.body) else { return false }
        guard let receipt = try readReceipt(files), let plan = receipt.plan(length: size)
        else { return true }
        return plan.written > 0
    }
    let files: DownloadFiles
    let handle: FileHandle
    let plan: DownloadRangePlan
    private let identity: String
    private let device: UInt64
    private let inode: UInt64
    private let proofs: DownloadRangeProofs

    init(files: DownloadFiles, oid: String, etag: String, length: Int64, source: String = "") throws {
        guard (1...5 << 30).contains(length) else { throw CloudTransportError.invalidObject }
        self.files = files
        try files.prepareRanges()
        let identity = Digest.of(Data("ReviewPlan/2\n\(oid)\n\(length)\n\(etag)\n\(source)".utf8))
        self.identity = identity
        var retained = [DownloadRangeProof]()
        if let old = try Self.readReceipt(files), old.identity == identity,
            try files.size(files.body) == length, let disk = try? Stamp.inspect(files.body),
            old.inode == disk.inode, old.device == disk.device, old.plan(length: length) != nil
        {
            retained = try DownloadRangeProof.verified(old.spans, files: files, stamp: disk)
            // A highly fragmented damaged checkpoint can safely start over.
            if (try? DownloadRangeProof.plan(length: length, spans: retained)) == nil { retained.removeAll() }
        }
        if retained.isEmpty {
            try files.remove(files.identity)
            try files.remove(files.body)
        }
        plan = try DownloadRangeProof.plan(length: length, spans: retained)
        proofs = DownloadRangeProofs(retained)
        try files.requireSpace(length - plan.written)
        handle = try files.open(files.body, updating: true)
        try handle.truncate(atOffset: UInt64(length))
        let stamp = try Stamp.inspect(files.body)
        device = stamp.device
        inode = stamp.inode
        try save(plan.missing)
    }

    func write(_ bytes: Data, at position: Int64) throws {
        guard position >= 0, bytes.count <= plan.length - position else { throw CloudTransportError.invalidObject }
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = pwrite(
                    handle.fileDescriptor, raw.baseAddress!.advanced(by: offset),
                    raw.count - offset, off_t(position + Int64(offset)))
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw CloudTransportError.disk }
                offset += written
            }
        }
        try proofs.append(bytes, at: position)
    }

    func save(_ missing: [HTTPByteRange], cancellable: Bool = true) throws {
        let progress = try DownloadRangePlan(length: plan.length, missing: missing)
        // Writers may have advanced since the scheduler sampled its counters.
        // Persist exactly the spans whose pwrite and hash have both completed.
        let spans = proofs.snapshot()
        let checkpoint = try DownloadRangeProof.plan(length: plan.length, spans: spans)
        guard checkpoint.written >= progress.written else { throw CloudTransportError.invalidObject }
        try handle.synchronize()
        try files.write(
            Receipt(
                version: 2, identity: identity, written: checkpoint.written,
                missing: checkpoint.missing, device: device, inode: inode, spans: spans), to: files.identity,
            cancellable: cancellable)
    }

    func finish(to output: URL, oid: String, git: Bool) throws {
        try finishVerified(to: output, expected: (oid, git))
    }

    /// A user-entered link has no trusted Git or LFS object ID. Its verified
    /// length and tag protect assembly; publication separately hashes the file.
    func finishPublic(to output: URL) throws {
        try finishVerified(to: output, expected: nil)
    }

    private func finishVerified(to output: URL, expected: (String, Bool)?) throws {
        try save([])
        try handle.close()
        let stamp = try Stamp.inspect(files.body)
        guard stamp.inode == inode, stamp.device == device, try files.size(files.body) == plan.length
        else { throw CloudTransportError.invalidObject }
        if let (oid, git) = expected {
            guard try (git ? GitBlobHash.oid(file: files.body) : GitBlobHash.sha256(file: files.body)) == oid,
                try Stamp.inspect(files.body) == stamp
            else { throw CloudTransportError.invalidObject }
        } else {
            let spans = proofs.snapshot()
            guard try DownloadRangeProof.verified(spans, files: files, stamp: stamp).count == spans.count
            else { throw CloudTransportError.invalidObject }
        }
        try Task.checkCancellation()
        #if canImport(Darwin)
        guard renamex_np(files.body.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw CloudTransportError.disk
        }
        #else
        try FileManager.default.linkItem(at: files.body, to: output)
        try FileManager.default.removeItem(at: files.body)
        #endif
    }
}
