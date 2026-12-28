#if os(macOS)
import Foundation
import Testing

@testable import StudyStore

private final class BrokerTestTime: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = AuthFixture.now

    var now: Date { lock.withLock { instant } }

    func advance(seconds: TimeInterval) {
        lock.withLock { instant = instant.addingTimeInterval(seconds) }
    }
}

private final class BusyBrokerRoute: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: url.path == "/v1/events" ? 503 : 429, httpVersion: "HTTP/1.1",
                headerFields: ["Retry-After": "240", "Content-Type": "application/json"])
        else {
            client?.urlProtocol(self, didFailWithError: CloudAuthError.serviceUnavailable)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"error":"rate-limited"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct BrokerOutageTests {
    @Test func aLostAckDoesNotTurnEachGitObjectIntoAnotherAttempt() async throws {
        let clock = BrokerTestTime()
        let probe = BrokerProbe(AuthFixture.credential(lifetime: 10), fault: .lostAck)
        let auth = CloudAuth(
            store: probe.store, http: probe, configuration: { AuthFixture.deployment }, clock: { clock.now })
        let issued = try await auth.accessToken(userID: 740)
        #expect(try probe.store.read()?.awaitingAck != nil)
        await probe.fail(nil)
        for _ in 0..<256 {
            let current = try await auth.accessToken(userID: 740)
            #expect(current == issued)
        }
        #expect(await probe.acknowledgements == 1)
        clock.advance(seconds: 5)
        _ = try await auth.accessToken(userID: 740)
        for _ in 0..<50 {
            if try probe.store.read()?.awaitingAck == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await probe.acknowledgements == 2)
        #expect(await probe.upstreamRotations == 1)
        #expect(try probe.store.read()?.awaitingAck == nil)
    }

    @Test func serviceRetryAfterSurvivesRedactionForSubscriptionsStreamsAndAcknowledgements() async throws {
        let broker = CloudBrokerHTTP(protocolClasses: [BusyBrokerRoute.self])
        let fixture = AuthFixture.credential()
        for endpoint in [CloudEndpoint.subscriptions, .events, .acknowledge] {
            let request = try endpoint.request(
                AuthFixture.deployment, session: fixture.tokens.session,
                body: endpoint == .events ? nil : ["fixture": "test"], channel: UUID())
            do {
                if endpoint == .events {
                    try await broker.stream(request) { _, _ in
                        Issue.record("A refused stream cannot deliver frames")
                    }
                } else {
                    _ = try await broker.call(request)
                }
                Issue.record("Rate limiting was ignored")
            } catch let cooldown as CloudServiceDelay {
                #expect(cooldown.seconds == 240)
            }
        }
    }
}
#endif
