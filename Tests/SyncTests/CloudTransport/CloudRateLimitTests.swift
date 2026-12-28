import Foundation
import Testing

@testable import StudyStore

private final class RPClock: @unchecked Sendable {
    private let lock = NSLock()
    private var timestamp = Date(timeIntervalSince1970: 1_800_000_000)
    var date: Date { lock.withLock { timestamp } }
    func advance(_ seconds: Int) {
        lock.withLock { timestamp = timestamp.addingTimeInterval(TimeInterval(seconds)) }
    }
}

private actor RPPeak {
    var active = 0, maximum = 0
    func begin() {
        active += 1
        maximum = max(maximum, active)
    }
    func end() { active -= 1 }
}

@Suite struct CloudRateLimitTests {
    @Test func pollDeadlineOnlyAffectsTheSpecificPollAndTheLastSuccessStillCounts() async throws {
        let clock = RPClock()
        let budget = CloudRequestBudget(mutationInterval: 0, now: { clock.date })
        let first = try await budget.execute(userID: 42, lane: .read, pollKey: "a") {
            CloudResponse(status: 304, headers: ["x-poll-interval": "90"])
        }
        #expect(first.status == 304)
        await RPFixture.requiredError(.rateLimited(until: clock.date.addingTimeInterval(90))) {
            try await budget.execute(userID: 42, lane: .read, pollKey: "a") {
                Issue.record("Duplicate poll bypassed cooldown")
                return CloudResponse(status: 200)
            }
        }
        let reset = clock.date.addingTimeInterval(120)
        let second = try await budget.execute(userID: 42, lane: .read, pollKey: "b") {
            CloudResponse(
                status: 200,
                headers: [
                    "x-ratelimit-remaining": "0", "x-ratelimit-reset": String(Int(reset.timeIntervalSince1970)),
                ])
        }
        #expect(second.status == 200)
        await RPFixture.requiredError(.rateLimited(until: reset)) {
            try await budget.execute(userID: 42, lane: .mutation, pollKey: nil) {
                Issue.record("Manual write bypassed provider cooldown")
                return CloudResponse(status: 200)
            }
        }
        #expect(
            try await budget.execute(userID: 7, lane: .read, pollKey: "a") {
                CloudResponse(status: 200)
            }.status == 200)
        clock.advance(121)
        #expect(
            try await budget.execute(userID: 42, lane: .read, pollKey: "a") {
                CloudResponse(status: 200)
            }.status == 200)
    }

    @Test func secondaryLimitBackoffBoundedRetryAfterAndGraphQLErrors() async throws {
        let clock = RPClock()
        let budget = CloudRequestBudget(mutationInterval: 0, now: { clock.date })
        for delay in [60, 120, 240] {
            await RPFixture.requiredError(.rateLimited(until: clock.date.addingTimeInterval(Double(delay)))) {
                try await budget.execute(userID: 42, lane: .read, pollKey: nil) {
                    try RPFixture.json(["message": "secondary rate limit"], 403)
                }
            }
            clock.advance(delay + 1)
        }
        await RPFixture.requiredError(.rateLimited(until: clock.date.addingTimeInterval(27))) {
            try await budget.execute(userID: 42, lane: .signedPart, pollKey: nil) {
                CloudResponse(status: 429, headers: ["retry-after": "27"])
            }
        }
        clock.advance(28)
        let wire = RPWire { call in
            if call.path == "/graphql" {
                return try RPFixture.json(["errors": [["type": "RATE_LIMITED", "message": "limit"]]])
            }
            return nil
        }
        let client = RPFixture.client(wire, budget: budget)
        await RPFixture.requiredError(.rateLimited(until: clock.date.addingTimeInterval(60))) {
            try await client.publish(
                RPFixture.repo, branch: "main", before: RPFixture.base,
                after: RPFixture.commit, batchID: UUID())
        }
        #expect(await wire.count("POST /graphql") == 1)
    }

    @Test func boundedReadAndLFSObjectLanesIncludeCancellation() async throws {
        let budget = CloudRequestBudget(mutationInterval: 0)
        let peak = RPPeak()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    _ = try await budget.execute(userID: 42, lane: .read, pollKey: nil) {
                        await peak.begin()
                        try await Task.sleep(for: .milliseconds(25))
                        await peak.end()
                        return CloudResponse(status: 200)
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await peak.maximum == 4)
        let objects = RPPeak()
        let workers = (0..<10).map { _ in
            Task {
                try await budget.withLFSObject(userID: 42) {
                    await objects.begin()
                    try? await Task.sleep(for: .milliseconds(30))
                    await objects.end()
                    try Task.checkCancellation()
                }
            }
        }
        for worker in workers.suffix(3) { worker.cancel() }
        for worker in workers { _ = try? await worker.value }
        #expect(await objects.maximum == 2)
        #expect(await objects.active == 0)
        try await budget.withLFSObject(userID: 42) { try Task.checkCancellation() }
    }
}
