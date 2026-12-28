import Foundation
import StudyCore
import Testing

@testable import StudyStore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

private struct Barometer {
    static func peak() -> Int64 {
        var usage = rusage()
        #if os(Linux)
        _ = getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
        return Int64(usage.ru_maxrss) * 1024
        #else
        _ = getrusage(RUSAGE_SELF, &usage)
        return Int64(usage.ru_maxrss)
        #endif
    }
    static func seconds(_ start: ContinuousClock.Instant) -> Double {
        let span = start.duration(to: .now).components
        return Double(span.seconds) + Double(span.attoseconds) / 1e18
    }

    static func allocated(_ folder: URL) throws -> Int64 {
        let keys: [URLResourceKey] = [.fileAllocatedSizeKey, .isRegularFileKey]
        let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
        var count: Int64 = 0
        while let file = entries?.nextObject() as? URL {
            let stats = try file.resourceValues(forKeys: Set(keys))
            if stats.isRegularFile == true { count += Int64(stats.fileAllocatedSize ?? 0) }
        }
        return count
    }
}

extension MemoryRemote {
    /// Generate bodies on demand to avoid hiding a gigabyte of fixture memory
    /// in the process collecting peak usage. Each file has independent IDs.
    func synthetic(files: Int, bytes: Int) throws {
        let base = "content/C/U/L/"
        var listing = [String: VaultBlob]()
        var exact = 0
        for (name, data) in [
            VaultManifest.path: try VaultManifest(displayName: "容量验收").encoded(),
            "content/C/review.json": try Header().encoded(),
            "content/C/U/review.json": try Header().encoded(),
            base + "review.json": try Header().encoded(),
        ] {
            let oid = GitBlobHash.oid(data)
            listing[name] = .init(oid: oid, size: Int64(data.count))
            objects[oid] = data
            exact += data.count
        }
        let quota = (bytes - exact) / (files - 4)
        let remainder = (bytes - exact) % (files - 4)
        for i in 0..<(files - 4) {
            let prefix = Data(try Markdown.make(header: Header(title: "第 \(i) 节"), blocks: [(UUID(), "正文")]).utf8)
            let size = quota + (i < remainder ? 1 : 0)
            guard size >= prefix.count else { throw CloudTransportError.capacity }
            let make: @Sendable () -> Data = {
                var result = prefix
                result.append(Data(repeating: 97 + UInt8(i % 26), count: size - prefix.count))
                return result
            }
            let oid = GitBlobHash.oid(make())
            generated[oid] = make
            listing[base + "\(i).md"] = VaultBlob(oid: oid, size: Int64(size))
        }
        let tree = GitBlobHash.oid(Data("benchmark tree".utf8))
        listings[tree] = listing
        current = GitBlobHash.oid(Data("benchmark commit".utf8))
        revisions[current] = .init(oid: current, tree: tree, parents: [], message: "Synthetic baseline")
    }

    func replaceFirstModule() throws {
        let original = try locate(current)
        guard var entries = listings[original.tree], let previous = entries["content/C/U/L/0.md"],
            var data = generated[previous.oid]?()
        else { throw CloudTransportError.invalidObject }
        data[data.count - 1] = 122
        let oid = GitBlobHash.oid(data)
        objects[oid] = data
        entries["content/C/U/L/0.md"] = .init(oid: oid, size: Int64(data.count))
        let tree = GitBlobHash.oid(Data("edit tree".utf8))
        listings[tree] = entries
        let parent = current
        current = GitBlobHash.oid(Data("edit commit".utf8))
        revisions[current] = .init(oid: current, tree: tree, parents: [parent], message: "Edit")
    }
}

struct ScaleEngineTests {
    @Test func actualAppPullSingleEditAndReopen() async throws {
        let env = ProcessInfo.processInfo.environment
        let files = Int(env["REVIEWPLAN_ENGINE_FILES"] ?? "") ?? 100
        let bytes = Int(env["REVIEWPLAN_ENGINE_BYTES"] ?? "") ?? files * 1024
        guard (5...50_000).contains(files), (1024...1 << 30).contains(bytes) else {
            throw CloudTransportError.capacity
        }
        let hub = MemoryRemote(), lab = try Lab(hub)
        try await hub.synthetic(files: files, bytes: bytes)
        let started = ContinuousClock.now
        let plan = try await lab.coordinator.preview(MemoryRemote.repo, branch: "main", options: .init())
        let preview = Barometer.seconds(started)
        #expect(plan.remoteBytes == bytes)
        try await lab.coordinator.connect(plan)
        try await lab.coordinator.synchronize()
        let install = Barometer.seconds(started)
        let initialReads = await hub.reads
        #expect(initialReads == files)
        let saved = try await lab.store.scan()
        let opened = Barometer.seconds(started)
        let count = saved.catalog.identities.count
        #expect(count == 2 * (files - 4) + 3)
        let initialPeak = Barometer.peak()
        let time = ContinuousClock.now
        try await hub.replaceFirstModule()
        try await lab.coordinator.synchronize()
        let changed = try await lab.store.scan()
        let incremental = Barometer.seconds(time)
        let changedReads = await hub.reads - initialReads
        #expect(changedReads == 1)
        #expect(
            changed.catalog.lessons[0].modules.first(where: { $0.path.hasSuffix("/0.md") })?.blocks[0].text.last
                == "z")
        let check = ContinuousClock.now
        try await lab.coordinator.synchronize()
        let unchanged = Barometer.seconds(check)
        let additional = await hub.reads - initialReads - changedReads
        #expect(additional == 0)
        let t = ContinuousClock.now
        let reopened = try await lab.reopen().library.scan()
        let reopen = Barometer.seconds(t)
        #expect(reopened.catalog.identities.count == count)
        #expect(await hub.accepted == 0)
        let peak = Barometer.peak()
        let disk = try Barometer.allocated(lab.home.deletingLastPathComponent())
        print(
            "APP_PULL files=\(files) entities=\(count) gitBytes=\(bytes) preview_s=\(preview) installed_s=\(install) opened_s=\(opened) delta_s=\(incremental) noChange_s=\(unchanged) reopen_s=\(reopen) first_blobs=\(initialReads) edit_blobs=\(changedReads) unchanged_blobs=\(additional) firstPeakBytes=\(initialPeak) peakBytes=\(peak) allocatedBytes=\(disk) http=0"
        )
    }

    @Test func saveWhileNetworkIsWaiting() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let lab = try Lab(hub)
        let lesson = try await lab.seed()
        let payload = String(repeating: "A", count: 100_000)
        try await lab.edit(lesson, payload)
        try await lab.connect()
        let first = try await lab.current()
        try await lab.edit(first, payload + "1")
        let gate = TransferGate()
        await hub.before { await gate.wait() }
        let job = Task { try await lab.coordinator.synchronize() }
        while await !gate.waiting { try await Task.sleep(for: .milliseconds(1)) }
        var samples = [Double]()
        do {
            let module = first.modules[0], block = module.blocks[0]
            var expected = payload + "1"
            for i in 0..<60 {
                let value = String(i % 10) + String(payload.dropFirst())
                let begin = ContinuousClock.now
                _ = try await lab.store.edit(module: module.id, block: block.id, expected: expected, text: value)
                samples.append(Barometer.seconds(begin) * 1000)
                expected = value
            }
        } catch { await gate.resume(); throw error }
        await gate.resume()
        let updated = try await job.value
        #expect(updated.pending.count == samples.count)
        let p95 = samples.sorted()[Int(ceil(0.95 * Double(samples.count))) - 1]
        print("SAVE_100KB samples=\(samples.count) p95_ms=\(p95) raw_ms=\(samples)")
        if ProcessInfo.processInfo.environment["REVIEWPLAN_CHECK_LATENCY"] == "1" { #expect(p95 <= 100) }
    }
}

private actor TransferGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func resume() { continuation?.resume(); continuation = nil }
}

extension ScaleEngineTests {
    /// Exercise the real editor path while the network side holds a pending
    /// compare-and-swap. Leave 128 KiB of headroom to expand a 71 KiB module
    /// to a 100 KB body even in the one-GiB scenario.
    @Test func largeCatalogEditorVersionsSurviveFullRescan() async throws {
        let heavy = ProcessInfo.processInfo.environment["REVIEWPLAN_EDIT_GIB"] == "1"
        let files = heavy ? 15_004 : 275
        let bytes = heavy ? (1 << 30) - (128 << 10) : 1_800_000
        let hub = MemoryRemote(), lab = try Lab(hub)
        try await hub.synthetic(files: files, bytes: bytes)
        try await lab.connect()
        let initial = try await lab.store.scan()
        let doc = try #require(initial.catalog.lessons.first?.modules.first { $0.path.hasSuffix("/0.md") })
        let block = doc.blocks[0]
        let first = String(repeating: "q", count: 100_000)
        _ = try await lab.store.edit(module: doc.id, block: block.id, expected: block.text, text: first)
        let gate = TransferGate()
        await hub.before { await gate.wait() }
        let network = Task { try await lab.coordinator.synchronize() }
        let cutoff = ContinuousClock.now.advanced(by: .seconds(150))
        while await !gate.waiting {
            guard ContinuousClock.now < cutoff else {
                network.cancel()
                throw CloudTransportError.network
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let count = heavy ? 80 : 5
        var expected = first, samples = [Double]()
        var last: Snapshot?
        do {
            for i in 0..<count {
                let marker = String(format: "%04d", i)
                let content = "中文" + marker + String(repeating: "w", count: 100_000 - 6 - marker.utf8.count)
                let start = ContinuousClock.now
                last = try await lab.store.edit(module: doc.id, block: block.id, expected: expected, text: content)
                samples.append(Barometer.seconds(start) * 1000)
                expected = content
            }
        } catch {
            await gate.resume()
            network.cancel()
            throw error
        }
        await gate.resume()
        let pending = try await network.value
        #expect(pending.pending.count == count)
        let snapshot = try #require(last)
        let reopened = try await lab.reopen().library.scan(rebuild: true)
        let key = String(format: "中文%04d", count - 1)
        #expect(reopened.catalog.identities == snapshot.catalog.identities)
        #expect(reopened.fileTimes[doc.path] == snapshot.fileTimes[doc.path])
        #expect(reopened.index.search(key, limit: 1).first?.id == block.id)
        #expect(snapshot.index.search(key, limit: 1).first?.id == block.id)
        #expect(reopened.catalog.lessons.first?.modules.first { $0.id == doc.id }?.blocks.first?.text == expected)
        #expect(initial.catalog.lessons.first?.modules.first { $0.id == doc.id }?.blocks.first?.text == block.text)
        let p95 = samples.sorted()[Int(ceil(Double(samples.count) * 0.95)) - 1]
        print(
            "LARGE_EDIT files=\(files) entities=\(initial.catalog.identities.count) gitBytes=\(bytes) count=\(count) p95_ms=\(p95) peakBytes=\(Barometer.peak()) raw_ms=\(samples)"
        )
        if heavy { #expect(p95 <= 100) }
        let latest = try await lab.reopen().synchronize()
        #expect(latest.pending.isEmpty)
        let published = await hub.visible()["content/" + doc.path] ?? Data()
        #expect(String(decoding: published, as: UTF8.self).contains(expected))
    }

    @Test func largeTargetedEditChecksParentAndExactPriorBody() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        try await hub.synthetic(files: 275, bytes: 2_000_000)
        try await lab.connect()
        let initial = try await lab.store.scan()
        let doc = try #require(initial.catalog.lessons.first?.modules.first)
        let old = doc.blocks[0]
        let other = lab.reopen().library
        _ = try await other.edit(module: doc.id, block: old.id, expected: old.text, text: "other writer")
        await #expect(throws: ContentError.self) {
            try await lab.store.edit(module: doc.id, block: old.id, expected: old.text, text: "wrong version")
        }
        let file = lab.root.appendingPathComponent(doc.path)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("other writer"))
        let parent = file.deletingLastPathComponent().appendingPathComponent("review.json")
        let original = try Data(contentsOf: parent)
        try Data("not complete".utf8).write(to: parent, options: .atomic)
        await #expect(throws: ContentError.self) {
            try await lab.store.edit(module: doc.id, block: old.id, expected: "other writer", text: "wrong parent")
        }
        try original.write(to: parent, options: .atomic)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("other writer"))
        #expect(try await lab.store.cloudSummary().pending.count == 1)
    }
}
