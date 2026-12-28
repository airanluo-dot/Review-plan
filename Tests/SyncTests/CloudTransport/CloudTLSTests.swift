#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import StudyStore

private struct LocalTransfer {
    private struct Server: Decodable {
        struct Item: Decodable {
            let oid: String
            let size: Int64
            let git: String
        }
        let port: Int
        let large: Item
        let small: Item
        let tail: Item
        let prefix: Item
    }
    let root: URL
    let port: Int
    let large, small, tail, prefix: LFSPointer
    let git: String
    let folder: URL
    let output: URL

    init(_ mode: String) throws {
        let path = try #require(ProcessInfo.processInfo.environment["REVIEWPLAN_LOCAL_LFS_FIXTURE"])
        let root = URL(fileURLWithPath: path)
        self.root = root
        let data = try Data(contentsOf: root.appendingPathComponent("session.json"))
        let server = try JSONDecoder().decode(Server.self, from: data)
        port = server.port
        small = try LFSPointer(oid: server.small.oid, size: server.small.size)
        large = try LFSPointer(oid: server.large.oid, size: server.large.size)
        tail = try LFSPointer(oid: server.tail.oid, size: server.tail.size)
        prefix = try LFSPointer(oid: server.prefix.oid, size: server.prefix.size)
        git = server.small.git
        folder = root.appendingPathComponent(mode)
        try FileTree.ensure(folder)
        output = folder.appendingPathComponent("download")
    }

    func client(_ mode: String) throws -> GitHubCloud {
        RPFixture.client(try FixtureTLSWire(root: root, port: port, scenario: mode))
    }

    func download(_ mode: String, original: LFSPointer? = nil) async throws {
        try await client(mode).downloadLFS(RPFixture.repo, branch: "main", pointer: original ?? small, to: output)
        #expect(try GitBlobHash.sha256(file: output) == (original ?? small).oid)
    }

    func stats(_ mode: String) -> [String: Int64] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("stats-\(mode).json")) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: Int64].self, from: data)) ?? [:]
    }

    func waitForStats(_ mode: String, until ready: ([String: Int64]) -> Bool) async throws -> [String: Int64] {
        for _ in 0..<300 {
            let counts = stats(mode)
            if ready(counts) { return counts }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CloudTransportError.network
    }
}

private var fixtureReady: Bool { ProcessInfo.processInfo.environment["REVIEWPLAN_LOCAL_LFS_FIXTURE"] != nil }

@Suite(.serialized, .enabled(if: fixtureReady))
struct CloudTLSTests {
    typealias F = RPFixture

    private func context(_ run: LocalTransfer, name: String) -> DownloadOwner {
        DownloadOwner(
            profile: "transport", libraryID: name, userID: 42, bindingID: UUID(),
            base: run.root.appendingPathComponent("history"))
    }

    private func waitForRows(
        _ owner: DownloadOwner, line: Int = #line, until ready: ([DownloadJob]) -> Bool
    ) async throws -> [DownloadJob] {
        for _ in 0..<500 {
            let rows = try await DownloadHistory.shared.page(owner: owner).entries
            if ready(rows) { return rows }
            try await Task.sleep(for: .milliseconds(10))
        }
        let snapshot = try await DownloadHistory.shared.page(owner: owner)
        let rows = snapshot.entries.map {
            "\($0.state) / \($0.metrics.stage) / \($0.metrics.received) / \($0.metrics.activeConnections)"
        }
        let transfers = await DownloadBudget.shared.transfers.activeCount
        let slots = await DownloadBudget.shared.connections.activeCount
        print(
            "TLS_ROWS_TIMEOUT testLine=\(line) activeTransfers=\(transfers) activeConnections=\(slots) states=\(rows)"
        )
        throw DownloadJobError.busy
    }

    private func job(
        _ owner: DownloadOwner, client: GitHubCloud, original: LFSPointer, to output: URL
    ) -> Task<Void, Error> {
        Task {
            try await DownloadOwner.$current.withValue(owner) {
                try await client.downloadLFS(F.repo, branch: "main", pointer: original, to: output)
            }
        }
    }

    private func configure(speed: Int = 0, connections: Int = 4, automatic: Bool = false) async throws {
        var limits = DownloadSettings()
        limits.automatic = automatic
        limits.files = 2
        limits.connections = connections
        limits.speedMiB = speed
        try await DownloadBudget.shared.configure(limits)
    }

    @Test func realTLSConcurrentRangesAndGitBlob() async throws {
        try await configure()
        for mode in ["parallel", "git"] {
            let run = try LocalTransfer(mode)
            if mode == "git" {
                try await run.client(mode).downloadBlob(F.repo, oid: run.git, size: run.small.size, to: run.output)
                #expect(try GitBlobHash.oid(file: run.output) == run.git)
            } else {
                try await run.download(mode)
            }
            let counts = try await run.waitForStats(mode) { $0["active"] == 0 }
            #expect((2...4).contains(counts["peak", default: 0]))
            #expect(counts["probe"] == 1)
            #expect(counts["part", default: 0] >= 2)
            #expect(counts["transferred"] == run.small.size + 1)
            #expect(counts["validatorFailure"] == nil && counts["authFailure"] == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: run.folder.path) == ["download"])
            print(
                "fixture \(mode): bytes=\(run.small.size) parallel=\(counts["peak"] ?? -1) parts=\(counts["part"] ?? -1)"
            )
        }
    }

    @Test func concurrentSameObjectUsesOneBatchAndSupportsIndependentDestinations() async throws {
        try await configure()
        let mode = "same-flight"
        let run = try LocalTransfer(mode)
        let client = try run.client(mode)
        let owner = context(run, name: mode)
        let alternate = run.folder.appendingPathComponent("alternate")
        let protected = run.folder.appendingPathComponent("occupied")
        let stopped = run.folder.appendingPathComponent("stopped")
        let survivor = run.folder.appendingPathComponent("survivor")
        let first = job(owner, client: client, original: run.small, to: run.output)
        defer { first.cancel() }
        _ = try await run.waitForStats(mode) { ($0["firstChunk"] ?? 0) >= 2 }
        let destinations = [alternate, alternate, protected, stopped, survivor]
        let followers = destinations.map { job(owner, client: client, original: run.small, to: $0) }
        defer { for task in followers { task.cancel() } }
        try await Task.sleep(for: .milliseconds(60))
        // The first caller is also cancellable. Staging must stay alive for
        // the other callers and installation must respect a newly taken name.
        first.cancel()
        followers[3].cancel()
        try F.item.write(to: protected, options: .withoutOverwriting)
        for task in [first, followers[3]] {
            do {
                try await task.value
                Issue.record("Cancelled coalesced subscriber completed")
            } catch is CancellationError {}
        }
        for index in [0, 1, 4] { try await followers[index].value }
        await F.requiredError(.disk) { try await followers[2].value }
        for url in [alternate, survivor] { #expect(try GitBlobHash.sha256(file: url) == run.small.oid) }
        #expect(try Stamp.inspect(alternate).inode != Stamp.inspect(survivor).inode)
        #expect(try Data(contentsOf: protected) == F.item)
        let installed = try FileManager.default.contentsOfDirectory(atPath: run.folder.path).sorted()
        #expect(installed == ["alternate", "occupied", "survivor"])
        let rows = try await DownloadHistory.shared.page(owner: owner)
        #expect(rows.entries.count == 1 && rows.entries.first?.state == .completed)
        let stats = try await run.waitForStats(mode) { $0["active"] == 0 }
        #expect(stats["batch"] == 1 && stats["probe"] == 1)
        #expect(stats["transferred"] == run.small.size + 1)
        #expect(await DownloadBudget.shared.transfers.activeCount == 0)
        print("fixture same-object: subscribers=6 cancelled=2 occupied=1 success=3 outputs=2 batch=1 probe=1")
    }

    @Test(arguments: ["pause-lease", "pause-ordered"])
    func pausingTwoObjectsFreesBothAccountSlotsAndReplacesExpiredActions(_ mode: String) async throws {
        try await configure(connections: 8)
        let run = try LocalTransfer(mode)
        let client = try run.client(mode)
        let owner = context(run, name: mode), next = context(run, name: "separate-" + mode)
        let sibling = run.folder.appendingPathComponent("sibling")
        let other = run.root.appendingPathComponent("separate-" + mode, isDirectory: true)
        try FileTree.ensure(other)
        let third = other.appendingPathComponent("third")
        let left = job(owner, client: client, original: run.small, to: run.output)
        let right = job(owner, client: client, original: run.tail, to: sibling)
        defer { left.cancel(); right.cancel() }
        let initial = try await waitForRows(owner) { rows in
            rows.count == 2 && rows.allSatisfy { $0.state == .running && $0.metrics.received > 0 }
        }
        print("TLS_PAUSE running=\(initial.map { $0.metrics.received })")
        for row in initial { try await DownloadHistory.shared.pause(row.id, owner: owner) }
        let paused = try await waitForRows(owner) { rows in
            rows.count == 2 && rows.allSatisfy { $0.state == .paused && $0.metrics.activeConnections == 0 }
        }
        _ = try await run.waitForStats(mode) { $0["active"] == 0 }
        print("TLS_PAUSE drained=\(paused.map { $0.metrics.activeConnections })")
        let flag = run.root.appendingPathComponent(mode + "-old-grants-revoked")
        try Data().write(to: flag)
        defer { _ = unlink(flag.path) }
        // Same credentials, different vault, identical object. The paused
        // job must neither consume the two account permits nor serve bytes.
        let independent = job(next, client: client, original: run.small, to: third)
        defer { independent.cancel() }
        _ = try await waitForRows(next) { $0.first?.state.terminal == true }
        try await independent.value
        print("TLS_PAUSE separateVaultFinished=true")
        #expect(try GitBlobHash.sha256(file: third) == run.small.oid)
        #expect(run.stats(mode)["batch"] == 3)
        try await Task.sleep(for: .milliseconds(1_050))
        for row in paused { #expect(try await DownloadHistory.shared.resume(row.id, owner: owner)) }
        try await left.value
        try await right.value
        let stats = try await run.waitForStats(mode) { $0["active"] == 0 }
        #expect(stats["batch"] == 5 && stats["probe"] == 5)
        #expect(stats["staleGrant"] == nil && stats["authFailure"] == nil && stats["invalidLease"] == nil)
        #expect(try GitBlobHash.sha256(file: run.output) == run.small.oid)
        #expect(try GitBlobHash.sha256(file: sibling) == run.tail.oid)
        let completed = try await DownloadHistory.shared.page(owner: owner)
        #expect(completed.entries.count == 2 && completed.entries.allSatisfy { $0.state == .completed })
        #expect(Set(completed.entries.map(\.id)) == Set(initial.map(\.id)))
        #expect(await DownloadBudget.shared.transfers.activeCount == 0)
        #expect(await DownloadBudget.shared.connections.activeCount == 0)
        print("fixture pause: paused=2 independent=1 grants=5 stale=0 completed=3")
    }

    @Test func aggregateLimitIncludesTwoTransfersAndCancelsAQueuedThird() async throws {
        try await configure(speed: 6, connections: 3)
        let mode = "aggregate"
        let run = try LocalTransfer(mode)
        let client = try run.client(mode)
        let owner = context(run, name: mode), next = context(run, name: "queued")
        let sibling = run.folder.appendingPathComponent("sibling")
        let third = run.folder.appendingPathComponent("withdrawn")
        let start = ContinuousClock.now
        let left = job(owner, client: client, original: run.small, to: run.output)
        let right = job(owner, client: client, original: run.tail, to: sibling)
        defer { left.cancel(); right.cancel() }
        _ = try await run.waitForStats(mode) { $0["batch"] == 2 && ($0["part"] ?? 0) >= 2 }
        let waiting = job(next, client: client, original: run.tail, to: third)
        defer { waiting.cancel() }
        _ = try await waitForRows(next) { $0.first?.metrics.stage == .queued }
        #expect(await DownloadBudget.shared.transfers.activeCount == 2)
        // A separately configured scheduler must not toggle the global
        // URLSession backpressure switch or reset the global token bucket.
        try await DownloadBudget().configure(DownloadSettings())
        try await configure(speed: 6, connections: 3)
        waiting.cancel()
        do {
            try await waiting.value
            Issue.record("Cancelled queued job was admitted")
        } catch is CancellationError {}
        do {
            try await left.value
            try await right.value
        } catch {
            try await configure()
            throw error
        }
        let elapsed = start.duration(to: .now)
        try await configure()
        let stats = try await run.waitForStats(mode) { $0["active"] == 0 }
        #expect(stats["batch"] == 2 && stats["probe"] == 2)
        #expect(stats["peak", default: 0] <= 3)
        #expect(elapsed >= .milliseconds(4_500) && elapsed < .seconds(20))
        #expect(!FileManager.default.fileExists(atPath: third.path))
        #expect(try GitBlobHash.sha256(file: run.output) == run.small.oid)
        #expect(try GitBlobHash.sha256(file: sibling) == run.tail.oid)
        #expect(await DownloadBudget.shared.transfers.activeCount == 0)
        #expect(await DownloadBudget.shared.connections.activeCount == 0)
        print(
            "fixture aggregate: bytes=\(run.small.size + run.tail.size) speed=6 MiB/s peak=\(stats["peak"] ?? -1) queued-cancel=1 elapsed=\(elapsed)"
        )
    }

    @Test func sequentialPrefixResumesWithFreshProbeAndRejectsAmbiguousWholeResponses() async throws {
        try await configure()
        let run = try LocalTransfer("prefix")
        let task = Task { try await run.download("prefix", original: run.prefix) }
        defer { task.cancel() }
        _ = try await run.waitForStats("prefix") { $0["firstChunk"] == 1 }
        try await Task.sleep(for: .milliseconds(115))
        task.cancel()
        do {
            try await task.value
            Issue.record("Interrupted short file was published")
        } catch is CancellationError {}
        let journal = run.folder.appendingPathComponent(".review-\(run.prefix.oid).ranges/identity.json")
        let data = try Data(contentsOf: journal)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let written = try #require(json["written"] as? Int64)
        #expect(written > 0 && written < run.prefix.size)
        #expect(run.stats("prefix")["probe"] == nil && run.stats("prefix")["full"] == 1)
        #expect(!FileManager.default.fileExists(atPath: run.output.path))
        try await run.download("prefixAgain", original: run.prefix)
        let resumed = try await run.waitForStats("prefixAgain") { $0["active"] == 0 }
        #expect(resumed["probe"] == 1 && resumed["transferred"] == run.prefix.size - written + 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: run.folder.path) == ["download"])
        for mode in ["whole-range", "whole-encoding"] {
            let invalid = try LocalTransfer(mode)
            await F.requiredError(.invalidObject) { try await invalid.download(mode, original: invalid.prefix) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: invalid.folder.path).isEmpty)
        }
        print(
            "fixture sequential: size=\(run.prefix.size) retained=\(written) resumed=\(run.prefix.size - written) probe=1 malformed=2"
        )
    }

    @Test func cancelResumeAfterReopeningWithoutAnySignedParameterOnDisk() async throws {
        try await configure()
        let run = try LocalTransfer("cancel")
        let download = Task { try await run.download("cancel") }
        _ = try await run.waitForStats("cancel") { ($0["firstChunk"] ?? 0) >= 2 }
        try await Task.sleep(for: .milliseconds(120))
        download.cancel()
        do {
            try await download.value
            Issue.record("An interrupted transfer reported success")
        } catch is CancellationError {}
        #expect(!FileManager.default.fileExists(atPath: run.output.path))
        let journal = run.folder.appendingPathComponent(".review-\(run.small.oid).ranges/identity.json")
        let data = try Data(contentsOf: journal)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let written = try #require(json["written"] as? Int64)
        #expect(written > 0 && written < run.small.size)
        let text = String(decoding: data, as: UTF8.self)
        #expect(
            !text.contains("lease") && !text.contains("github") && !text.contains("Scoped")
                && !text.contains(F.token))
        try await LocalTransfer("cancel").download("resume")
        let counts = try await run.waitForStats("resume") { $0["active"] == 0 }
        #expect(counts["transferred"] == run.small.size - written + 1)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        print("fixture resume: retained=\(written) remaining=\(run.small.size - written) probe=1")
    }

    @Test func invalidRangesOrChangedValidatorsFallBackToWholeBytes() async throws {
        try await configure()
        for mode in ["ignored", "wrongRange", "weak", "etag"] {
            let run = try LocalTransfer(mode)
            try await run.download(mode)
            let counts = try await run.waitForStats(mode) { $0["active"] == 0 }
            #expect(counts["full", default: 0] >= 1)
            if mode == "ignored" { #expect(counts["full"] == 1) }
            if mode == "etag" { #expect(counts["part", default: 0] > 0) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: run.folder.path) == ["download"])
        }
    }

    @Test func expiredActionDisconnectedStreamRetryAndRateLimit() async throws {
        try await configure()
        let expired = try LocalTransfer("expired")
        try await expired.download("expired")
        #expect(expired.stats("expired")["batch"] == 2)
        #expect(expired.stats("expired")["expired"] == 1)
        let interruption = try LocalTransfer("interrupt")
        try await interruption.download("interrupt")
        #expect(interruption.stats("interrupt")["dropped"] == 1)
        #expect(interruption.stats("interrupt")["part", default: 0] > 4)
        let redirect = try LocalTransfer("redirect")
        await F.requiredError(.unsafeRoute) { try await redirect.download("redirect") }
        #expect(redirect.stats("redirect")["redirected"] == 1)
        #expect(!FileManager.default.fileExists(atPath: redirect.output.path))
        let limited = try LocalTransfer("limited")
        let client = try limited.client("limited")
        let lower = Date().addingTimeInterval(115)
        for _ in 0...1 {
            do {
                try await client.downloadLFS(F.repo, branch: "main", pointer: limited.small, to: limited.output)
                Issue.record("An HTTP 429 bypassed the account cooldown")
            } catch CloudTransportError.rateLimited(let until) { #expect(until >= lower) }
        }
        #expect(limited.stats("limited")["limited"] == 1)
        #expect(!FileManager.default.fileExists(atPath: limited.output.path))
    }

    @Test func sameOriginRedirectsCannotReplayBearerBasicOrSignedPartHeaders() async throws {
        try await configure()
        for mode in ["redirect-git", "redirect-batch", "redirect-part"] {
            let run = try LocalTransfer(mode)
            await F.requiredError(.unsafeRoute) { try await run.download(mode) }
            let stats = run.stats(mode)
            #expect(stats["redirected", default: 0] > 0)
            #expect(run.stats("blocked").isEmpty)
            #expect(!FileManager.default.fileExists(atPath: run.output.path))
            #expect(await DownloadBudget.shared.transfers.activeCount == 0)
            #expect(await DownloadBudget.shared.connections.activeCount == 0)
        }
        print("fixture redirects: bearer=302 basic=308 signed-part=307 followed=0")
    }

    @Test func corruptionNeverInstallsAndGlobalBandwidthShapesTheStream() async throws {
        try await configure()
        let corrupt = try LocalTransfer("corrupt")
        await F.requiredError(.invalidObject) { try await corrupt.download("corrupt") }
        #expect(!FileManager.default.fileExists(atPath: corrupt.output.path))
        try await configure(speed: 4)
        let run = try LocalTransfer("speed")
        let start = ContinuousClock.now
        do { try await run.download("speed") } catch { try await configure(); throw error }
        let elapsed = start.duration(to: .now)
        try await configure()
        #expect(elapsed >= .seconds(2))
        print("fixture speed: 4 MiB/s, elapsed=\(elapsed)")
    }

    @Test func windowsTailTakeoverAndAutomaticBurstRecovery() async throws {
        try await configure(automatic: true)
        let tail = try LocalTransfer("tail")
        let start = ContinuousClock.now
        try await tail.download("tail", original: tail.tail)
        let elapsed = start.duration(to: .now)
        let count = try await tail.waitForStats("tail") { $0["active"] == 0 }
        #expect(count["tails"] == 2)
        #expect(count["resumedAt", default: 0] >= tail.tail.size - 131072)
        #expect(elapsed < .seconds(10))
        print("fixture tail: resumed at \(count["resumedAt"] ?? -1)/\(tail.tail.size), elapsed=\(elapsed)")
        let burst = try LocalTransfer("burst")
        try await burst.download("burst", original: burst.tail)
        let stats = try await burst.waitForStats("burst") { $0["active"] == 0 }
        #expect(stats["rejected", default: 0] > 0)
        #expect(await DownloadBudget.shared.connections.activeCount == 0)
        #expect(await DownloadBudget.shared.transfers.activeCount == 0)
        try await configure(connections: 1)
        #expect(await DownloadBudget.shared.connections.configuredLimit == 1)
        print("fixture burst: throttled \(stats["rejected"] ?? 0) times, all leases returned")
    }

    @Test func liveLimitExpansionAndCancelWhileBandwidthThrottled() async throws {
        try await configure(connections: 1)
        let expanded = try LocalTransfer("expand")
        let first = Task { try await expanded.download("expand") }
        _ = try await expanded.waitForStats("expand") { $0["firstChunk"] == 1 }
        try await configure(connections: 8)
        try await first.value
        let after = try await expanded.waitForStats("expand") { $0["active"] == 0 }
        #expect(after["peak", default: 0] > 1)
        #expect(after["disconnected", default: 0] > 0)
        try await configure(speed: 1)
        let cancelled = try LocalTransfer("speedCancel")
        let second = Task { try await cancelled.download("speedCancel") }
        _ = try await cancelled.waitForStats("speedCancel") { ($0["firstChunk"] ?? 0) >= 2 }
        try await Task.sleep(for: .milliseconds(125))
        let start = ContinuousClock.now
        second.cancel()
        do {
            try await second.value
            Issue.record("A cancelled bandwidth waiter completed")
        } catch is CancellationError {}
        let duration = start.duration(to: .now)
        #expect(duration < .seconds(1))
        #expect(!FileManager.default.fileExists(atPath: cancelled.output.path))
        #expect(await DownloadBudget.shared.connections.activeCount == 0)
        #expect(await DownloadBudget.shared.transfers.activeCount == 0)
        try await configure()
        print("fixture expansion: peak=\(after["peak"] ?? -1), throttled cancellation=\(duration)")
    }

    @Test func nativeOriginalUploadVerifyDownloadAndCLIFixture() async throws {
        try await configure()
        let run = try LocalTransfer("large")
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw CloudTransportError.invalidResponse }
        func sample(_ phase: String) {
            var measurement = rusage()
            if getrusage(RUSAGE_SELF, &measurement) == 0 {
                print("fixture large \(phase) process peak bytes: \(measurement.ru_maxrss)")
            }
        }
        let before = usage.ru_maxrss
        let original = run.root.appendingPathComponent("original.dat")
        let client = try run.client("large")
        let start = ContinuousClock.now
        let prepared = try await client.uploadLFS(F.repo, branch: "main", pointer: run.large, file: original)
        sample("upload")
        #expect(prepared == .verifyCompleted)
        let repeated = try await client.uploadLFS(F.repo, branch: "main", pointer: run.large, file: original)
        sample("repeat")
        #expect(repeated == .alreadyPresent)
        let context = DownloadOwner(
            profile: "transport", libraryID: "fixture", userID: 42,
            bindingID: UUID(), base: run.root.appendingPathComponent("history"))
        try await DownloadOwner.$current.withValue(context) {
            try await run.download("large", original: run.large)
        }
        let page = try await DownloadHistory().page(owner: context)
        #expect(page.entries.count == 1 && page.entries.first?.state == .completed)
        #expect(page.entries.first?.metrics.received == run.large.size)
        let record = try #require(page.entries.first)
        let row = context.directory.appendingPathComponent(record.id.uuidString.lowercased() + ".json")
        let text = String(decoding: try Data(contentsOf: row), as: UTF8.self)
        for secret in [F.token, "lease=", "Scoped", "github-cloud", "Authorization"] {
            #expect(!text.contains(secret))
        }
        sample("download")
        #expect(try GitBlobHash.sha256(file: original) == run.large.oid)
        let counts = try await run.waitForStats("large") { $0["active"] == 0 }
        #expect(counts["uploaded"] == run.large.size)
        #expect(counts["put"] == 1 && counts["verify"] == 1 && counts["batch"] == 3)
        #expect(counts["covered"] == run.large.size)
        #expect(counts["wireBytes", default: 0] >= run.large.size + 1)
        print(
            "fixture wire bytes=\(counts["wireBytes"] ?? -1) unique=\(counts["covered"] ?? -1) retired=\(counts["disconnected"] ?? 0)"
        )
        #expect(counts["authFailure"] == nil)
        try run.large.data.write(to: run.root.appendingPathComponent("native.pointer"))
        let file = "资料/附件/原件 [a]*?.dat"
        try LFSAttributes.merging(Data("*.md text eol=lf\n".utf8), paths: [file])
            .write(to: run.root.appendingPathComponent("native.gitattributes"))
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw CloudTransportError.invalidResponse }
        print(
            "fixture large process peak bytes: before=\(before) after=\(usage.ru_maxrss) grow=\(usage.ru_maxrss - before)"
        )
        print("fixture large: bytes=\(run.large.size) elapsed=\(start.duration(to: .now)) batch=3 put=1 verify=1")
    }
}

@Suite(.enabled(if: fixtureReady && ProcessInfo.processInfo.environment["REVIEWPLAN_CLI_ROUNDTRIP"] == "1"))
struct CloudCLIImportTests {
    @Test func nativeDownloadOfOfficialGitLFSPush() async throws {
        let run = try LocalTransfer("nativeCLI")
        let data = try Data(contentsOf: run.root.appendingPathComponent("cli.pointer"))
        let pointer = try LFSPointer(data: data)
        try await run.download("nativeCLI", original: pointer)
        #expect(try GitBlobHash.sha256(file: run.root.appendingPathComponent("cli-original.dat")) == pointer.oid)
        #expect(run.stats("cli")["authFailure"] == nil)
        #expect(run.stats("cli")["put"] == 1 && run.stats("cli")["verify"] == 1)
        #expect(run.stats("nativeCLI")["authFailure"] == nil)
        print("fixture CLI round trip: bytes=\(pointer.size) hash matched")
    }
}
#endif
