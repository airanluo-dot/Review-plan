import Foundation
import StudyCore
import Testing

@testable import StudyStore

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Uses actual loose Git-object bytes, one independent file per Markdown
/// module. This is an object-layer measurement, not an HTTP throughput test.
private final class FormatScaleObjects: VaultStampedObjects, @unchecked Sendable {
    let root: URL
    private let lock = NSLock()
    private(set) var reads: Int = 0
    private(set) var bytesRead: Int64 = 0
    private(set) var writes: Int = 0
    private(set) var allocated: Int64 = 0

    init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func inspectionStamp(_ blob: VaultBlob) throws -> Stamp {
        try Stamp.inspect(root.appendingPathComponent(blob.oid))
    }

    func read(_ blob: VaultBlob) throws -> Data {
        let data = try Data(contentsOf: root.appendingPathComponent(blob.oid))
        lock.withLock {
            reads += 1; bytesRead += Int64(data.count)
        }
        return data
    }

    func store(_ data: Data) throws -> VaultBlob {
        let oid = GitBlobHash.oid(data)
        let path = root.appendingPathComponent(oid)
        if !FileManager.default.fileExists(atPath: path.path) {
            try data.write(to: path, options: .withoutOverwriting)
            let size = try path.resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize ?? data.count
            lock.withLock {
                writes += 1; allocated += Int64(size)
            }
        }
        return .init(oid: oid, size: Int64(data.count))
    }
}

struct VaultScaleTests {
    private func peakRSS() -> Int64 {
        var usage = rusage()
        #if canImport(Darwin)
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return -1 }
        return Int64(usage.ru_maxrss)
        #else
        guard getrusage(Int32(RUSAGE_SELF.rawValue), &usage) == 0 else { return -1 }
        return Int64(usage.ru_maxrss) * 1024
        #endif
    }

    @Test func boundedLogicalInventoryAndSingleEdit() throws {
        let full = ProcessInfo.processInfo.environment["REVIEWPLAN_VAULT_GIB"] == "1"
        let modules = full ? 15_000 : 96
        let total: Int64 = full ? (1 << 30) : 524_288
        let work = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/format-scale-\(UUID())")
        let store = try FormatScaleObjects(root: work)
        defer { try? FileManager.default.removeItem(at: work) }
        var budget = VaultBudget()
        budget.maxGitBytes = total
        let format = VaultFormat(objects: store, budget: budget)
        let clock = ContinuousClock()
        let start = clock.now
        var snapshot = VaultSnapshot()
        snapshot.files[VaultManifest.path] = try store.store(VaultManifest(displayName: "规模测试").encoded())
        let root = "content/C/U/L/"
        for path in ["content/C/", "content/C/U/", root] {
            snapshot.files[path + "review.json"] = try store.store(Header().encoded())
        }
        let metadata = snapshot.files.values.reduce(Int64(0)) { $0 + $1.size }
        let unit = Int((total - metadata) / Int64(modules))
        let extra = Int((total - metadata) % Int64(modules))
        for number in 0..<modules {
            let header = Header(title: "模块 \(number + 1)")
            var data = Data(try Markdown.make(header: header, blocks: [(UUID(), "")]).utf8)
            let target = unit + (number < extra ? 1 : 0)
            data.append(Data(repeating: 97 + UInt8(number % 26), count: target - data.count))
            snapshot.files[root + "\(number).md"] = try store.store(data)
        }
        let files = store.writes
        let staged = clock.now
        let index = try format.validate(snapshot)
        let inspected = clock.now
        #expect(index.entities.count == modules * 2 + 3)
        #expect(index.fileCount == modules + 4)
        #expect(index.gitBytes == total)
        #expect(index.attachments.isEmpty)
        let reads = store.reads
        var local = snapshot
        let path = root + "0.md"
        let previous = try #require(local.files[path])
        var replacement = try store.read(previous)
        replacement[replacement.endIndex - 1] = 122
        local.files[path] = try store.store(replacement)
        let merged = try format.merge(base: snapshot, local: local, remote: snapshot, remoteCommit: VaultTestKit.h1)
        let completed = clock.now
        #expect(merged.conflicts.isEmpty)
        #expect(merged.candidate == local && merged.working == local)
        #expect(store.writes - files == 1)
        let editReads = store.reads - reads, bytesRead = store.bytesRead
        #expect(editReads <= 16)
        let diskUsage = store.allocated
        var excess = merged.candidate
        excess.files["inbox/extra.txt"] = try store.store(Data([65]))
        #expect(throws: CloudTransportError.capacity) { try format.validate(excess) }
        if full {
            print(
                "VAULT_FORMAT_BENCH entities=\(index.entities.count) files=\(index.fileCount) gitBytes=\(index.gitBytes) stagedObjects=\(files) allocated=\(diskUsage) initialReads=\(reads) editReads=\(editReads) diskReadBytes=\(bytesRead) httpRequests=0 peakRSS=\(peakRSS()) create=\(start.duration(to: staged)) inspect=\(staged.duration(to: inspected)) editMerge=\(inspected.duration(to: completed))"
            )
        }
    }
}
