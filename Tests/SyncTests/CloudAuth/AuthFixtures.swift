#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

enum AuthFixture {
    static let epoch: Int64 = 1_800_000_000
    static let now = Date(timeIntervalSince1970: Double(epoch))
    static let service = "https://broker.example.invalid"
    static let deployment = try! CloudAuthConfiguration(
        brokerURL: service, clientID: "fixture-client", appSlug: "reviewplan-fixture")
    static let ticket = String(repeating: "t", count: 43)

    static func credential(
        userID: Int64 = 740, generation: Int64 = 0, lifetime: Int64 = 600,
        session: String = String(repeating: "s", count: 43)
    ) -> CloudCredential {
        let bundle = CloudTokenBundle(
            userID: userID, login: "fixture", accessToken: "test-access-\(generation)",
            refreshToken: "test-refresh-\(generation)", session: session, generation: generation,
            expiresAt: epoch + lifetime, refreshExpiresAt: epoch + 1000, sessionExpiresAt: epoch + 1500)
        return CloudCredential(context: deployment.context, tokens: bundle)
    }

    static func callback(_ id: UUID) -> URL {
        URL(string: "reviewplan-auth://github/callback?transactionID=\(id.uuidString)&ticket=\(ticket)")!
    }
}

final class SimulatedKeychain: CloudCredentialStore, @unchecked Sendable {
    enum Failure { case read, markOperation, replacePair, acknowledge }

    private let lock = NSLock()
    private var current: CloudCredential?
    private var fault: Failure?

    init(_ current: CloudCredential? = nil) { self.current = current }

    func fail(_ fault: Failure?) { lock.withLock { self.fault = fault } }

    func read() throws -> CloudCredential? {
        try lock.withLock {
            if fault == .read { throw CloudAuthError.keychain }
            return current
        }
    }

    func replace(_ expected: CloudCredential?, with next: CloudCredential?) throws {
        try lock.withLock {
            guard current == expected else { throw CloudAuthError.refreshInProgress }
            if fault == .markOperation && next?.refreshing != nil { throw CloudAuthError.keychain }
            if fault == .replacePair && next?.awaitingAck != nil { throw CloudAuthError.keychain }
            if fault == .acknowledge && expected?.awaitingAck != nil { throw CloudAuthError.keychain }
            current = next
        }
    }
}

actor BrokerProbe: CloudBrokerTransport {
    enum Fault {
        case offline, rejectedRefresh, staleGeneration, otherAccount, lostRefreshReply, lostAck, forgedAuthorization
        case invalidCallback, forgedState, expired, otherEvent, wrongRef, eventOffline, badLength, badType,
            identityDenied, disconnectOnce
    }

    nonisolated let store: SimulatedKeychain
    var fault: Fault?
    var requests: [String] = []
    var operationIDs: [UUID] = []
    var upstreamRotations = 0
    var acknowledgements = 0
    var slow = false
    var subscriptionCount = 0
    var lastChannel: String?
    let eventID = UUID()
    let authorized = AuthFixture.credential()
    let transaction = UUID()

    init(_ initial: CloudCredential? = nil, fault: Fault? = nil) {
        store = SimulatedKeychain(initial)
        self.fault = fault
    }

    nonisolated func client(config: CloudAuthConfiguration? = AuthFixture.deployment) -> CloudAuth {
        CloudAuth(store: store, http: self, configuration: { config }, clock: { AuthFixture.now })
    }

    func fail(_ fault: Fault?) { self.fault = fault }
    func makeSlow() { slow = true }

    func identity(_ request: URLRequest, sink: CloudSink) async throws -> CloudResponse {
        #expect(AcceleratedDownload.flow != nil)
        guard case .bytes(let limit) = sink, limit == 256 * 1024 else { throw CloudAuthError.invalidResponse }
        let data = try await call(request)
        var headers = ["content-type": "application/json; charset=utf-8"]
        if fault == .badLength { headers["content-length"] = "1" }
        if fault == .badType { headers["content-type"] = "text/html" }
        return CloudResponse(status: fault == .identityDenied ? 403 : 200, headers: headers, data: data)
    }

    func call(_ request: URLRequest) async throws -> Data {
        let url = try #require(request.url)
        let path = url.path
        #expect(url.scheme == "https")
        #expect(url.query == nil)
        #expect(url.fragment == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        requests.append(path)
        if fault == .offline { throw CloudAuthError.serviceUnavailable }
        if path == "/user" {
            #expect(url.absoluteString == "https://api.github.com/user")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + authorized.tokens.accessToken)
            return Data(fault == .otherAccount ? #"{"id":741}"#.utf8 : #"{"id":740}"#.utf8)
        }
        #expect(url.host() == "broker.example.invalid")
        if path == "/v1/auth/start" {
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body.count == 3)
            #expect(body["clientID"] == AuthFixture.deployment.clientID)
            #expect(body["callback"] == "reviewplan-mac")
            let challenge = try #require(body["challenge"])
            #expect(CloudTokenBundle.validSecret(challenge))
            let state = String(repeating: "r", count: 43)
            let host = fault == .forgedAuthorization ? "untrusted.invalid" : "github.com"
            var components = URLComponents(string: "https://\(host)/login/oauth/authorize")!
            components.queryItems = [
                .init(name: "client_id", value: body["clientID"]),
                .init(name: "state", value: fault == .forgedState ? "unexpected" : state),
                .init(
                    name: "redirect_uri",
                    value: fault == .invalidCallback
                        ? "https://untrusted.invalid" : AuthFixture.service + "/v1/auth/github/callback"),
                .init(name: "scope", value: "offline_access"),
                .init(name: "code_challenge_method", value: "S256"),
                .init(name: "code_challenge", value: challenge),
                .init(name: "prompt", value: "select_account"),
            ]
            return try JSONSerialization.data(withJSONObject: [
                "transactionID": transaction.uuidString, "state": state,
                "expiresAt": AuthFixture.epoch + (fault == .expired ? -1 : 600),
                "authorizationURL": components.url!.absoluteString,
            ])
        }
        if path == "/v1/auth/redeem" || path == "/v1/auth/transaction" {
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body["transactionID"] == transaction.uuidString)
            #expect(CloudTokenBundle.validSecret(body["verifier"] ?? ""))
            if path == "/v1/auth/transaction" {
                #expect(request.httpMethod == "DELETE")
                return Data()
            }
            #expect(body["ticket"] == AuthFixture.ticket)
            return try JSONEncoder().encode(authorized.tokens)
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + authorized.tokens.session)
        if path == "/v1/auth/session" {
            #expect(request.httpMethod == "DELETE")
            return Data()
        }
        if path == "/v1/events/subscriptions" {
            #expect(request.value(forHTTPHeaderField: "X-ReviewPlan-Channel") != nil)
            if request.httpMethod == "DELETE" { return Data() }
            subscriptionCount += 1
            if fault == .eventOffline { throw CloudAuthError.serviceUnavailable }
            #expect(request.httpMethod == "POST")
            return Data()
        }
        let raw = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let operationID = try #require(UUID(uuidString: body["operationID"] as? String ?? ""))
        let item = try #require(try store.read())
        let generation = try #require(body["generation"] as? Int64)
        #expect(generation == item.tokens.generation)
        if path == "/v1/auth/refresh/ack" {
            #expect(item.awaitingAck == operationID)
            #expect(item.refreshing == nil)
            #expect(body["refreshToken"] == nil)
            acknowledgements += 1
            if fault == .lostAck { throw CloudAuthError.serviceUnavailable }
            return Data()
        }
        #expect(path == "/v1/auth/refresh")
        #expect(item.refreshing == operationID)
        #expect(body["refreshToken"] as? String == item.tokens.refreshToken)
        if !operationIDs.contains(operationID) { upstreamRotations += 1 }
        operationIDs.append(operationID)
        if slow { try await Task.sleep(for: .milliseconds(90)) }
        if fault == .rejectedRefresh { throw CloudAuthError.reauthorizationRequired }
        if fault == .lostRefreshReply { throw CloudAuthError.serviceUnavailable }
        let pair = AuthFixture.credential(
            userID: fault == .otherAccount ? 741 : 740,
            generation: fault == .staleGeneration ? generation : generation + 1)
        return try JSONEncoder().encode(pair.tokens)
    }

    func stream(
        _ request: URLRequest, onEvent: @escaping @Sendable (CloudEvent, UUID?) async throws -> Void
    ) async throws {
        #expect(request.url?.query == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + authorized.tokens.session)
        #expect(request.value(forHTTPHeaderField: "X-ReviewPlan-Channel") != nil)
        try await onEvent(.init(kind: "connected"), nil)
        if fault == .disconnectOnce {
            let channel = try #require(request.value(forHTTPHeaderField: "X-ReviewPlan-Channel"))
            if let lastChannel {
                #expect(lastChannel == channel)
                #expect(request.value(forHTTPHeaderField: "Last-Event-ID") == eventID.uuidString)
                try await onEvent(.init(kind: "resync-required"), nil)
                try await Task.sleep(for: .seconds(60))
            } else {
                self.lastChannel = channel
                #expect(request.value(forHTTPHeaderField: "Last-Event-ID") == nil)
                try await onEvent(.init(kind: "changed", repositoryID: 71, ref: "refs/heads/main"), eventID)
            }
            return
        }
        try await onEvent(
            .init(
                kind: "changed", repositoryID: fault == .otherEvent ? 88 : 71,
                ref: fault == .wrongRef ? "refs/heads/other" : "refs/heads/main"), UUID())
        try await onEvent(.init(kind: "resync-required"), nil)
        try await Task.sleep(for: .seconds(60))
    }
}
#endif
