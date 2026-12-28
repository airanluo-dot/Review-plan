#if os(macOS)
import Foundation
import Network
import Testing
@testable import StudyStore

private final class DirectFixture: @unchecked Sendable {
    enum Mode {
        case full, ranged, prefix, chunked, redirect, noLogin, malformed, truncated, unavailable, unavailablePart
    }
    let bytes: Data
    let mode: Mode
    let delay: Int
    private let lock = NSLock()
    private var calls = [String]()

    init(_ mode: Mode = .full, length: Int = 4_399, delay: Int = 0, byte: UInt8 = 0x61) {
        self.mode = mode
        bytes = Data(repeating: byte, count: length)
        self.delay = delay
    }

    var requests: [String] { lock.withLock { calls } }
    func service(_ history: DownloadHistory) -> PublicDownloads {
        PublicDownloads(history: history) { [self] link in
            PublicHTTPDownload(link: link) { Stream(server: self) }
        }
    }

    func reply(_ request: Data) throws -> Data {
        let text = String(decoding: request, as: UTF8.self)
        lock.withLock { calls.append(text) }
        guard text.hasPrefix("GET /"), text.contains("\r\nHost: files.example.com\r\n"),
            text.contains("Accept-Encoding: identity"), !text.contains("Authorization:"),
            !text.contains("Cookie:"), !text.contains("Referer:")
        else { throw DownloadJobError.unsafeURL }
        let header = text.components(separatedBy: "\r\n").first { $0.hasPrefix("Range: bytes=") }
        func message(_ status: Int, _ fields: String, _ body: Data = Data()) -> Data {
            Data("HTTP/1.1 \(status) Test\r\n\(fields)\r\n\r\n".utf8) + body
        }
        switch mode {
        case .full:
            return message(
                200, "Content-Length: \(bytes.count)\r\nContent-Disposition: attachment; filename=../bad", bytes)
        case .prefix where requests.count == 1:
            return message(200, "Content-Length: \(bytes.count)\r\nETag: \"strong\"", bytes)
        case .ranged, .prefix, .unavailablePart:
            guard let header else { return message(200, "Content-Length: \(bytes.count)", bytes) }
            let fields = header.dropFirst("Range: bytes=".count).split(separator: "-").compactMap { Int($0) }
            guard fields.count == 2, fields[1] >= fields[0], fields[1] < bytes.count else {
                throw DownloadJobError.invalidResponse
            }
            if fields[1] != 0 {
                guard text.contains("If-Range: \"strong\"") else { throw DownloadJobError.invalidResponse }
                if mode == .unavailablePart { return message(404, "Content-Length: 0") }
            }
            let body = Data(bytes[fields[0]...fields[1]])
            let range = "bytes \(fields[0])-\(fields[1])/\(bytes.count)"
            return message(
                206, "ETag: \"strong\"\r\nContent-Range: \(range)\r\nContent-Length: \(body.count)", body)
        case .chunked:
            return message(200, "Transfer-Encoding: chunked", Data("3\r\none\r\n3;v=1\r\ntwo\r\n0\r\n\r\n".utf8))
        case .redirect: return message(302, "Location: https://127.0.0.1/redirect\r\nContent-Length: 0")
        case .noLogin: return message(200, "Content-Type: text/html\r\nContent-Length: 6", Data("signin".utf8))
        case .malformed: return message(200, "Content-Length: 10\r\nTransfer-Encoding: chunked")
        case .truncated: return message(200, "Content-Length: \(bytes.count + 1)", bytes)
        case .unavailable: return message(404, "Content-Length: 0")
        }
    }

    final class Stream: PublicByteChannel, @unchecked Sendable {
        let server: DirectFixture
        private let lock = NSLock()
        private var pending = Data()
        private var closed = false
        init(server: DirectFixture) { self.server = server }
        func close() { lock.withLock { closed = true } }
        func send(_ bytes: Data) async throws {
            let body = try server.reply(bytes)
            lock.withLock { pending = body }
        }
        func receive() async throws -> Data? {
            if server.delay > 0 { try await Task.sleep(for: .milliseconds(server.delay)) }
            return try lock.withLock {
                guard !closed else { throw CancellationError() }
                guard !pending.isEmpty else { return nil }
                let amount = min(server.mode == .chunked ? 1 : 32_768, pending.count)
                let chunk = pending.prefix(amount)
                pending.removeFirst(amount)
                return chunk
            }
        }
    }
}

private struct LinkSandbox {
    let folder: URL
    let destination: URL
    let owner: DownloadOwner
    let other: DownloadOwner
    let history = DownloadHistory()

    init() throws {
        folder = try RPFixture.folder()
        try FileTree.ensure(folder)
        destination = folder.appendingPathComponent("downloads")
        try FileTree.ensure(destination)
        owner = DownloadOwner(profile: "fixture", libraryID: "a", userID: 71, bindingID: nil, base: folder)
        other = DownloadOwner(profile: "fixture", libraryID: "a", userID: 72, bindingID: nil, base: folder)
    }
    func clean() { try? FileManager.default.removeItem(at: folder) }
    var link: PublicDownloadLink {
        get throws {
            try PublicDownloadLink(
                "https://files.example.com/chapter/lecture.pdf?lease=synthetic-only-signed-query")
        }
    }

    func until(
        _ id: UUID, using restored: DownloadHistory? = nil, match: (DownloadJob) -> Bool
    ) async throws -> DownloadJob {
        let store = restored ?? history
        for _ in 0..<1_000 {
            let item = try await store.job(id, owner: owner)
            if match(item) { return item }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DownloadJobError.busy
    }
}

@Suite(.serialized) struct PublicDownloadTests {
    @Test func onlyPublicHTTPSAndSafeNamesCanReachTheWire() throws {
        for raw in [
            "http://files.example.com/a", "https://username:pw@files.example.com/a",
            "https://a.local/secret", "https://127.0.0.1/a", "https://10.2.3.4/file",
            "https://172.16.12.1/", "https://192.168.0.1/", "https://100.64.0.1/",
            "https://169.254.169.254/private", "https://192.0.2.2/file", "https://198.18.0.1/test",
            "https://[::ffff:127.0.0.1]/", "https://[::1]/", "https://2130706433/file", "file:///tmp/test",
            "https://files.example.com:1234/file", "https://files.example.com/%2e%2e/payload",
            "https://files.example.com/%0d%0aAuthorization:Bearer", "https://files.example.com/a#fragment",
            "https://files.example.com/folder%2Ffile",
        ] {
            do {
                _ = try PublicDownloadLink(raw); Issue.record("An unsafe source passed validation")
            } catch is DownloadJobError {}
        }
        for name in [
            ".hidden", "../data", "C:\\Windows", "tmp/\u{0001}", "CON.pdf", "aux", "LPT1", "a:b", "x\u{202e}f",
        ] {
            #expect(throws: DownloadJobError.invalidName) { try PublicDownloadLink.filename(name) }
        }
        for privateAddress in ["::1", "fc00::2", "fe80::1", "ff00::1", "2001:db8::1", "2002::1", "64:ff9b::c0a8:1"]
        {
            let ip = try #require(IPv6Address(privateAddress))
            #expect(!PublicDownloadLink.publicIPv6(ip.rawValue))
            #expect(throws: DownloadJobError.address) {
                try PublicTLSChannel(host: "files.example.com", endpoint: .ipv6(ip))
            }
        }
        let long = String(repeating: "资料", count: 37) + ".pdf"
        let unique = try PublicDownloadLink.availableName(long, number: 10_000)
        #expect(unique.utf8.count <= 230 && unique.hasSuffix(" (10000).pdf"))
        let direct = try PublicDownloadLink("https://files.example.com/path/中文%20课.pdf?x=1")
        #expect(direct.suggestedName == "中文 课.pdf")
        let request = String(decoding: try direct.request(range: "bytes=0-0", validator: nil), as: UTF8.self)
        #expect(!request.contains("Authorization") && !request.contains("Cookie") && !request.contains("Referer"))
    }

    @Test func completionNoOverwriteQuarantineRedactedHistoryAndRemoval() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let server = DirectFixture()
        let original = box.destination.appendingPathComponent("lecture.pdf")
        try Data("existing".utf8).write(to: original)
        let service = server.service(box.history)
        let id = try await service.enqueue(box.link, destination: box.destination, filename: nil, owner: box.owner)
        let job = try await box.until(id) { $0.state == .completed || $0.state == .failed }
        #expect(job.state == .completed)
        #expect(job.outputName == "lecture (2).pdf")
        #expect(job.outputSHA256 == Digest.of(server.bytes))
        #expect(server.requests.count == 1)
        let output = box.destination.appendingPathComponent("lecture (2).pdf")
        #expect(try Data(contentsOf: original) == Data("existing".utf8))
        #expect(try Data(contentsOf: output) == server.bytes)
        let properties = try output.resourceValues(forKeys: [.quarantinePropertiesKey])
        #expect(properties.quarantineProperties != nil)
        let journal = box.owner.directory.appendingPathComponent(id.uuidString.lowercased() + ".json")
        let text = String(decoding: try Data(contentsOf: journal), as: UTF8.self)
        #expect(!text.contains("synthetic-only-signed-query"))
        #expect(!text.contains("files.example.com"))
        #expect(!text.contains("Authorization"))
        let fresh = DownloadHistory()
        #expect(try await fresh.page(owner: box.owner).entries.first?.canReveal == true)
        #expect(try await fresh.page(owner: box.other).entries.isEmpty)
        do {
            try await fresh.cancel(id, owner: box.other)
            Issue.record("Another account addressed this task")
        } catch DownloadJobError.unknown {}
        try await service.reveal(id, owner: box.owner) { url in
            #expect(url.lastPathComponent == "lecture (2).pdf")
        }
        try await box.history.clearFinished(owner: box.owner)
        #expect(try await box.history.page(owner: box.owner).entries.isEmpty)
        #expect(try Data(contentsOf: output) == server.bytes)
    }

    @Test func rejectingRedirectsConflictingFramingAndLoginPagesLeavesNoVisibleOutput() async throws {
        for mode in [DirectFixture.Mode.redirect, .malformed, .noLogin, .unavailable] {
            let box = try LinkSandbox()
            defer { box.clean() }
            let server = DirectFixture(mode)
            let service = server.service(box.history)
            let id = try await service.enqueue(
                box.link, destination: box.destination, filename: nil, owner: box.owner)
            _ = try await box.until(id) { $0.state == .failed }
            #expect(server.requests.count == 1)
            try await box.history.clearFinished(owner: box.owner)
            #expect(try await box.history.page(owner: box.owner).entries.count == 1)
            #expect(
                !FileManager.default.fileExists(atPath: box.destination.appendingPathComponent("lecture.pdf").path))
            try await service.cancel(id, owner: box.owner)
            #expect(try FileManager.default.contentsOfDirectory(atPath: box.destination.path).isEmpty)
        }
    }

    @Test func afterRestartReenterLinkForSameSourceAndRetryIncrementalChunkedBody() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let unavailable = DirectFixture(.unavailable).service(box.history)
        let id = try await unavailable.enqueue(
            box.link, destination: box.destination, filename: "正文.txt", owner: box.owner)
        _ = try await box.until(id) { $0.state == .failed }
        let fresh = DownloadHistory()
        let server = DirectFixture(.chunked)
        let service = server.service(fresh)
        do {
            try await service.resume(id, owner: box.owner); Issue.record("URL was persisted")
        } catch DownloadJobError.missingLink {}
        do {
            try await service.resume(
                id, owner: box.owner, link: PublicDownloadLink("https://files.example.com/wrong"))
            Issue.record("A different object took over the task")
        } catch DownloadJobError.wrongLink {}
        let link = try PublicDownloadLink("https://files.example.com/chapter/lecture.pdf?lease=renewed")
        try await service.resume(id, owner: box.owner, link: link)
        let job = try await box.until(id, using: fresh) { $0.state == .completed || $0.state == .failed }
        #expect(job.state == .completed)
        let output = box.destination.appendingPathComponent("正文.txt")
        #expect(try Data(contentsOf: output) == Data("onetwo".utf8))
        #expect(try await fresh.page(owner: box.owner).entries.count == 1)
    }

    @Test func explicitTaskPauseResumeAndCancelDoNotAffectPublishedOrSiblingFiles() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let server = DirectFixture(.ranged, length: (9 << 20) + 97, delay: 12)
        let service = server.service(box.history)
        let id = try await service.enqueue(
            box.link, destination: box.destination, filename: "one.pdf", owner: box.owner)
        let sibling = try await service.enqueue(
            box.link, destination: box.destination, filename: "two.pdf", owner: box.owner)
        _ = try await box.until(id) { $0.metrics.received > 0 }
        try await box.history.pause(id, owner: box.owner)
        let paused = try await box.until(id) { $0.state == .paused && $0.metrics.activeConnections == 0 }
        #expect(paused.metrics.received < server.bytes.count)
        try await service.cancel(sibling, owner: box.owner)
        #expect(try await box.history.job(sibling, owner: box.owner).state == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: box.destination.appendingPathComponent("two.pdf").path))
        try await service.resume(id, owner: box.owner)
        let done = try await box.until(id) { $0.state == .completed || $0.state == .failed }
        #expect(done.state == .completed)
        #expect(done.outputSHA256 == Digest.of(server.bytes))
        #expect(server.requests.contains { $0.contains("If-Range: \"strong\"") })
        try await box.history.clearFinished(owner: box.owner)
        #expect(
            try GitBlobHash.sha256(file: box.destination.appendingPathComponent("one.pdf"))
                == Digest.of(server.bytes))
    }

    @Test func accountChangeFreezesOldWorkAndForgetsEvenTransientCredentials() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let service = DirectFixture(.ranged, length: (8 << 20) + 97, delay: 18).service(box.history)
        let id = try await service.enqueue(box.link, destination: box.destination, filename: nil, owner: box.owner)
        _ = try await box.until(id) { $0.metrics.received > 0 }
        await service.freeze(box.owner)
        let paused = try await box.history.job(id, owner: box.owner)
        #expect(paused.state == .paused || paused.state == .interrupted)
        do {
            try await service.resume(id, owner: box.other)
            Issue.record("Another account resumed the former user's link")
        } catch DownloadJobError.unknown {}
        do {
            try await service.resume(id, owner: box.owner)
            Issue.record("The old signed link was retained after account transition")
        } catch DownloadJobError.missingLink {}
        let otherObject = try PublicDownloadLink("https://files.example.com/chapter/lecture.pdf?id=2")
        do {
            try await service.resume(id, owner: box.owner, link: otherObject)
            Issue.record("A new object ID was mistaken for a renewed lease")
        } catch DownloadJobError.wrongLink {}
        try await service.cancel(id, owner: box.owner)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.destination.path).isEmpty)
    }

    @Test func interruptedPublicWholeBodyCanBecomeAShortRangeResume() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let server = DirectFixture(.prefix, length: (1 << 20) + 97, delay: 18)
        let service = server.service(box.history)
        let id = try await service.enqueue(box.link, destination: box.destination, filename: nil, owner: box.owner)
        _ = try await box.until(id) { $0.metrics.received > 0 }
        try await box.history.pause(id, owner: box.owner)
        let paused = try await box.until(id) { $0.state == .paused && $0.metrics.activeConnections == 0 }
        let target = try #require(paused.target)
        let stage = box.destination.appendingPathComponent(
            ".reviewplan-download-\(target.stagingID.uuidString.lowercased())")
        let receipt = stage.appendingPathComponent(".review-\(paused.identity).ranges/identity.json")
        let data = try Data(contentsOf: receipt)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let retained = try #require(json["written"] as? Int64)
        #expect(retained > 0 && retained < server.bytes.count)
        #expect(!String(decoding: data, as: UTF8.self).contains("signed-query"))
        try await service.resume(id, owner: box.owner)
        let done = try await box.until(id) { $0.state == .completed || $0.state == .failed }
        #expect(done.state == .completed && done.outputSHA256 == Digest.of(server.bytes))
        let requests = server.requests
        #expect(requests.contains(where: { $0.contains("Range: bytes=\(retained)-") }))
        #expect(requests.filter { $0.contains("Range: bytes=0-0\r\n") }.count == 2)
    }

    @Test func renewedLiveGrantDoesNotReuseOlderBytesEvenWithIdenticalProviderETag() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let original = DirectFixture(.ranged, length: (9 << 20) + 97, delay: 18)
        let revised = DirectFixture(.ranged, length: original.bytes.count, byte: 0x62)
        let renewed = try PublicDownloadLink("https://files.example.com/chapter/lecture.pdf?lease=renewed-only")
        let service = PublicDownloads(history: box.history) { link in
            let server = link.url == renewed.url ? revised : original
            return PublicHTTPDownload(link: link) { DirectFixture.Stream(server: server) }
        }
        let id = try await service.enqueue(box.link, destination: box.destination, filename: nil, owner: box.owner)
        _ = try await box.until(id) { $0.metrics.received > 0 }
        try await box.history.pause(id, owner: box.owner)
        let stopped = try await box.until(id) { $0.state == .paused && $0.metrics.activeConnections == 0 }
        #expect(stopped.metrics.received > 0 && stopped.metrics.received < original.bytes.count)
        let oldCount = original.requests.count
        try await service.resume(id, owner: box.owner, link: renewed)
        let done = try await box.until(id) { $0.state == .completed || $0.state == .failed }
        #expect(done.state == .completed)
        #expect(done.outputSHA256 == Digest.of(revised.bytes))
        #expect(original.requests.count == oldCount)
        let requests = revised.requests
        #expect(!requests.isEmpty && requests.allSatisfy { $0.contains("lease=renewed-only") })
        let output = box.destination.appendingPathComponent("lecture.pdf")
        #expect(try GitBlobHash.sha256(file: output) == Digest.of(revised.bytes))
        let journal = box.owner.directory.appendingPathComponent(id.uuidString.lowercased() + ".json")
        let text = String(decoding: try Data(contentsOf: journal), as: UTF8.self)
        #expect(!text.contains("renewed-only") && !text.contains("signed-query"))
    }

    @Test func reconcileCrashAfterExclusiveRenameDoesNotRepeatNetworkOrWrite() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let original = DirectFixture()
        let service = original.service(box.history)
        let id = try await service.enqueue(
            box.link, destination: box.destination, filename: "file.pdf", owner: box.owner)
        var job = try await box.until(id) { $0.state == .completed }
        let journal = box.owner.directory.appendingPathComponent(id.uuidString.lowercased() + ".json")
        let output = box.destination.appendingPathComponent("file.pdf")
        let inode = try Stamp.inspect(output).inode
        job.state = .publishing
        try JSONEncoder().encode(job).write(to: journal, options: .atomic)
        let restarted = DownloadHistory()
        let server = DirectFixture(.unavailable)
        let fresh = server.service(restarted)
        try await fresh.resume(id, owner: box.owner)
        let restored = try await box.until(id, using: restarted) { $0.state == .completed || $0.state == .failed }
        #expect(restored.state == .completed)
        #expect(server.requests.isEmpty)
        #expect(try Stamp.inspect(output).inode == inode)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.destination.path) == ["file.pdf"])

        try JSONEncoder().encode(job).write(to: journal, options: .atomic)
        try Data(repeating: 0x62, count: original.bytes.count).write(to: output)
        let changed = DownloadHistory()
        let second = server.service(changed)
        try await second.resume(id, owner: box.owner)
        _ = try await box.until(id, using: changed) { $0.state == .failed }
        #expect(server.requests.isEmpty)
        #expect(try Data(contentsOf: output) == Data(repeating: 0x62, count: original.bytes.count))
    }

    @Test func sameProcessGitTaskMayPauseAndResumeWithoutOriginOrCredentialInJournal() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let attempt = AttemptCounter()
        let transfer = Task {
            try await box.history.transport(owner: box.owner, git: true, oid: RPFixture.base, size: 123) { id in
                if await attempt.increment() == 1 { try await Task.sleep(for: .seconds(10)) }
                return CloudResponse(status: 200)
            }
        }
        for _ in 0..<100 {
            if await attempt.count > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let current = try await box.history.page(owner: box.owner)
        let id = try #require(current.entries.first?.id)
        try await box.history.pause(id, owner: box.owner)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    let observer = DownloadHistory()
                    do {
                        try await observer.cancel(id, owner: box.owner)
                        Issue.record("Another process modified a leased transfer")
                    } catch DownloadJobError.busy {}
                    let view = try await observer.page(owner: box.owner)
                    #expect(view.damaged == 0 && view.entries.first?.state == .paused)
                }
            }
            try await group.waitForAll()
        }
        #expect(try await box.history.resume(id, owner: box.owner))
        #expect(try await transfer.value.status == 200)
        #expect(await attempt.count == 2)
        let reopened = DownloadHistory()
        let result = try await reopened.page(owner: box.owner)
        #expect(result.entries.count == 1)
        #expect(result.entries.first?.state == .completed)
        #expect(result.entries.first?.metrics.received == 123)
    }

    private actor AttemptCounter {
        var count = 0
        func increment() -> Int { count += 1; return count }
    }

    @Test func failedCleanupRemainsOwnedAcrossHistoryRemovalAndRestart() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let service = DirectFixture(.unavailable).service(box.history)
        let id = try await service.enqueue(box.link, destination: box.destination, filename: nil, owner: box.owner)
        let failed = try await box.until(id) { $0.state == .failed }
        let target = try #require(failed.target)
        let stage = box.destination.appendingPathComponent(
            ".reviewplan-download-" + target.stagingID.uuidString.lowercased())
        let unrelated = stage.appendingPathComponent("unrelated")
        try Data("foreign original".utf8).write(to: unrelated)
        try await service.cancel(id, owner: box.owner)
        try await box.history.clearFinished(owner: box.owner)
        let restored = DownloadHistory()
        let page = try await restored.page(owner: box.owner)
        #expect(page.entries.isEmpty && page.cleanupCount == 1)
        let recovering = PublicDownloads(history: restored)
        await recovering.retryCleanup(box.owner)
        #expect(try Data(contentsOf: unrelated) == Data("foreign original".utf8))
        #expect(try await restored.page(owner: box.owner).cleanupCount == 1)
        try FileManager.default.removeItem(at: unrelated)
        await recovering.retryCleanup(box.owner)
        #expect(try await restored.page(owner: box.owner).cleanupCount == 0)
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        await service.freeze(box.owner)
    }

    @Test func sameURLCannotOverrideAnotherOwnerAndReadOnlySourcesStaySeparate() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let vault = DownloadOwner(profile: "fixture", libraryID: "b", userID: 71, bindingID: nil, base: box.folder)
        let otherProfile = DownloadOwner(
            profile: "otherFixture", libraryID: "a", userID: 71, bindingID: nil, base: box.folder)
        let first = DirectFixture(.ranged, length: (6 << 20) + 31, delay: 15).service(box.history)
        let id = try await first.enqueue(
            box.link, destination: box.destination, filename: "one.pdf", owner: box.owner)
        _ = try await box.until(id) { $0.metrics.received > 0 }
        for scope in [vault, otherProfile, box.other] {
            #expect(try await box.history.page(owner: scope).entries.isEmpty)
            do {
                try await first.cancel(id, owner: scope)
                Issue.record("An unrelated scope cancelled a live transfer")
            } catch DownloadJobError.unknown {}
        }
        try await first.cancel(id, owner: box.owner)
        let client = try await box.history.transport(
            owner: box.owner, git: true, oid: RPFixture.base, size: 4, readOnly: true
        ) { _ in CloudResponse(status: 200) }
        #expect(client.status == 200)
        let records = try await box.history.page(owner: box.owner)
        #expect(records.entries.contains { $0.kind == .readOnly && $0.state == .completed })
        #expect(
            DownloadJob.key(git: true, oid: RPFixture.base, size: 4)
                != DownloadJob.key(git: true, oid: RPFixture.base, size: 4, readOnly: true))
    }

    @Test func persistedHistoryKeepsAllPendingAndPaginatesOnlyTerminalJobs() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        for number in 0..<53 {
            _ = try await box.history.transport(
                owner: box.owner, git: false, oid: Digest.of(Data("\(number)".utf8)), size: 32
            ) { _ in CloudResponse(status: 200) }
        }
        await RPFixture.requiredError(.network) {
            try await box.history.transport(owner: box.owner, git: true, oid: RPFixture.base, size: 12) { _ in
                throw CloudTransportError.network
            }
        }
        let broken = box.owner.directory.appendingPathComponent(UUID().uuidString.lowercased() + ".json")
        try Data("invalid".utf8).write(to: broken)
        let store = DownloadHistory()
        let page = try await store.page(owner: box.owner)
        #expect(page.entries.count == 51 && page.hasMore && page.damaged == 1)
        #expect(try await store.page(owner: box.owner, limit: 100).entries.count == 54)
        try await store.clearFinished(owner: box.owner)
        #expect(try await store.page(owner: box.owner).entries.count == 1)
        #expect(try Data(contentsOf: broken) == Data("invalid".utf8))
    }
}
#endif

#if os(macOS)
@Suite(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_PUBLIC_LINK_SMOKE"] == "1"))
struct PublicLinkSmokeTests {
    @Test func connectOnlyToAConfirmedPublicTLSAddress() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        // Public, credential-free JSON about the reserved example.org name.
        // Neither this address nor the response enters persisted diagnostics.
        let source = try PublicDownloadLink("https://8.8.8.8/resolve?name=example.org&type=A")
        let downloads = PublicDownloads(history: box.history)
        let jobID = try await downloads.enqueue(
            source, destination: box.destination, filename: "sample.json", owner: box.owner)
        let item = try await box.until(jobID) { $0.state == .completed || $0.state == .failed }
        guard item.state == .completed else {
            Issue.record("TLS check returned \(item.problem ?? item.state.rawValue)")
            return
        }
        let output = box.destination.appendingPathComponent("sample.json")
        let contents = try Data(contentsOf: output)
        let value = try #require(try JSONSerialization.jsonObject(with: contents) as? [String: Any])
        #expect(value["Status"] as? Int == 0)
        #expect(item.outputSHA256 == Digest.of(contents))
        #expect(try output.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil)
        print("Public HTTPS JSON checked: \(contents.count) bytes, TLS, standalone output and quarantine verified")
    }
}
#endif

#if os(macOS)
private final class LinkSourceFixture: DownloadSourceKeeping, @unchecked Sendable {
    private var secrets = [String: PublicDownloadLink]()
    private let lock = NSLock()
    private var failWrites = false
    private var failErases = false
    private var reads = 0
    func faults(writing: Bool = false, erasing: Bool = false) {
        lock.withLock {
            failWrites = writing; failErases = erasing
        }
    }
    func read(_ id: UUID, owner: DownloadOwner) throws -> PublicDownloadLink? {
        lock.withLock {
            reads += 1
            return secrets[owner.key + id.uuidString]
        }
    }
    func replace(_ id: UUID, owner: DownloadOwner, with source: PublicDownloadLink?) throws {
        try lock.withLock {
            if (source != nil && failWrites) || (source == nil && failErases) {
                throw DownloadJobError.linkKeychain
            }
            secrets[owner.key + id.uuidString] = source
        }
    }
    var count: Int { lock.withLock { secrets.count } }
    var lookups: Int { lock.withLock { reads } }

    func downloader(_ server: DirectFixture, _ history: DownloadHistory) -> PublicDownloads {
        PublicDownloads(history: history, sourceStorage: self) { link in
            PublicHTTPDownload(link: link) { DirectFixture.Stream(server: server) }
        }
    }
}

private actor RegisteredWhileDownloading {
    private(set) var visits = 0
    func check(_ url: URL) throws {
        visits += 1
        if visits >= 3 { throw DownloadJobError.protectedFolder }
    }
}

extension PublicDownloadTests {
    @Test func rememberedAddressResumesAfterNormalQuitAndIsRemovedAtCompletion() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let saved = LinkSourceFixture()
        let first = saved.downloader(DirectFixture(.unavailable), box.history)
        let id = try await first.enqueue(
            box.link, destination: box.destination, filename: nil,
            owner: box.owner, rememberLink: true)
        let failed = try await box.until(id) { $0.state == .failed }
        #expect(failed.remembersLink && saved.count == 1)
        let raw = try JSONEncoder().encode(failed)
        let text = String(decoding: raw, as: UTF8.self)
        #expect(!text.contains("files.example.com") && !text.contains("synthetic-only-signed-query"))
        await first.freeze(box.owner, forgetRemembered: false)
        #expect(saved.count == 1)
        let history = DownloadHistory(), server = DirectFixture()
        let restored = saved.downloader(server, history)
        await #expect(throws: DownloadJobError.unknown) { try await restored.resume(id, owner: box.other) }
        #expect(saved.lookups == 0)
        try await restored.resume(id, owner: box.owner)
        let complete = try await box.until(id, using: history) { $0.state == .completed && !$0.needsCleanup }
        #expect(!complete.remembersLink && saved.count == 0 && saved.lookups == 1)
        #expect(try Data(contentsOf: box.destination.appendingPathComponent("lecture.pdf")) == server.bytes)
        #expect(server.requests.contains { $0.contains("synthetic-only-signed-query") })
    }

    @Test(arguments: ["freeze", "forget", "cancel"])
    func explicitSignOutForgetAndCancelEraseRememberedLink(_ action: String) async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let saved = LinkSourceFixture()
        let server = DirectFixture(.unavailable)
        let first = saved.downloader(server, box.history)
        let id = try await first.enqueue(
            box.link, destination: box.destination, filename: nil,
            owner: box.owner, rememberLink: true)
        _ = try await box.until(id) { $0.state == .failed }
        await first.freeze(box.owner, forgetRemembered: false)
        let fresh = DownloadHistory()
        let restored = saved.downloader(server, fresh)
        switch action {
        case "freeze": await restored.freeze(box.owner)
        case "forget": try await restored.forgetLink(id, owner: box.owner)
        default: try await restored.cancel(id, owner: box.owner)
        }
        #expect(saved.count == 0)
        #expect(try await !fresh.job(id, owner: box.owner).remembersLink)
        if action != "cancel" {
            await #expect(throws: DownloadJobError.missingLink) { try await restored.resume(id, owner: box.owner) }
        }
    }

    @Test func missingKeychainPermissionNeverStartsARequestedPersistentDownload() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let saved = LinkSourceFixture()
        saved.faults(writing: true)
        let server = DirectFixture()
        let service = saved.downloader(server, box.history)
        await #expect(throws: DownloadJobError.linkKeychain) {
            try await service.enqueue(
                box.link, destination: box.destination, filename: nil,
                owner: box.owner, rememberLink: true)
        }
        #expect(saved.count == 0 && server.requests.isEmpty)
        let id = try await service.enqueue(box.link, destination: box.destination, filename: nil, owner: box.owner)
        let completed = try await box.until(id) { $0.state == .completed }
        #expect(!completed.remembersLink && saved.lookups == 0)
        #expect(server.requests.count == 1)
    }

    @Test func failedKeychainErasureRemainsRecoverableAfterHistoryRemoval() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let saved = LinkSourceFixture()
        saved.faults(erasing: true)
        let service = saved.downloader(DirectFixture(), box.history)
        let id = try await service.enqueue(
            box.link, destination: box.destination, filename: nil,
            owner: box.owner, rememberLink: true)
        _ = try await box.until(id) { $0.state == .completed && $0.needsCleanup }
        await service.freeze(box.owner, forgetRemembered: false)
        try await box.history.clearFinished(owner: box.owner)
        #expect(saved.count == 1)
        let restored = DownloadHistory()
        #expect(try await restored.page(owner: box.owner).cleanupCount == 1)
        saved.faults()
        await saved.downloader(DirectFixture(), restored).retryCleanup(box.owner)
        #expect(saved.count == 0)
        #expect(try await restored.page(owner: box.owner).cleanupCount == 0)
        #expect(FileManager.default.fileExists(atPath: box.destination.appendingPathComponent("lecture.pdf").path))
    }

    @Test func folderThatBecameALibraryWhileReceivingCannotPublishTheFile() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let checking = RegisteredWhileDownloading()
        let policy = DownloadLocationPolicy { try await checking.check($0) }
        let server = DirectFixture()
        let service = server.service(box.history)
        let id = try await service.enqueue(
            box.link, destination: box.destination, filename: nil,
            owner: box.owner, policy: policy)
        let result = try await box.until(id) { $0.state == .failed || $0.state == .completed }
        #expect(result.state == .failed && result.problem == DownloadJobError.protectedFolder.localizedDescription)
        #expect(await checking.visits == 3)
        #expect(!FileManager.default.fileExists(atPath: box.destination.appendingPathComponent("lecture.pdf").path))
        await #expect(throws: DownloadJobError.protectedFolder) {
            try await service.resume(id, owner: box.owner, policy: policy)
        }
        #expect(await checking.visits == 4 && server.requests.count == 1)
        try await service.cancel(id, owner: box.owner)
    }
}
#endif

#if os(macOS)
extension PublicDownloadTests {
    @Test func signingOutWithLockedKeychainNeverReauthorizesAStoredLinkOnReopen() async throws {
        let box = try LinkSandbox()
        defer { box.clean() }
        let saved = LinkSourceFixture()
        let service = saved.downloader(DirectFixture(.unavailable), box.history)
        let id = try await service.enqueue(
            box.link, destination: box.destination, filename: nil,
            owner: box.owner, rememberLink: true)
        _ = try await box.until(id) { $0.state == .failed }
        saved.faults(erasing: true)
        await service.freeze(box.owner)
        let fresh = DownloadHistory()
        let next = saved.downloader(DirectFixture(), fresh)
        #expect(saved.count == 1)
        #expect(try await !fresh.job(id, owner: box.owner).remembersLink)
        #expect(try await fresh.page(owner: box.owner).cleanupCount == 1)
        await #expect(throws: DownloadJobError.missingLink) { try await next.resume(id, owner: box.owner) }
        #expect(saved.lookups == 0)
        saved.faults()
        await next.retryCleanup(box.owner)
        #expect(saved.count == 0)
        #expect(try await fresh.page(owner: box.owner).cleanupCount == 0)
        try await next.cancel(id, owner: box.owner)
    }
}
#endif
