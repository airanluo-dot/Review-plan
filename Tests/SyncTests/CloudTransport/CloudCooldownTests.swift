import Foundation
import Testing

@testable import StudyStore

@Suite struct CloudCooldownTests {
    private let account: Int64 = 6_341_928_571
    private let clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func budget(in directory: URL, after offset: TimeInterval = 0) -> CloudRequestBudget {
        let fixed = clock.addingTimeInterval(offset)
        return CloudRequestBudget(mutationInterval: 0, cooldownDirectory: directory, now: { fixed })
    }

    private func verifyBlocked(
        _ budget: CloudRequestBudget, lane: CloudRequestBudget.Lane, seconds: TimeInterval
    ) async {
        await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(seconds))) {
            try await budget.execute(userID: account, lane: lane, pollKey: nil) {
                Issue.record("An account-level deadline was bypassed")
                return CloudResponse(status: 200)
            }
        }
    }

    /// The normal test runs both halves. Supplying a fresh UUID and separate
    /// write/read passes runs the two halves in independent Swift processes.
    @Test func retryAfterSurvivesAColdRestartAndAnotherLibrary() async throws {
        let env = ProcessInfo.processInfo.environment
        let id = env["REVIEWPLAN_COOLDOWN_TEST_ID"].flatMap(UUID.init(uuidString:))
        let phase = id == nil ? nil : env["REVIEWPLAN_COOLDOWN_TEST_PASS"]
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReviewPlan-Cooldown-\(id ?? UUID())", isDirectory: true)
        let profile = root.appendingPathComponent("profile", isDirectory: true)
        if phase != "read" {
            try FileManager.default.createDirectory(
                at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        defer {
            if phase == nil { try? FileManager.default.removeItem(at: root) }
        }
        let first = DownloadOwner(
            profile: "profile", libraryID: "A", userID: account, bindingID: UUID(), base: root)
        let second = DownloadOwner(
            profile: "profile", libraryID: "B", userID: account, bindingID: UUID(), base: root)
        let fm = FileManager.default
        let records = { try fm.contentsOfDirectory(atPath: profile.path).filter { $0.hasSuffix(".json") } }
        if phase != "read" {
            let active = budget(in: profile)
            await DownloadOwner.$current.withValue(first) {
                await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(93))) {
                    try await active.execute(userID: account, lane: .read, pollKey: "private-branch") {
                        CloudResponse(
                            status: 429, headers: ["retry-after": "93", "authorization": "synthetic-secret"],
                            data: Data("https://example.invalid/private-vault?lease=redacted".utf8))
                    }
                }
            }
            let paths = try records()
            #expect(paths.count == 1)
            let name = try #require(paths.first)
            #expect(GitBlobHash.valid(String(name.dropLast(5)), length: 64))
            let record = profile.appendingPathComponent(name)
            let text = String(decoding: try Data(contentsOf: record), as: UTF8.self)
            let parsed = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            #expect(Set(parsed.keys) == ["version", "retryAt"])
            for secret in [
                String(account), "private-branch", "synthetic-secret", "example.invalid", "lease=", "vault",
            ] {
                #expect(!text.contains(secret) && !name.contains(secret))
            }
            print(
                "cooldown writer pid=\(ProcessInfo.processInfo.processIdentifier) 429 retry-after=93 private-fields=0"
            )
            if phase == "write" { return }
        }
        let restarted = budget(in: profile, after: 25)
        await DownloadOwner.$current.withValue(second) {
            for lane in [CloudRequestBudget.Lane.read, .mutation, .lfs, .signedPart] {
                await verifyBlocked(restarted, lane: lane, seconds: 93)
            }
        }
        let otherUser = try await restarted.execute(userID: account + 1, lane: .read, pollKey: nil) {
            CloudResponse(status: 200)
        }
        #expect(otherUser.status == 200)
        let isolated = budget(in: root.appendingPathComponent("other-profile"), after: 25)
        let otherProfile = try await isolated.execute(userID: account, lane: .read, pollKey: nil) {
            CloudResponse(status: 200)
        }
        #expect(otherProfile.status == 200)
        let expired = budget(in: profile, after: 93)
        let accepted = try await expired.execute(userID: account, lane: .read, pollKey: nil) {
            CloudResponse(status: 200)
        }
        #expect(accepted.status == 200)
        #expect(try records().isEmpty)
        print(
            "cooldown reader pid=\(ProcessInfo.processInfo.processIdentifier) blocked-lanes=4 isolated-user=ok isolated-profile=ok expired=removed"
        )
        if phase == "read" {
            // Only the test's own empty directory and fixed lock may remain.
            guard try fm.contentsOfDirectory(atPath: profile.path) == ["budget.lock"],
                try fm.contentsOfDirectory(atPath: root.path) == ["profile"]
            else { throw CloudTransportError.disk }
            try fm.removeItem(at: profile.appendingPathComponent("budget.lock"))
            try fm.removeItem(at: profile)
            try fm.removeItem(at: root)
        }
    }

    @Test func finalSuccessAndSecondaryDenialsPersistWhilePollHintsStayScoped() async throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = budget(in: root)
        let earlierReader = budget(in: root)
        let poll = try await writer.execute(userID: account, lane: .read, pollKey: "private") {
            CloudResponse(status: 304, headers: ["x-poll-interval": "240"])
        }
        #expect(poll.status == 304)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let result = try await writer.execute(userID: account, lane: .mutation, pollKey: nil) {
            CloudResponse(
                status: 201,
                headers: [
                    "x-ratelimit-remaining": "0", "x-ratelimit-reset": "1800000120",
                ])
        }
        #expect(result.status == 201)
        await verifyBlocked(earlierReader, lane: .read, seconds: 120)
        await verifyBlocked(budget(in: root), lane: .lfs, seconds: 120)
        let secondary = budget(in: root, after: 121)
        await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(181))) {
            try await secondary.execute(userID: account, lane: .read, pollKey: nil) {
                try RPFixture.json(["message": "secondary rate limit"], 403)
            }
        }
        await verifyBlocked(budget(in: root, after: 124), lane: .mutation, seconds: 181)
        let retry = budget(in: root, after: 182)
        await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(222))) {
            try await retry.execute(userID: account, lane: .signedPart, pollKey: nil) {
                CloudResponse(status: 503, headers: ["retry-after": "40"])
            }
        }
        await verifyBlocked(budget(in: root, after: 200), lane: .read, seconds: 222)

        // HTTP success can still contain GraphQL and per-item Batch errors.
        // Their explicit long deadlines take precedence over the 60s default.
        let pointer = try CloudLFSTests.pointer
        let wire = RPWire { call in
            if call.path == "/graphql" {
                return try RPFixture.json(
                    ["errors": [["type": "RATE_LIMITED", "message": "limit"]]],
                    headers: ["retry-after": "172"])
            }
            if call.path.hasSuffix("/batch") {
                return try RPFixture.json(
                    [
                        "objects": [
                            ["oid": pointer.oid, "size": pointer.size, "error": ["code": 429, "message": "limit"]]
                        ]
                    ],
                    headers: ["retry-after": "151"])
            }
            return nil
        }
        let graph = RPFixture.client(wire, budget: budget(in: root, after: 223))
        await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(395))) {
            try await graph.publish(
                RPFixture.repo, branch: "main", before: RPFixture.base, after: RPFixture.commit, batchID: UUID())
        }
        let restarted = budget(in: root, after: 394)
        await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(395))) {
            try await restarted.execute(userID: 42, lane: .read, pollKey: nil) {
                Issue.record("A GraphQL cooldown did not survive the restart")
                return CloudResponse(status: 200)
            }
        }
        let batch = RPFixture.client(wire, budget: budget(in: root, after: 396))
        await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(547))) {
            try await batch.downloadLFS(
                RPFixture.repo, branch: "main", pointer: pointer, to: root.appendingPathComponent("output"))
        }
        await RPFixture.requiredError(.rateLimited(until: clock.addingTimeInterval(547))) {
            try await budget(in: root, after: 546).execute(userID: 42, lane: .mutation, pollKey: nil) {
                Issue.record("A Batch cooldown did not survive the restart")
                return CloudResponse(status: 200)
            }
        }
    }

    @Test func concurrentPauseWritersCannotShortenADeadlineAndMemoryBudgetsStayIsolated() async throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        await withTaskGroup(of: Void.self) { group in
            for delay in [71, 71, 28, 54, 184, 72, 93, 90, 101, 360, 210, 46] {
                group.addTask {
                    _ = await budget(in: root).pause(userID: account, seconds: Double(delay))
                }
            }
        }
        await verifyBlocked(budget(in: root, after: 359), lane: .mutation, seconds: 360)
        let proposal = await budget(in: root, after: 40).pause(userID: account, seconds: 10)
        #expect(proposal == .rateLimited(until: clock.addingTimeInterval(360)))
        let transient = CloudRequestBudget(now: { clock })
        let success = try await transient.execute(userID: account, lane: .read, pollKey: nil) {
            CloudResponse(status: 200)
        }
        #expect(success.status == 200)
        if Bundle.main.bundleURL.pathExtension != "app" { #expect(CloudCooldowns.applicationDirectory == nil) }
    }

    @Test func unreadableOrLinkedDeadlineNeverCausesAnotherAccountToBeBlocked() async throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = root.appendingPathComponent("safe")
        _ = await budget(in: profile).pause(userID: account, seconds: 90)
        let path = try #require(
            try FileManager.default.contentsOfDirectory(atPath: profile.path).first(where: { $0.hasSuffix(".json") }
            ))
        let record = profile.appendingPathComponent(path)
        try Data("{".utf8).write(to: record, options: .atomic)
        let damaged = budget(in: profile)
        await RPFixture.requiredError(.disk) {
            try await damaged.execute(userID: account, lane: .read, pollKey: nil) {
                Issue.record("A damaged rate receipt was ignored")
                return CloudResponse(status: 200)
            }
        }
        let other = try await damaged.execute(userID: account + 1, lane: .read, pollKey: nil) {
            CloudResponse(status: 200)
        }
        #expect(other.status == 200)
        let external = root.appendingPathComponent("outside")
        let original = Data("unrelated".utf8)
        try original.write(to: external)
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createSymbolicLink(at: record, withDestinationURL: external)
        await RPFixture.requiredError(.disk) {
            try await damaged.execute(userID: account, lane: .mutation, pollKey: nil) {
                Issue.record("A linked rate receipt was followed")
                return CloudResponse(status: 200)
            }
        }
        _ = await budget(in: profile).pause(userID: account)
        #expect(try Data(contentsOf: external) == original)

        // Simulate an unavailable destination, without changing a file mode
        // or touching system volumes. Restore it and prove the deadline is
        // carried over on the next admission check.
        let blocked = root.appendingPathComponent("blocked")
        try original.write(to: blocked)
        let recovering = budget(in: blocked)
        let denied = await recovering.pause(userID: account, seconds: 88)
        #expect(denied == .rateLimited(until: clock.addingTimeInterval(88)))
        #expect(try Data(contentsOf: blocked) == original)
        try FileManager.default.removeItem(at: blocked)
        await verifyBlocked(recovering, lane: .read, seconds: 88)
        await verifyBlocked(budget(in: blocked, after: 31), lane: .mutation, seconds: 88)
    }
}
