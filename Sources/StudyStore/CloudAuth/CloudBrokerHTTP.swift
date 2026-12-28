#if os(macOS)
import Foundation

enum CloudEndpoint: String {
    case start = "auth/start"
    case cancel = "auth/transaction"
    case redeem = "auth/redeem"
    case refresh = "auth/refresh"
    case acknowledge = "auth/refresh/ack"
    case logout = "auth/session"
    case subscriptions = "events/subscriptions"
    case events

    func request(
        _ config: CloudAuthConfiguration, session: String? = nil,
        body: (any Encodable)? = nil, channel: UUID? = nil, cursor: UUID? = nil
    ) throws -> URLRequest {
        guard let brokerURL = config.brokerURL else { throw CloudAuthError.configurationChanged }
        var request = URLRequest(url: brokerURL.appending(path: "v1/\(rawValue)"))
        switch self {
        case .logout, .cancel: request.httpMethod = "DELETE"
        case .events: request.httpMethod = "GET"
        case .subscriptions: request.httpMethod = body == nil ? "DELETE" : "POST"
        default: request.httpMethod = "POST"
        }
        if let session {
            guard CloudTokenBundle.validSecret(session) else { throw CloudAuthError.keychain }
            request.setValue("Bearer " + session, forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue(self == .events ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if let channel { request.setValue(channel.uuidString, forHTTPHeaderField: "X-ReviewPlan-Channel") }
        if let cursor { request.setValue(cursor.uuidString, forHTTPHeaderField: "Last-Event-ID") }
        request.timeoutInterval = self == .events ? 50 : ([.logout, .cancel, .acknowledge].contains(self) ? 8 : 30)
        return request
    }
}

/// Internal retry signal. Retain only a bounded duration, never the response,
/// service URL or its headers. A delay beyond a device session ends that use.
struct CloudServiceDelay: Error, Equatable, Sendable {
    let seconds: Int64

    init?(_ response: HTTPURLResponse) {
        guard [429, 503].contains(response.statusCode), let path = response.url?.path,
            ["/v1/events", "/v1/events/subscriptions", "/v1/auth/refresh/ack"].contains(path),
            let delay = DownloadHTTPFailure(response).retryAfter, delay.isFinite, delay > 0
        else { return nil }
        seconds = Int64(min(366 * 86_400, delay.rounded(.up)))
    }
}

protocol CloudBrokerTransport: Sendable {
    func identity(_ request: URLRequest, sink: CloudSink) async throws -> CloudResponse
    func call(_ request: URLRequest) async throws -> Data
    func stream(
        _ request: URLRequest, onEvent: @escaping @Sendable (CloudEvent, UUID?) async throws -> Void
    ) async throws
}

/// The authentication client operates independently of sync transport. A broker
/// outage cannot redirect an existing token or a request to github.com.
final class CloudBrokerHTTP: CloudBrokerTransport, @unchecked Sendable {
    final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let identityWire: CloudURLSession
    private let session: URLSession
    private let eventSession: URLSession

    init(protocolClasses: [URLProtocol.Type]? = nil) {
        identityWire = CloudURLSession(protocolClasses: protocolClasses)
        let config = URLSessionConfiguration.ephemeral
        if let protocolClasses { config.protocolClasses = protocolClasses }
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForResource = 900
        session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        // Long-running event streams must not occupy the sockets used for
        // logins, refresh, acknowledgement or immediate logout.
        config.httpMaximumConnectionsPerHost = 64
        eventSession = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
        eventSession.invalidateAndCancel()
    }

    // Initial identity is checked using the newly redeemed UAT only. The
    // normal token provider might still belong to the previous account.
    func identity(_ request: URLRequest, sink: CloudSink) async throws -> CloudResponse {
        guard request.url?.absoluteString == "https://api.github.com/user", request.httpMethod == "GET",
            case .bytes(let limit) = sink, limit == 256 * 1024
        else { throw CloudAuthError.invalidResponse }
        return try await identityWire.send(request, upload: nil, sink: sink)
    }

    func call(_ request: URLRequest) async throws -> Data {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == request.url,
                http.expectedContentLength <= 256 * 1024, !(300...399).contains(http.statusCode)
            else { throw CloudAuthError.invalidResponse }
            var body = Data()
            for try await byte in bytes {
                guard body.count < 256 * 1024 else { throw CloudAuthError.invalidResponse }
                body.append(byte)
            }
            guard http.statusCode == 200 || http.statusCode == 204 else {
                if http.statusCode == 400, request.url?.path == "/v1/auth/redeem",
                    (try? JSONDecoder().decode([String: String].self, from: body))?["error"]
                        == "authorization-denied"
                {
                    throw CancellationError()
                }
                if let retry = CloudServiceDelay(http) { throw retry }
                throw Self.failure(http.statusCode, data: body)
            }
            guard http.statusCode == 204 || http.mimeType == "application/json" else {
                throw CloudAuthError.invalidResponse
            }
            return body
        } catch { throw Self.sanitized(error) }
    }

    static func failure(_ status: Int, data: Data = Data()) -> CloudAuthError {
        struct Failure: Decodable { let error: String }
        let reason = (try? JSONDecoder().decode(Failure.self, from: data))?.error
        switch (status, reason) {
        case (401, _), (_, "reauthorization-required"): return .reauthorizationRequired
        case (_, "refresh-in-progress"): return .refreshInProgress
        case (_, "invalid-transaction"), (_, "invalid-ticket"): return .invalidCallback
        case (403, _), (_, "scope-denied"): return .subscriptionDenied
        case (429, _): return .rateLimited
        case (500...599, _): return .serviceUnavailable
        default: return .invalidResponse
        }
    }

    private static func sanitized(_ error: Error) -> Error {
        if Task.isCancelled || error is CancellationError { return CancellationError() }
        if let retry = error as? CloudServiceDelay { return retry }
        return (error as? CloudAuthError) ?? CloudAuthError.serviceUnavailable
    }

    func stream(
        _ request: URLRequest, onEvent: @escaping @Sendable (CloudEvent, UUID?) async throws -> Void
    ) async throws {
        do {
            let (bytes, response) = try await eventSession.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == request.url else {
                throw CloudAuthError.invalidResponse
            }
            if let retry = CloudServiceDelay(http) { throw retry }
            guard http.statusCode == 200 else { throw Self.failure(http.statusCode) }
            guard http.mimeType == "text/event-stream" else { throw CloudAuthError.invalidResponse }
            try await onEvent(.init(kind: "connected"), nil)
            var parser = CloudEventParser()
            for try await byte in bytes {
                try Task.checkCancellation()
                if let (event, id) = try parser.feed(byte) { try await onEvent(event, id) }
            }
        } catch { throw Self.sanitized(error) }
    }
}

/// Bounded subset of SSE, one JSON data line per frame. Heartbeats do not
/// signal changes. Never interpret the payload as a document or checkpoint.
struct CloudEventParser {
    private var line = Data()
    private var event: CloudEvent?
    private var id: UUID?

    mutating func feed(_ byte: UInt8) throws -> (CloudEvent, UUID?)? {
        if byte != 10 {
            guard line.count < 4096 else { throw CloudAuthError.invalidResponse }
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        if line.last == 13 { line.removeLast() }
        if line.isEmpty {
            defer { event = nil; id = nil }
            guard let event else { return nil }
            switch event.kind {
            case "resync-required" where event.repositoryID == nil && event.ref == nil: return (event, nil)
            case "changed" where id != nil && event.repositoryID != nil && event.ref != nil: return (event, id)
            default: throw CloudAuthError.invalidResponse
            }
        }
        guard let value = String(data: line, encoding: .utf8) else { throw CloudAuthError.invalidResponse }
        if value.hasPrefix("id:") {
            guard id == nil, let next = UUID(uuidString: value.dropFirst(3).trimmingCharacters(in: .whitespaces))
            else { throw CloudAuthError.invalidResponse }
            id = next
        } else if value.hasPrefix("data:") {
            guard event == nil, let decoded = try? JSONDecoder().decode(CloudEvent.self, from: line.dropFirst(5))
            else {
                throw CloudAuthError.invalidResponse
            }
            event = decoded
        }
        return nil
    }
}
#endif
