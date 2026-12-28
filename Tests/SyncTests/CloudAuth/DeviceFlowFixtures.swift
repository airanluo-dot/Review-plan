#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

/// All OAuth time is virtual, including changes made while a response is in flight.
final class DeviceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = AuthFixture.epoch
    private var waits = [Int64]()
    private var deployment = CloudAuthConfiguration.github

    var now: Date { lock.withLock { Date(timeIntervalSince1970: Double(instant)) } }
    var delays: [Int64] { lock.withLock { waits } }
    var config: CloudAuthConfiguration {
        get { lock.withLock { deployment } }
        set { lock.withLock { deployment = newValue } }
    }

    func advance(_ seconds: Int64) { lock.withLock { instant += seconds } }

    func sleep(_ seconds: Int64) throws {
        try Task.checkCancellation()
        try lock.withLock {
            guard seconds > 0, waits.count < 64 else {
                Issue.record("Device polling did not terminate or requested a nonpositive interval")
                throw CancellationError()
            }
            waits.append(seconds)
            instant += seconds
        }
    }
}

/// Let the test revoke or change the session before an already sent reply arrives.
/// Release still delivers that reply after task cancellation, as a real transport may do.
final class DeviceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CheckedContinuation<Void, Never>?
    private var released = false
    private let arrival = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func suspend() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if released {
                    continuation.resume()
                } else {
                    pending = continuation
                    arrival.continuation.yield(())
                    arrival.continuation.finish()
                }
            }
        }
    }

    func awaitRequest() async throws {
        let events = arrival.stream
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            tasks.addTask {
                for await _ in events { return }
                throw CancellationError()
            }
            tasks.addTask {
                try await Task.sleep(for: .seconds(90))
                throw CloudTransportError.network
            }
            defer { tasks.cancelAll() }
            _ = try await tasks.next()
        }
        let reached = lock.withLock { pending != nil }
        try #require(reached, "Request did not reach the simulated wire")
    }

    func release() {
        let waiter = lock.withLock {
            released = true
            defer { pending = nil }
            return pending
        }
        waiter?.resume()
    }
}

struct DeviceReply: Sendable {
    static let code = String(repeating: "x", count: 40)
    static let shortCode = "MOCK-1234"

    let result: Result<CloudResponse, CloudTransportError>
    var gate: DeviceGate?

    func paused(_ gate: DeviceGate) -> Self { Self(result: result, gate: gate) }

    static func failure(_ kind: CloudTransportError) -> Self { Self(result: .failure(kind)) }

    static func raw(_ data: Data, status: Int = 200, type: String = "application/json", length: Int? = nil) -> Self
    {
        let headers = ["content-type": type, "content-length": String(length ?? data.count)]
        return Self(result: .success(.init(status: status, headers: headers, data: data)))
    }

    static func json(_ value: [String: Any], status: Int = 200) -> Self {
        guard let body = try? JSONSerialization.data(withJSONObject: value) else {
            Issue.record("Invalid synthetic OAuth response fixture")
            return .failure(.unsafeRoute)
        }
        return raw(body, status: status, type: "application/json; charset=utf-8")
    }

    static func grant(_ changes: [String: Any] = [:]) -> Self {
        let reply: [String: Any] = [
            "verification_uri": "https://github.com/login/device", "device_code": code, "user_code": shortCode,
            "expires_in": 900, "interval": 5,
        ]
        return json(reply.merging(changes) { _, new in new })
    }

    static func pair(_ generation: Int = 0, _ changes: [String: Any] = [:]) -> Self {
        let reply: [String: Any] = [
            "token_type": "Bearer", "access_token": "test-access-\(generation)", "expires_in": 28_800,
            "refresh_token": "test-refresh-\(generation)", "refresh_token_expires_in": 15_552_000,
        ]
        return json(reply.merging(changes) { _, new in new })
    }

    static func user(_ id: Int64 = 740, login: String = "fixture") -> Self { json(["id": id, "login": login]) }

    static func error(_ code: String, status: Int = 200) -> Self {
        json(["error": code, "error_description": "synthetic-detail-never-display"], status: status)
    }
}

/// A failed Keychain compare-and-swap leaves exactly the previous durable value.
struct DeviceWriteFault: CloudCredentialStore {
    enum Boundary { case login, pair, proof }
    let storage: SimulatedKeychain
    let boundary: Boundary

    func read() throws -> CloudCredential? { try storage.read() }

    func replace(_ expected: CloudCredential?, with next: CloudCredential?) throws {
        switch boundary {
        case .login where next?.tokens.generation == 0 && next?.refreshing == nil,
            .pair where next?.needsIdentityProof == true,
            .proof where expected?.needsIdentityProof == true && next?.needsIdentityProof == nil:
            throw CloudAuthError.keychain
        default: try storage.replace(expected, with: next)
        }
    }
}

/// One isolated peer per test. Keep a trace of routes only, with no request bodies,
/// authorization headers, grant codes or Keychain payloads in failure messages.
actor DevicePeer: CloudWire, CloudBrokerTransport {
    enum Route: Equatable { case grant, poll, refresh, identity }
    private(set) var routes: [Route] = []
    private var replies: ArraySlice<DeviceReply>
    private var issuedAccess: String?
    nonisolated let clock = DeviceClock()
    nonisolated let store: any CloudCredentialStore

    static func credential(lifetime: Int64 = 0, session: String = String(repeating: "s", count: 43))
        -> CloudCredential
    {
        let old = AuthFixture.credential(lifetime: lifetime, session: session)
        return CloudCredential(context: CloudAuthConfiguration.github.context, tokens: old.tokens)
    }

    init(_ replies: [DeviceReply], store: any CloudCredentialStore = SimulatedKeychain()) {
        self.replies = replies[...]
        self.store = store
    }

    nonisolated func client() -> CloudAuth {
        CloudAuth(
            store: store, http: self, device: .init(wire: self), sleep: { [clock] in try clock.sleep($0) },
            configuration: { [clock] in clock.config }, clock: { [clock] in clock.now })
    }

    private func receive(_ route: Route) async throws -> CloudResponse {
        routes.append(route)
        guard let next = replies.popFirst() else {
            Issue.record("Unexpected additional \(route) request")
            throw CloudTransportError.unsafeRoute
        }
        await next.gate?.suspend()
        return try next.result.get()
    }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        guard case .bytes(65_536) = sink, upload == nil, AcceleratedDownload.flow == nil,
            request.httpMethod == "POST", !request.httpShouldHandleCookies,
            request.cachePolicy == .reloadIgnoringLocalCacheData,
            request.value(forHTTPHeaderField: "Accept") == "application/json",
            request.value(forHTTPHeaderField: "Accept-Encoding") == "identity",
            request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
            request.value(forHTTPHeaderField: "Authorization") == nil,
            request.value(forHTTPHeaderField: "Cookie") == nil, request.value(forHTTPHeaderField: "Range") == nil,
            let data = request.httpBody, let form = String(data: data, encoding: .utf8)
        else {
            Issue.record("OAuth must use an isolated, bounded form POST")
            throw CloudTransportError.unsafeRoute
        }
        let client = "client_id=\(CloudAuthConfiguration.github.clientID)"
        let route: Route
        if request.url?.absoluteString == "https://github.com/login/device/code",
            form == client
        {
            route = .grant
        } else if request.url?.absoluteString == "https://github.com/login/oauth/access_token",
            form == client
                + "&device_code=\(DeviceReply.code)&grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code"
        {
            route = .poll
        } else if request.url?.absoluteString == "https://github.com/login/oauth/access_token",
            let credential = try store.read(), credential.refreshing != nil, credential.deviceRefreshStarted != nil,
            let encoded = credential.tokens.refreshToken.addingPercentEncoding(
                withAllowedCharacters:
                    .alphanumerics.union(CharacterSet(charactersIn: "-._~"))),
            form == client + "&grant_type=refresh_token&refresh_token=" + encoded
        {
            route = .refresh
        } else {
            Issue.record("Unexpected endpoint, form fields or unreserved refresh operation")
            throw CloudTransportError.unsafeRoute
        }
        let response = try await receive(route)
        if let tokens = try? JSONDecoder().decode(GitHubDeviceFlow.Tokens.self, from: response.data) {
            issuedAccess = tokens.access_token
        }
        return response
    }

    func identity(_ request: URLRequest, sink: CloudSink) async throws -> CloudResponse {
        let pending = try store.read()
        let expected = issuedAccess ?? pending?.tokens.accessToken
        guard case .bytes(262_144) = sink, AcceleratedDownload.flow != nil, request.httpMethod == "GET",
            request.url?.absoluteString == "https://api.github.com/user", request.httpBody == nil,
            let expected, request.value(forHTTPHeaderField: "Authorization") == "Bearer " + expected,
            request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json",
            request.value(forHTTPHeaderField: "Range") == nil
        else {
            Issue.record("Identity must be proved directly with the newly issued access token")
            throw CloudTransportError.unsafeRoute
        }
        if routes.last == .refresh {
            let savedBeforeProof = pending?.tokens.accessToken == expected && pending?.needsIdentityProof == true
            #expect(savedBeforeProof)
        }
        return try await receive(.identity)
    }

    func call(_ request: URLRequest) async throws -> Data {
        Issue.record("Unexpected broker request in direct mode")
        throw CloudAuthError.invalidResponse
    }

    func stream(_ request: URLRequest, onEvent: @escaping @Sendable (CloudEvent, UUID?) async throws -> Void)
        async throws
    {
        Issue.record("Unexpected event stream in direct mode")
        throw CloudAuthError.invalidResponse
    }
}
#endif
