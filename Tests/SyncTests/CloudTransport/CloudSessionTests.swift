#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

/// A token can still look syntactically valid after its login was revoked.
/// Only the independent session check exposes that change to this adapter.
private final class LoginEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var denied: CloudAuthError?
    private var issued = 0
    private var checked = 0
    private var generation = 1

    var tokenCount: Int { lock.withLock { issued } }
    var validations: Int { lock.withLock { checked } }
    func invalidate(_ failure: CloudAuthError) { lock.withLock { denied = failure } }
    func renew() { lock.withLock { generation += 1 } }

    func token() -> String {
        lock.withLock {
            issued += 1
            return "synthetic-generation-\(generation)"
        }
    }

    func validate() throws {
        try lock.withLock {
            checked += 1
            if let denied { throw denied }
        }
    }

    func client(_ wire: any CloudWire, budget: CloudRequestBudget = .init(mutationInterval: 0)) -> GitHubCloud {
        GitHubCloud(
            userID: 42, token: { [self] _ in token() }, wire: wire, budget: budget,
            validateSession: { [self] in try validate() })
    }
}

private actor AdmissionLatch {
    private(set) var count = 0
    var released = false
    func open() { released = true }
    func block() async throws -> CloudResponse {
        count += 1
        for _ in 0..<1_000 {
            if released { return CloudResponse(status: 200) }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw URLError(.timedOut)
    }
}

private actor PausableObject: CloudWire {
    let pointer: LFSPointer
    private(set) var batches = 0
    private(set) var reads = 0
    init(_ pointer: LFSPointer) { self.pointer = pointer }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        if request.url?.host == "github.com" {
            batches += 1
            return try CloudLFSTests.batch(
                pointer,
                actions: [
                    "download": ["href": RPFixture.server + "/pause?lease=synthetic"]
                ])
        }
        guard request.url?.host == "github-cloud.s3.amazonaws.com",
            request.value(forHTTPHeaderField: "Authorization") == nil
        else { throw CloudTransportError.unsafeRoute }
        reads += 1
        try await Task.sleep(for: .seconds(5))
        throw URLError(.timedOut)
    }
}

@Suite(.serialized) struct CloudSessionTests {
    private typealias F = RPFixture

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<500 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw URLError(.timedOut)
    }

    /// Prevent dispatch until all account permits have been occupied. Each
    /// case waits for the real budget queue, never a guessed wall-clock delay.
    private func queued(
        _ lane: CloudRequestBudget.Lane, revoke: CloudAuthError?
    ) async throws {
        let latch = AdmissionLatch()
        let budget = CloudRequestBudget(mutationInterval: 0)
        let login = LoginEpoch()
        let wire = RPWire { call in
            #expect(call.auth == "Bearer synthetic-generation-2")
            return CloudResponse(status: 200)
        }
        let client = login.client(wire, budget: budget)
        let holders = (0..<lane.width).map { _ in
            Task {
                try await budget.execute(userID: 42, lane: lane, pollKey: nil) {
                    try await latch.block()
                }
            }
        }
        defer { for holder in holders { holder.cancel() } }
        try await waitUntil { await latch.count == lane.width }
        let pending = Task { () throws -> CloudResponse in
            switch lane {
            case .read: return try await client.api("user")
            case .mutation: return try await client.api("graphql", method: "POST", body: Data("{}".utf8))
            case .lfs:
                let url = try #require(URL(string: "https://github.com/fixture/vault.git/info/lfs/objects/batch"))
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                return try await client.authenticated(
                    request, sink: .bytes(4 << 10), lane: .lfs, lfsRepository: F.repo)
            default: throw CloudTransportError.invalidObject
            }
        }
        defer { pending.cancel() }
        try await waitUntil { await budget.waiting(userID: 42, lane: lane) == 1 }
        #expect(login.tokenCount == 0 && login.validations == 0)
        if let revoke { login.invalidate(revoke) } else { login.renew() }
        await latch.open()
        for holder in holders { _ = try await holder.value }
        do {
            let response = try await pending.value
            #expect(revoke == nil && response.status == 200)
        } catch let issue as CloudAuthError {
            #expect(issue == revoke)
        }
        #expect(login.tokenCount == 1 && login.validations > 0)
        #expect(await wire.routes.count == (revoke == nil ? 1 : 0))
        #expect(await budget.waiting(userID: 42, lane: lane) == 0)
    }

    @Test func readMutationAndBatchObtainFreshCredentialsOnlyAfterBudgetAdmission() async throws {
        try await queued(.read, revoke: nil)
        try await queued(.read, revoke: .reauthorizationRequired)
        try await queued(.mutation, revoke: .accountMismatch)
        try await queued(.lfs, revoke: .configurationChanged)
        print("admission: stale grants before admission=0 renewed=1 blocked-after-logout-or-switch=3")
    }

    @Test func exhaustedMinuteBudgetSkipsTokenLookupAndRefreshCannotBypassLaterCooldown() async throws {
        let first = LoginEpoch()
        let budget = CloudRequestBudget(mutationInterval: 0, minuteBudget: 1)
        let wire = RPWire()
        let client = first.client(wire, budget: budget)
        _ = try await client.api("user")
        do {
            _ = try await client.api("user")
            Issue.record("A spent minute budget admitted another read")
        } catch CloudTransportError.rateLimited {}
        #expect(first.tokenCount == 1)
        let other = CloudRequestBudget(mutationInterval: 0)
        let rotating = GitHubCloud(
            userID: 42,
            token: { _ in
                _ = await other.pause(userID: 42)
                return F.token
            }, wire: wire, budget: other)
        do {
            _ = try await rotating.api("user")
            Issue.record("An intervening cooldown was lost during credential refresh")
        } catch CloudTransportError.rateLimited {}
        #expect(await wire.count("GET /user") == 1)

        // A repository-scoped github.com action can require a new Basic
        // credential. It must also observe a cooldown set during that lookup.
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("original")
        let pointer = try CloudLFSTests.pointer
        let resource = "/fixture/vault.git/info/lfs/objects/\(pointer.oid)"
        let endpoint = RPWire { call in
            guard call.path.hasSuffix("/batch") else { return nil }
            return try F.json([
                "objects": [
                    [
                        "oid": pointer.oid, "size": pointer.size, "authenticated": false,
                        "actions": ["download": ["href": "https://github.com" + resource]],
                    ]
                ]
            ])
        }
        let grant = LoginEpoch()
        let account = CloudRequestBudget()
        let origin = GitHubCloud(
            userID: 42,
            token: { _ in
                let token = grant.token()
                if grant.tokenCount == 2 { _ = await account.pause(userID: 42, seconds: 150) }
                return token
            }, wire: endpoint, budget: account)
        await origin.access.store(F.repo)
        do {
            try await origin.downloadLFS(F.repo, branch: "main", pointer: pointer, to: output)
            Issue.record("A repository-specific LFS credential skipped the cooldown")
        } catch CloudTransportError.rateLimited {}
        #expect(grant.tokenCount == 2)
        #expect(await endpoint.count("GET " + resource) == 0)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func aSignedActionCannotSurviveLogoutAfterBatchOrDuringItsBody() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pointer = try CloudLFSTests.pointer
        for duringBody in [false, true] {
            let output = folder.appendingPathComponent("output")
            let login = LoginEpoch()
            let wire = RPWire { call in
                if call.path.hasSuffix("/batch") {
                    let response = try CloudLFSTests.batch(
                        pointer,
                        actions: [
                            "download": ["href": F.server + "/file?lease=one"]
                        ])
                    if !duringBody { login.invalidate(.reauthorizationRequired) }
                    return response
                }
                #expect(call.auth == nil)
                let response = try call.receive(F.item)
                login.invalidate(.reauthorizationRequired)
                return response
            }
            let client = login.client(wire)
            await client.access.store(F.repo)
            do {
                try await client.downloadLFS(F.repo, branch: "main", pointer: pointer, to: output)
                Issue.record("A withdrawn grant installed an object")
            } catch CloudAuthError.reauthorizationRequired {}
            #expect(await wire.count("GET /file") == (duringBody ? 1 : 0))
            #expect(login.tokenCount == 1)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    }

    @Test func aSwitchedAccountCannotUseSignedRangeRequestsAfterTheProbe() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("object")
        let pointer = try LFSPointer(oid: String(repeating: "a", count: 64), size: 9 << 20)
        let login = LoginEpoch()
        let wire = RPWire { call in
            if call.path.hasSuffix("/batch") {
                return try CloudLFSTests.batch(
                    pointer,
                    actions: [
                        "download": ["href": F.server + "/range", "header": ["Authorization": "Scoped fixture"]]
                    ])
            }
            guard case .range(let url, 0, 0, _) = call.sink else {
                Issue.record("A signed range was dispatched after a session switch")
                throw CloudTransportError.unsafeRoute
            }
            #expect(call.auth == "Scoped fixture")
            let writer = try CloudObjectWriter(destination: url, size: 1, oid: nil, git: false)
            try writer.append(Data([1]))
            try writer.finish()
            login.invalidate(.accountMismatch)
            return CloudResponse(
                status: 206,
                headers: [
                    "etag": "\"fixture\"", "content-range": "bytes 0-0/\(pointer.size)",
                ])
        }
        let client = login.client(wire)
        await client.access.store(F.repo)
        do {
            try await client.downloadLFS(F.repo, branch: "main", pointer: pointer, to: output)
            Issue.record("Stale signed ranges crossed a session boundary")
        } catch CloudAuthError.accountMismatch {}
        #expect(await wire.count("GET /range") == 1)
        #expect(login.tokenCount == 1 && login.validations >= 3)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func uploadAndVerifyEachRecheckSessionWithoutForwardingGitHubAuthorization() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("source")
        try F.item.write(to: original)
        let pointer = try CloudLFSTests.pointer
        for afterPut in [false, true] {
            let login = LoginEpoch()
            let wire = RPWire { call in
                if call.path.hasSuffix("/batch") {
                    if !afterPut { login.invalidate(.accountMismatch) }
                    return try CloudLFSTests.batch(
                        pointer,
                        actions: [
                            "upload": ["href": F.server + "/put"],
                            "verify": ["href": F.server + "/verify"],
                        ])
                }
                if call.path == "/put" {
                    #expect(call.auth == nil)
                    login.invalidate(.accountMismatch)
                    return CloudResponse(status: 200)
                }
                return nil
            }
            let client = login.client(wire)
            await client.access.store(F.repo)
            do {
                _ = try await client.uploadLFS(F.repo, branch: "main", pointer: pointer, file: original)
                Issue.record("Signed upload survived an account switch")
            } catch CloudAuthError.accountMismatch {}
            #expect(await wire.count("PUT /put") == (afterPut ? 1 : 0))
            #expect(await wire.count("POST /verify") == 0)
            #expect(try Data(contentsOf: original) == F.item)
        }
    }

    @Test func pausedSignedTransferCannotResumeAnExpiredLogin() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pointer = try CloudLFSTests.pointer
        let wire = PausableObject(pointer)
        let login = LoginEpoch()
        let client = login.client(wire)
        await client.access.store(F.repo)
        let owner = DownloadOwner(
            profile: "synthetic", libraryID: "isolated", userID: 42, bindingID: UUID(), base: folder)
        let originalID = UUID()
        let output = folder.appendingPathComponent("output")
        let task = Task {
            try await DownloadOwner.$current.withValue(owner) {
                try await DownloadPurpose.$current.withValue(.original) {
                    try await DownloadPurpose.$originalID.withValue(originalID) {
                        try await client.downloadLFS(F.repo, branch: "main", pointer: pointer, to: output)
                    }
                }
            }
        }
        defer { task.cancel() }
        try await waitUntil { await wire.reads == 1 }
        let history = DownloadHistory.shared
        let initial = try #require(try await history.page(owner: owner).entries.first)
        #expect(initial.purpose == .original && initial.originalID == originalID)
        try await history.pause(initial.id, owner: owner)
        try await waitUntil {
            let row = try await history.job(initial.id, owner: owner)
            return row.state == .paused && row.metrics.activeConnections == 0
        }
        login.invalidate(.reauthorizationRequired)
        #expect(try await history.resumeIfActive(initial.id, owner: owner))
        do {
            try await task.value
            Issue.record("A paused reader reused the previous grant")
        } catch CloudAuthError.reauthorizationRequired {}
        #expect(await wire.batches == 1)
        #expect(await wire.reads == 1)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        let final = try await history.job(initial.id, owner: owner)
        #expect(final.state == .failed && final.purpose == .original && final.originalID == originalID)
        #expect(final.problem == CloudAuthError.reauthorizationRequired.localizedDescription)
    }
}
#endif
