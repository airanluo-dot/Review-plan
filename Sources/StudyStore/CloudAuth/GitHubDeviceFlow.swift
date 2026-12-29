#if os(macOS)
import Foundation

/// This is the only part of a pending device grant exposed to the UI.
/// The private device code exists only for the lifetime of the login task.
public struct CloudDevicePrompt: Sendable, Equatable {
    public static let verificationURL = URL(string: "https://github.com/login/device")!
    public let userCode: String
    public let expiresAt: Date

    public init(userCode: String, expiresAt: Date) {
        self.userCode = userCode
        self.expiresAt = expiresAt
    }
}

struct GitHubDeviceFlow: Sendable {
    static let shared = GitHubDeviceFlow(wire: CloudURLSession())
    let wire: any CloudWire
    private static let limit = 64 << 10

    struct Grant: Decodable, Sendable {
        let device_code: String
        let user_code: String
        let verification_uri: String
        let expires_in: Int64
        let interval: Int64

        func validate() throws {
            let digits = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".utf8)
            let code = Array(user_code.utf8)
            guard verification_uri == CloudDevicePrompt.verificationURL.absoluteString,
                (1...3600).contains(expires_in), (1...300).contains(interval), interval < expires_in,
                device_code.utf8.count == 40,
                device_code.utf8.allSatisfy({
                    digits.contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
                }),
                code.count == 9, code[4] == 45,
                code.enumerated().allSatisfy({ $0.offset == 4 || digits.contains($0.element) })
            else { throw CloudAuthError.deviceCodeInvalid }
        }
    }

    struct Tokens: Decodable, Sendable {
        let access_token: String
        let token_type: String
        let expires_in: Int64
        let refresh_token: String
        let refresh_token_expires_in: Int64

        func validate() throws {
            guard token_type.lowercased() == "bearer", access_token != refresh_token,
                (1...86400).contains(expires_in), (1...366 * 86400).contains(refresh_token_expires_in),
                refresh_token_expires_in >= expires_in,
                (try? GitHubSource.validate(token: access_token)) != nil,
                (try? GitHubSource.validate(token: refresh_token)) != nil
            else { throw CloudAuthError.invalidResponse }
        }

        func bundle(issuedAt: Int64, session: String, generation: Int64, userID: Int64, login: String) throws
            -> CloudTokenBundle
        {
            try validate()
            let value = CloudTokenBundle(
                userID: userID, login: login, accessToken: access_token, refreshToken: refresh_token,
                session: session, generation: generation, expiresAt: issuedAt + expires_in,
                refreshExpiresAt: issuedAt + refresh_token_expires_in,
                sessionExpiresAt: issuedAt + refresh_token_expires_in)
            try value.validate()
            return value
        }
    }

    enum Step: Sendable {
        case pending
        case slowDown(Int64?)
        case authorized(Tokens)
    }

    private struct Failure: Decodable {
        let error: String
        let interval: Int64?
    }

    private enum Endpoint: String {
        case device = "https://github.com/login/device/code"
        case token = "https://github.com/login/oauth/access_token"
    }

    private func post(_ endpoint: Endpoint, fields: [String: String]) async throws -> CloudResponse {
        guard let url = URL(string: endpoint.rawValue) else { throw CloudAuthError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue(ReviewPlanVersion.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~".utf8)
        let body = fields.sorted { $0.key < $1.key }.map { key, value in
            key + "="
                + value.utf8.map {
                    allowed.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", $0)
                }.joined()
        }.joined(separator: "&")
        request.httpBody = Data(body.utf8)
        let response: CloudResponse
        do {
            try Task.checkCancellation()
            // Token rotation may run within an object download. It must
            // never inherit a byte-range writer or its signed URL metadata.
            response = try await AcceleratedDownload.$flow.withValue(nil) {
                try await wire.send(request, upload: nil, sink: .bytes(Self.limit))
            }
            try Task.checkCancellation()
        } catch is CancellationError { throw CancellationError() } catch CloudTransportError.unsafeRoute {
            throw CloudAuthError.invalidResponse
        } catch {
            try Task.checkCancellation()
            throw CloudAuthError.deviceUnavailable
        }
        if response.status == 429 { throw CloudAuthError.rateLimited }
        if response.status >= 500 { throw CloudAuthError.deviceUnavailable }
        let media = response.headers["content-type"]?.split(separator: ";").first?.lowercased()
        guard [200, 400, 401, 403, 404, 422].contains(response.status), media == "application/json",
            response.data.count <= Self.limit,
            response.headers["content-length"].map({ Int($0) == response.data.count }) ?? true
        else { throw CloudAuthError.invalidResponse }
        guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            throw CloudAuthError.invalidResponse
        }
        // A malformed error must never fall through to the success decoder.
        if root.keys.contains("error") {
            guard root["error"] is String, root["access_token"] == nil, root["refresh_token"] == nil,
                root["device_code"] == nil, root["user_code"] == nil,
                (try? JSONDecoder().decode(Failure.self, from: response.data)) != nil
            else {
                throw CloudAuthError.invalidResponse
            }
        }
        return response
    }

    private func result(_ response: CloudResponse) throws -> Step {
        if let failure = try? JSONDecoder().decode(Failure.self, from: response.data) {
            switch failure.error {
            case "authorization_pending": return .pending
            case "slow_down":
                if let interval = failure.interval, !(1...3600).contains(interval) {
                    throw CloudAuthError.invalidResponse
                }
                return .slowDown(failure.interval)
            case "access_denied": throw CloudAuthError.deviceDenied
            case "expired_token", "incorrect_device_code": throw CloudAuthError.deviceExpired
            case "incorrect_client_credentials", "invalid_client": throw CloudAuthError.deviceRegistration
            case "device_flow_disabled": throw CloudAuthError.deviceDisabled
            case "bad_refresh_token", "invalid_grant", "bad_verification_code":
                throw CloudAuthError.reauthorizationRequired
            default: throw CloudAuthError.invalidResponse
            }
        }
        guard response.status == 200, let tokens = try? JSONDecoder().decode(Tokens.self, from: response.data)
        else {
            throw CloudAuthError.invalidResponse
        }
        try tokens.validate()
        return .authorized(tokens)
    }

    func start() async throws -> Grant {
        let reply = try await post(.device, fields: ["client_id": CloudAuthConfiguration.github.clientID])
        guard reply.status == 200, let grant = try? JSONDecoder().decode(Grant.self, from: reply.data) else {
            _ = try result(reply)
            throw CloudAuthError.deviceCodeInvalid
        }
        try grant.validate()
        return grant
    }

    func poll(_ grant: Grant) async throws -> Step {
        try grant.validate()
        return try result(
            await post(
                .token,
                fields: [
                    "client_id": CloudAuthConfiguration.github.clientID,
                    "device_code": grant.device_code, "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                ]))
    }

    func refresh(_ token: String) async throws -> Tokens {
        guard (try? GitHubSource.validate(token: token)) != nil else {
            throw CloudAuthError.reauthorizationRequired
        }
        let response = try await post(
            .token,
            fields: [
                "client_id": CloudAuthConfiguration.github.clientID,
                "grant_type": "refresh_token", "refresh_token": token,
            ])
        guard case .authorized(let pair) = try result(response) else {
            throw CloudAuthError.reauthorizationRequired
        }
        return pair
    }
}
#endif
