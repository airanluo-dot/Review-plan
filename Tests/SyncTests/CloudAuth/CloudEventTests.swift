#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

@Suite struct CloudEventTests {
    private let subscription = CloudSubscription(installationID: 23, repositoryID: 71, branch: "main")

    @Test func eventPayloadsRequireValidIDsAndBoundedFrames() throws {
        func parse(_ source: String) throws -> [(CloudEvent, UUID?)] {
            var decoder = CloudEventParser()
            return try source.utf8.compactMap { try decoder.feed($0) }
        }
        let id = UUID()
        let line = #"data: {"kind":"changed","repositoryID":71,"ref":"refs/heads/main"}"#
        let result = try parse(
            ": heartbeat\r\n\r\nid: \(id)\r\n\(line)\r\n\r\ndata: {\"kind\":\"resync-required\"}\n\n")
        #expect(result.count == 2)
        #expect(result[0].0.kind == "changed" && result[0].1 == id)
        #expect(result[1].0.kind == "resync-required" && result[1].1 == nil)
        for invalid in [
            "id: broken\n", "\(line)\n\n", "id: \(id)\nid: \(id)\n", "data: {\"kind\":\"connected\"}\n\n",
            "data: {\"kind\":\"invalid\"}\n\n", "data: {}\n\n", "data: []\n", String(repeating: "x", count: 4097),
        ] {
            #expect(throws: CloudAuthError.invalidResponse) { try parse(invalid) }
        }
    }

    @Test func eventChannelCarriesOnlyHintsForTheSelectedRepositoryAndBranch() async throws {
        let probe = BrokerProbe(AuthFixture.credential())
        let auth = probe.client()
        let stream = await auth.events(userID: 740, subscriptions: [subscription])
        var events = [CloudEvent]()
        for try await event in stream {
            events.append(event)
            if events.count == 3 { break }
        }
        #expect(events.map(\.kind) == ["connected", "changed", "resync-required"])
        #expect(events[1].repositoryID == subscription.repositoryID)
        #expect(events[1].ref == "refs/heads/main")
        try await auth.signOut()
        #expect(await auth.channels.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func disconnectReauthorizesAndResumesUsingTheBoundEventCursor() async throws {
        let probe = BrokerProbe(AuthFixture.credential(), fault: .disconnectOnce)
        let auth = probe.client()
        var received = [String]()
        for try await event in await auth.events(userID: 740, subscriptions: [subscription]) {
            received.append(event.kind)
            if received.count == 5 { break }
        }
        #expect(received == ["connected", "changed", "offline", "connected", "resync-required"])
        #expect(await probe.subscriptionCount == 2)
        try await auth.signOut()
    }

    @Test func wrongRepositoryAndBranchAreRejectedAndCannotMarkSynchronized() async throws {
        for fault in [BrokerProbe.Fault.otherEvent, .wrongRef] {
            let auth = BrokerProbe(AuthFixture.credential(), fault: fault).client()
            var received = [String]()
            do {
                for try await event in await auth.events(userID: 740, subscriptions: [subscription]) {
                    received.append(event.kind)
                }
                Issue.record("Wrong channel was accepted")
            } catch CloudAuthError.subscriptionDenied {}
            #expect(received == ["connected", "offline"])
        }
    }

    @Test func disabledAndUnavailableChannelsFallBackWithoutLosingValidCredentials() async throws {
        let config = try CloudAuthConfiguration(
            brokerURL: AuthFixture.service, clientID: "fixture-client", appSlug: "reviewplan-fixture",
            eventsEnabled: false)
        let disabled = BrokerProbe(AuthFixture.credential())
        let auth = disabled.client(config: config)
        for try await event in await auth.events(userID: 740, subscriptions: [subscription]) {
            #expect(event.kind == "offline")
        }
        #expect(await disabled.requests.isEmpty)

        let other = BrokerProbe(AuthFixture.credential(), fault: .eventOffline)
        let fallback = other.client()
        for try await event in await fallback.events(userID: 740, subscriptions: [subscription]) {
            #expect(event.kind == "offline")
            break
        }
        #expect(try await fallback.accessToken(userID: 740) == AuthFixture.credential().tokens.accessToken)
        try await fallback.signOut()
    }

    @Test func signOutDuringRefreshCannotRestoreAStaleCredential() async throws {
        let probe = BrokerProbe(AuthFixture.credential(lifetime: 1))
        await probe.makeSlow()
        let auth = probe.client()
        let refresh = Task { try await auth.accessToken(userID: 740) }
        for _ in 0..<100 {
            if await probe.upstreamRotations == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        try await auth.signOut()
        if case .success = await refresh.result { Issue.record("An old session was restored") }
        #expect(try probe.store.read() == nil)
        #expect(await probe.acknowledgements == 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEW_PLAN_KEYCHAIN_TESTS"] == "1"))
    func isolatedLoginKeychainStoresWholeGenerationAndRejectsStaleReplace() throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-Auth-\(id)")
        let item = CloudKeychain(account: "Test-\(id)", lock: root.appendingPathComponent("lock"))
        let reader = CloudKeychain(account: item.account, lock: item.lock)
        let other = CloudKeychain(account: "Other-\(id)", lock: item.lock)
        defer {
            if let remaining = try? item.read() { try? item.replace(remaining, with: nil) }
            try? FileManager.default.removeItem(at: root)
        }
        #expect(try item.read() == nil)
        let old = AuthFixture.credential()
        try item.replace(nil, with: old)
        #expect(try reader.read() == old)
        #expect(try other.read() == nil)
        var pending = old
        pending.refreshing = UUID()
        try reader.replace(old, with: pending)
        #expect(throws: CloudAuthError.refreshInProgress) { try item.replace(old, with: nil) }
        var next = AuthFixture.credential(generation: 1)
        next.awaitingAck = pending.refreshing
        try item.replace(pending, with: next)
        #expect(try reader.read() == next)
        #expect(try Data(contentsOf: item.lock).isEmpty)
        try reader.replace(next, with: nil)
        #expect(try item.read() == nil)
    }
}
#endif
