#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

/// No server endpoints or trust exceptions are added to production builds.
/// This URLProtocol forwards only test requests to a private Node child via
/// pipes. The child validates an ephemeral CA and uses the actual TLS listener.
final class BrokerTestProcess: @unchecked Sendable {
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let lock = NSLock()

    init() throws {
        let env = ProcessInfo.processInfo.environment
        let path = try #require(env["REVIEWPLAN_BROKER_NODE"])
        let source =
            env["REVIEWPLAN_SOURCE_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = [source.appendingPathComponent("Service/test/swift-bridge.mjs").path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
    }

    func stop() {
        try? stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    func send(_ request: URLRequest, deny: Bool = false) throws -> [String: Any] {
        try lock.withLock {
            guard let url = request.url else { throw CloudAuthError.invalidResponse }
            var headers = [String: String]()
            for (key, value) in request.allHTTPHeaderFields ?? [:] { headers[key.lowercased()] = value }
            var payload = request.httpBody ?? Data()
            if payload.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 2048)
                while stream.hasBytesAvailable {
                    let n = stream.read(&bytes, maxLength: bytes.count)
                    guard n >= 0, payload.count < 65_536 else { throw CloudAuthError.invalidResponse }
                    if n == 0 { break }
                    payload.append(contentsOf: bytes.prefix(n))
                }
            }
            var data = try JSONSerialization.data(withJSONObject: [
                "method": request.httpMethod ?? "GET", "url": url.absoluteString,
                "headers": headers, "body": payload.base64EncodedString(), "deny": deny,
            ])
            data.append(10)
            try stdin.fileHandleForWriting.write(contentsOf: data)
            var reply = Data()
            while reply.last != 10 {
                let chunk = stdout.fileHandleForReading.availableData
                guard !chunk.isEmpty, reply.count < 65_536 else { throw CloudAuthError.invalidResponse }
                reply.append(chunk)
            }
            guard let response = try JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
                throw CloudAuthError.invalidResponse
            }
            return response
        }
    }
}

class BrokerBridgeRoute: URLProtocol {
    class var activeProcess: BrokerTestProcess? { nil }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            guard let child = type(of: self).activeProcess, let url = request.url else {
                throw CloudAuthError.invalidResponse
            }
            let result = try child.send(request)
            let events = result["frames"] as? String
            let type = events == nil ? "application/json" : "text/event-stream"
            guard let status = result["status"] as? Int,
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": type, "Cache-Control": "no-store"])
            else { throw CloudAuthError.invalidResponse }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let events {
                client?.urlProtocol(self, didLoad: Data(events.utf8))
            } else if let data = result["data"] {
                client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: data))
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: CloudAuthError.serviceUnavailable)
        }
    }
}

private final class BrokerTestRoute: BrokerBridgeRoute {
    nonisolated(unsafe) static var child: BrokerTestProcess?
    override class var activeProcess: BrokerTestProcess? { child }
}

@Test(
    .enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_BROKER_NODE"] != nil),
    .timeLimit(.minutes(1)))
func macRequestsRoundTripThroughLocalHTTPSBrokerAndConsumeSignedEvent() async throws {
    let child = try BrokerTestProcess()
    BrokerTestRoute.child = child
    defer { BrokerTestRoute.child = nil; child.stop() }
    let store = SimulatedKeychain()
    let auth = CloudAuth(
        store: store, http: CloudBrokerHTTP(protocolClasses: [BrokerTestRoute.self]),
        configuration: { AuthFixture.deployment })

    let denied = try await auth.beginSignIn()
    let negative = try child.send(URLRequest(url: denied.authorizationURL), deny: true)
    let refusedURL = try #require(URL(string: negative["callback"] as? String ?? ""))
    await #expect(throws: CancellationError.self) {
        try await auth.completeSignIn(transactionID: denied.transactionID, callback: refusedURL)
    }
    #expect(try store.read() == nil)

    let flow = try await auth.beginSignIn()
    let positive = try child.send(URLRequest(url: flow.authorizationURL))
    let callback = try #require(URL(string: positive["callback"] as? String ?? ""))
    let account = try await auth.completeSignIn(transactionID: flow.transactionID, callback: callback)
    #expect(account.userID == 740)
    let firstToken = try await auth.accessToken(userID: account.userID)
    let nextToken = try await auth.accessToken(userID: account.userID, rejectedToken: firstToken)
    #expect(firstToken != nextToken)
    #expect(try store.read()?.tokens.generation == 1)
    #expect(try store.read()?.awaitingAck == nil)

    let channel = CloudSubscription(installationID: 23, repositoryID: 71, branch: "main")
    var changed = false
    for try await event in await auth.events(userID: account.userID, subscriptions: [channel]) {
        if event.kind == "connected" { continue }
        changed = event.kind == "changed" && event.repositoryID == 71 && event.ref == "refs/heads/main"
        break
    }
    #expect(changed)
    try await auth.signOut()
    #expect(try store.read() == nil)
}
#endif
