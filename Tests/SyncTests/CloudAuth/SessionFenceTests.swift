#if os(macOS)
import Foundation
import Testing

@testable import StudyStore

/// Simulates the shared credential record and app configuration being replaced
/// by another window or process. No real Keychain, broker or GitHub account.
private final class LoginFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var config = AuthFixture.deployment
    let store = SimulatedKeychain(AuthFixture.credential())
    let channel = CloudSubscription(installationID: 23, repositoryID: 71, branch: "main")

    func auth(_ service: any CloudBrokerTransport) -> CloudAuth {
        CloudAuth(
            store: store, http: service,
            configuration: { self.lock.withLock { self.config } }, clock: { AuthFixture.now })
    }

    func replaceLogin(otherService: Bool) throws {
        let next =
            try otherService
            ? CloudAuthConfiguration(
                brokerURL: "https://second.example.invalid",
                clientID: "another-client", appSlug: "secondary")
            : AuthFixture.deployment
        let pair = AuthFixture.credential(session: String(repeating: "b", count: 43)).tokens
        let login = CloudCredential(context: next.context, tokens: pair)
        try store.replace(store.read(), with: login)
        lock.withLock { config = next }
    }
}

private actor HeldService: CloudBrokerTransport {
    enum Point { case subscribe, deliver, reconnect, logout, refresh }
    private let point: Point
    private var held: CheckedContinuation<Void, Never>?
    private(set) var requests = [String]()
    private(set) var heldOnce = false

    init(_ point: Point) { self.point = point }

    private func suspend(_ whereAt: Point) async {
        guard point == whereAt, !heldOnce else { return }
        heldOnce = true
        await withCheckedContinuation { held = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }

    func waitUntilHeld() async throws {
        for _ in 0..<250 {
            if held != nil { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        throw CloudAuthError.serviceUnavailable
    }

    func identity(_ request: URLRequest, sink: CloudSink) async throws -> CloudResponse {
        throw CloudAuthError.invalidResponse
    }

    func call(_ request: URLRequest) async throws -> Data {
        let url = try #require(request.url)
        #expect(url.host == "broker.example.invalid")
        requests.append((request.httpMethod ?? "") + " " + url.path)
        if url.path == "/v1/events/subscriptions" && request.httpMethod == "POST" { await suspend(.subscribe) }
        if url.path == "/v1/auth/session" { await suspend(.logout) }
        if url.path == "/v1/auth/refresh" {
            await suspend(.refresh)
            return try JSONEncoder().encode(AuthFixture.credential(generation: 1).tokens)
        }
        return Data()
    }

    func stream(
        _ request: URLRequest, onEvent: @escaping @Sendable (CloudEvent, UUID?) async throws -> Void
    ) async throws {
        #expect(request.url?.host == "broker.example.invalid")
        requests.append("GET /v1/events")
        try await onEvent(.init(kind: "connected"), nil)
        if point == .reconnect { return }
        await suspend(.deliver)
        try await onEvent(.init(kind: "changed", repositoryID: 71, ref: "refs/heads/main"), UUID())
    }
}

@Suite struct SessionFenceTests {
    @Test func wrongDeploymentBlocksCachedTokenEventAndLocalValidationBeforeNetwork() async throws {
        let fixture = LoginFixture()
        let service = HeldService(.deliver)
        let auth = fixture.auth(service)
        let old = try #require(try await auth.account())
        try fixture.replaceLogin(otherService: true)
        let next = try #require(try await auth.account())
        #expect(next.userID == old.userID && next.credentialContext != old.credentialContext)
        await #expect(throws: CloudAuthError.configurationChanged) {
            try await auth.validateSession(userID: old.userID, expectedContext: old.credentialContext)
        }
        await #expect(throws: CloudAuthError.configurationChanged) {
            try await auth.accessToken(userID: old.userID, expectedContext: old.credentialContext)
        }
        await #expect(throws: CloudAuthError.configurationChanged) {
            for try await _ in await auth.events(
                userID: old.userID,
                subscriptions: [fixture.channel], expectedContext: old.credentialContext)
            {
                Issue.record("A stale deployment produced an event")
            }
        }
        try await auth.validateSession(
            userID: next.userID, expectedContext: next.credentialContext,
            expectedSessionID: next.sessionID)
        #expect(await service.requests.isEmpty)
    }

    @Test func sameUserAndServiceReloginCancelsOldTasksAndStaleSignout() async throws {
        let fixture = LoginFixture()
        let service = HeldService(.deliver)
        let auth = fixture.auth(service)
        let old = try #require(try await auth.account())
        try fixture.replaceLogin(otherService: false)
        let next = try #require(try await auth.account())
        #expect(old.userID == next.userID && old.credentialContext == next.credentialContext)
        #expect(next.sessionID != old.sessionID)
        await #expect(throws: CancellationError.self) {
            try await auth.validateSession(
                userID: old.userID, expectedContext: old.credentialContext,
                expectedSessionID: old.sessionID)
        }
        await #expect(throws: CancellationError.self) {
            try await auth.accessToken(
                userID: old.userID, expectedContext: old.credentialContext,
                expectedSessionID: old.sessionID)
        }
        await #expect(throws: CancellationError.self) { try await auth.signOut(expectedSessionID: old.sessionID) }
        for try await _ in await auth.events(
            userID: old.userID, subscriptions: [fixture.channel],
            expectedContext: old.credentialContext, expectedSessionID: old.sessionID)
        {
            Issue.record("A previous login's channel produced an event")
        }
        #expect(try await auth.account() == next)
        #expect(await service.requests.isEmpty)
    }

    @Test func localFenceNeverRefreshesAndSessionIdentitySurvivesRotationAndRestart() async throws {
        let probe = BrokerProbe(AuthFixture.credential(lifetime: 1))
        let auth = probe.client()
        let first = try #require(try await auth.account())
        #expect(first.sessionID != AuthFixture.credential().tokens.session)
        let sameBundleElsewhere = CloudCredential(
            context: "different-deployment", tokens: AuthFixture.credential().tokens)
        #expect(first.sessionID != sameBundleElsewhere.sessionID)
        try await auth.validateSession(
            userID: first.userID, expectedContext: first.credentialContext,
            expectedSessionID: first.sessionID)
        #expect(await probe.requests.isEmpty)
        _ = try await auth.accessToken(
            userID: first.userID, expectedContext: first.credentialContext,
            expectedSessionID: first.sessionID)
        let restarted = probe.client()
        let second = try #require(try await restarted.account())
        #expect(first.sessionID == second.sessionID && first.credentialContext == second.credentialContext)
        try await restarted.validateSession(
            userID: first.userID, expectedContext: first.credentialContext,
            expectedSessionID: first.sessionID)
        #expect(await probe.upstreamRotations == 1)
    }

    @Test func lateSubscriptionAndEventCannotCrossAnAuthorityChange() async throws {
        for point in [HeldService.Point.subscribe, .deliver] {
            for other in [true, false] {
                let fixture = LoginFixture()
                let service = HeldService(point)
                let auth = fixture.auth(service)
                let old = try #require(try await auth.account())
                let events = await auth.events(
                    userID: old.userID, subscriptions: [fixture.channel],
                    expectedContext: old.credentialContext, expectedSessionID: old.sessionID)
                try await service.waitUntilHeld()
                try fixture.replaceLogin(otherService: other)
                await service.release()
                var seen = [String]()
                do {
                    for try await event in events { seen.append(event.kind) }
                    #expect(!other)
                } catch CloudAuthError.configurationChanged { #expect(other) }
                #expect(!seen.contains("changed"))
                let trace = await service.requests
                #expect(trace.filter { $0.hasPrefix("POST") }.count == 1)
                #expect(trace.filter { $0.hasPrefix("GET") }.count == (point == .deliver ? 1 : 0))
                #expect(await auth.eventCursors.isEmpty)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func reconnectRechecksTheCurrentServiceBeforeResendingBranchMetadata() async throws {
        let fixture = LoginFixture()
        let service = HeldService(.reconnect)
        let auth = fixture.auth(service)
        let old = try #require(try await auth.account())
        var switched = false
        do {
            for try await event in await auth.events(
                userID: old.userID, subscriptions: [fixture.channel],
                expectedContext: old.credentialContext, expectedSessionID: old.sessionID)
            {
                if !switched && event.kind == "offline" {
                    try fixture.replaceLogin(otherService: true)
                    switched = true
                }
            }
            Issue.record("A changed deployment did not stop the old event listener")
        } catch CloudAuthError.configurationChanged {}
        #expect(switched)
        #expect(await service.requests == ["POST /v1/events/subscriptions", "GET /v1/events"])
    }

    @Test @MainActor func localLogoutNotifiesBeforeTheRemoteRequestCanFinish() async throws {
        let fixture = LoginFixture()
        let service = HeldService(.logout)
        let auth = fixture.auth(service)
        let old = try #require(try await auth.account())
        var notified = false
        let worker = Task {
            try await auth.signOut(expectedSessionID: old.sessionID) {
                #expect((try? fixture.store.read()) == nil)
                notified = true
            }
        }
        try await service.waitUntilHeld()
        #expect(notified)
        #expect(try await auth.account() == nil)
        await #expect(throws: CloudAuthError.reauthorizationRequired) {
            try await auth.validateSession(userID: old.userID, expectedContext: old.credentialContext)
        }
        try fixture.replaceLogin(otherService: false)
        await service.release()
        try await worker.value
        let replacement = try #require(try await auth.account())
        #expect(replacement.userID == old.userID && replacement.sessionID != old.sessionID)
        #expect(await service.requests == ["DELETE /v1/auth/session"])
    }

    @Test func aRefreshReplyArrivingAfterReloginCannotUpdateTheReplacementRecord() async throws {
        let fixture = LoginFixture()
        let service = HeldService(.refresh)
        try fixture.store.replace(fixture.store.read(), with: AuthFixture.credential(lifetime: 5))
        let auth = fixture.auth(service)
        let previous = try #require(try await auth.account())
        let call = Task {
            try await auth.accessToken(
                userID: previous.userID, expectedContext: previous.credentialContext,
                expectedSessionID: previous.sessionID)
        }
        try await service.waitUntilHeld()
        let pending = try #require(try fixture.store.read())
        try #require(pending.refreshing != nil)
        let replacement = AuthFixture.credential(session: String(repeating: "n", count: 43))
        try fixture.store.replace(pending, with: replacement)
        await service.release()
        await #expect(throws: CancellationError.self) { _ = try await call.value }
        #expect(try fixture.store.read() == replacement)
        #expect(await service.requests == ["POST /v1/auth/refresh"])
        #expect(try await auth.account()?.sessionID == replacement.sessionID)
    }

    @Test func aRejectedTokenWithAnExpiredServiceSessionAppearsAsReauthorizationRequired() async throws {
        let old = AuthFixture.credential(lifetime: 30)
        let prior = old.tokens
        let bundle = CloudTokenBundle(
            userID: prior.userID, login: prior.login, accessToken: prior.accessToken,
            refreshToken: prior.refreshToken, session: prior.session,
            generation: prior.generation, expiresAt: prior.expiresAt,
            refreshExpiresAt: prior.refreshExpiresAt, sessionExpiresAt: AuthFixture.epoch - 1)
        let probe = BrokerProbe(CloudCredential(context: old.context, tokens: bundle))
        let auth = probe.client()
        let account = try #require(try await auth.account())
        #expect(!account.requiresReauthorization)
        // A valid GitHub token can still be used directly. If GitHub explicitly
        // rejects it, a dead service session cannot perform another grant.
        _ = try await auth.accessToken(userID: prior.userID)
        await #expect(throws: CloudAuthError.reauthorizationRequired) {
            try await auth.accessToken(userID: prior.userID, rejectedToken: prior.accessToken)
        }
        #expect(try await auth.account()?.requiresReauthorization == true)
        await #expect(throws: CloudAuthError.reauthorizationRequired) {
            try await auth.validateSession(userID: prior.userID, expectedContext: old.context)
        }
        #expect(await probe.requests.isEmpty)
    }

    @Test func cancellingOneListenerRetiresOnlyThatChannelAndDropsALateFrame() async throws {
        let fixture = LoginFixture()
        let service = HeldService(.deliver)
        let auth = fixture.auth(service)
        let account = try #require(try await auth.account())
        let consumer = Task {
            for try await event in await auth.events(
                userID: account.userID, subscriptions: [fixture.channel],
                expectedContext: account.credentialContext, expectedSessionID: account.sessionID)
            {
                #expect(event.kind != "changed")
            }
        }
        try await service.waitUntilHeld()
        consumer.cancel()
        await service.release()
        _ = await consumer.result
        for _ in 0..<100 {
            if await service.requests.count == 3 { break }
            try await Task.sleep(for: .milliseconds(4))
        }
        #expect(
            await service.requests == [
                "POST /v1/events/subscriptions", "GET /v1/events", "DELETE /v1/events/subscriptions",
            ])
        #expect(await auth.channels.isEmpty)
        #expect(await auth.eventCursors.isEmpty)
        #expect(try await auth.account() == account)
    }

    @Test func visuallyEquivalentGitRefsDoNotReuseTheWrongChannel() {
        let nfc = CloudSubscription(installationID: 23, repositoryID: 71, branch: "caf\u{e9}")
        let nfd = CloudSubscription(installationID: 23, repositoryID: 71, branch: "cafe\u{301}")
        #expect(nfc != nfd)
    }
}
#endif
