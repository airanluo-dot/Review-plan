#if os(macOS)
import CryptoKit
import Foundation

public struct CloudAuthorization: Sendable {
    public let authorizationURL: URL
    public let transactionID: UUID
    public let expiresAt: Date
}

/// The single selected account is isolated from all source-specific legacy PATs.
/// Network operations suspend the actor. Every continuation rechecks ownership
/// before saving credentials or handing a token to a caller.
public actor CloudAuth {
    public static let shared = CloudAuth()

    private let store: any CloudCredentialStore
    let http: any CloudBrokerTransport
    private let configuration: @Sendable () -> CloudAuthConfiguration?
    private let clock: @Sendable () -> Date
    private var login: Login?
    private var starting: UUID?
    private var flight: (session: String, id: UUID, task: Task<Void, Error>)?
    private var ackTask: (id: UUID, task: Task<Void, Never>)?
    private var ackCooldown: (operation: UUID, until: Int64, backoff: Int64)?
    var channels: [UUID: Task<Void, Never>] = [:]
    var eventCursors: [UUID: UUID] = [:]

    init(
        store: any CloudCredentialStore = CloudKeychain(), http: any CloudBrokerTransport = CloudBrokerHTTP(),
        configuration: @escaping @Sendable () -> CloudAuthConfiguration? = { CloudAuthConfiguration.load() },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.http = http
        self.configuration = configuration
        self.clock = clock
    }

    private var now: Int64 { Int64(clock().timeIntervalSince1970) }

    func config() throws -> CloudAuthConfiguration {
        guard let config = configuration() else { throw CloudAuthError.notConfigured }
        return config
    }

    /// Refuse to rebind an existing session from another window's stale
    /// settings form. Public configuration never includes the secret pair.
    public func saveConfiguration(
        _ value: CloudAuthConfiguration, replacing previous: CloudAuthConfiguration?
    ) throws {
        guard starting == nil, login == nil || (login?.expiresAt ?? 0) <= now else {
            throw CloudAuthError.signInInProgress
        }
        guard previous == configuration() else { throw CloudAuthError.configurationChanged }
        if let item = try store.read(), item.context != value.context { throw CloudAuthError.configurationChanged }
        try value.save()
        if !value.eventsEnabled {
            for task in channels.values { task.cancel() }
            channels.removeAll()
            eventCursors.removeAll()
        }
    }

    public func account() throws -> CloudAccount? {
        guard let current = try store.read() else { return nil }
        guard let config = configuration(), config.context == current.context else {
            throw CloudAuthError.configurationChanged
        }
        let bundle = current.tokens
        return CloudAccount(
            credentialContext: current.context, sessionID: current.sessionID,
            userID: bundle.userID, login: bundle.login,
            expiresAt: Date(timeIntervalSince1970: Double(bundle.expiresAt)),
            requiresReauthorization: current.requiresLogin(at: now))
    }

    func credential(
        for userID: Int64, expectedContext: String? = nil, expectedSessionID: String? = nil
    ) throws -> CloudCredential {
        let auth = try config()
        if let expectedContext, auth.context != expectedContext { throw CloudAuthError.configurationChanged }
        guard let item = try store.read(), !item.requiresLogin(at: now) else {
            throw CloudAuthError.reauthorizationRequired
        }
        guard item.tokens.userID == userID else { throw CloudAuthError.accountMismatch }
        guard item.context == auth.context else { throw CloudAuthError.configurationChanged }
        // A different login for the same person is valid, but a queued task
        // from the prior login must neither run nor invalidate the new one.
        if let expectedSessionID, item.sessionID != expectedSessionID { throw CancellationError() }
        return item
    }

    /// A pure local fence for an already signed object action. This path never
    /// refreshes a token, starts a network request or returns credentials.
    public func validateSession(
        userID: Int64, expectedContext: String, expectedSessionID: String? = nil
    ) throws {
        try Task.checkCancellation()
        _ = try credential(for: userID, expectedContext: expectedContext, expectedSessionID: expectedSessionID)
    }

    private struct Login {
        let id: UUID
        let verifier: String
        let context: String
        let expiresAt: Int64
        let previousSession: String?
    }

    private struct AuthorizationResponse: Decodable {
        let authorizationURL: URL
        let state: String
        let transactionID: UUID
        let expiresAt: Int64
    }

    public func beginSignIn() async throws -> CloudAuthorization {
        let config = try config()
        guard starting == nil, login == nil || (login?.expiresAt ?? 0) <= now else {
            throw CloudAuthError.signInInProgress
        }
        let previous = try store.read()
        guard previous == nil || previous?.context == config.context else {
            throw CloudAuthError.configurationChanged
        }
        login = nil
        let operation = UUID()
        starting = operation
        defer { if starting == operation { starting = nil } }
        let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Self.base64URL(Data($0)) }
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let request = try CloudEndpoint.start.request(
            config, body: ["challenge": challenge, "callback": "reviewplan-mac", "clientID": config.clientID])
        let data = try await http.call(request)
        guard let response = try? JSONDecoder().decode(AuthorizationResponse.self, from: data),
            Self.verifyAuthorization(response, config: config, challenge: challenge),
            response.expiresAt > now, response.expiresAt <= now + 660
        else { throw CloudAuthError.invalidResponse }
        try Task.checkCancellation()
        guard starting == operation, try self.config().context == config.context else { throw CancellationError() }
        login = Login(
            id: response.transactionID, verifier: verifier, context: config.context, expiresAt: response.expiresAt,
            previousSession: previous?.tokens.session)
        return CloudAuthorization(
            authorizationURL: response.authorizationURL, transactionID: response.transactionID,
            expiresAt: Date(timeIntervalSince1970: Double(response.expiresAt)))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func parameters(_ url: URL, base: String) -> [String: String]? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.fragment == nil,
            url.absoluteString.split(separator: "?", maxSplits: 1).first == Substring(base),
            let items = components.queryItems
        else { return nil }
        var pairs = [String: String]()
        for item in items {
            guard let value = item.value, pairs.updateValue(value, forKey: item.name) == nil else { return nil }
        }
        return pairs
    }

    private static func verifyAuthorization(
        _ response: AuthorizationResponse, config: CloudAuthConfiguration, challenge: String
    ) -> Bool {
        guard CloudTokenBundle.validSecret(response.state),
            let query = parameters(response.authorizationURL, base: "https://github.com/login/oauth/authorize")
        else { return false }
        return query == [
            "client_id": config.clientID, "state": response.state,
            "redirect_uri": config.brokerURL.appending(path: "v1/auth/github/callback").absoluteString,
            "scope": "offline_access", "code_challenge_method": "S256",
            "code_challenge": challenge, "prompt": "select_account",
        ]
    }

    public func cancelSignIn(_ transactionID: UUID) async {
        guard let flow = login, flow.id == transactionID else { return }
        login = nil
        guard let config = configuration(), config.context == flow.context else { return }
        let body = ["transactionID": transactionID.uuidString, "verifier": flow.verifier]
        _ = try? await http.call(CloudEndpoint.cancel.request(config, body: body))
    }

    public func completeSignIn(
        transactionID: UUID, callback: URL, expectedUserID: Int64? = nil
    ) async throws -> CloudAccount {
        let config = try config()
        guard let flow = login, flow.id == transactionID, flow.context == config.context,
            flow.expiresAt > now, starting == nil,
            let values = Self.parameters(callback, base: "reviewplan-auth://github/callback"),
            values.count == 2, UUID(uuidString: values["transactionID"] ?? "") == transactionID,
            let ticket = values["ticket"], CloudTokenBundle.validSecret(ticket)
        else { throw CloudAuthError.invalidCallback }
        login = nil
        starting = transactionID
        defer { if starting == transactionID { starting = nil } }
        let body = ["transactionID": transactionID.uuidString, "verifier": flow.verifier, "ticket": ticket]
        let data = try await http.call(CloudEndpoint.redeem.request(config, body: body))
        guard let bundle = try? JSONDecoder().decode(CloudTokenBundle.self, from: data) else {
            throw CloudAuthError.invalidResponse
        }
        try bundle.validate()
        let previous: CloudCredential?
        do {
            guard bundle.generation == 0,
                min(bundle.expiresAt, bundle.sessionExpiresAt, bundle.refreshExpiresAt) > now
            else { throw CloudAuthError.invalidResponse }
            if let expectedUserID, bundle.userID != expectedUserID { throw CloudAuthError.accountMismatch }
            try await verifyGitHubIdentity(bundle)
            try Task.checkCancellation()
            previous = try store.read()
            guard starting == transactionID, previous?.tokens.session == flow.previousSession,
                config.context == configuration()?.context
            else { throw CloudAuthError.configurationChanged }
            try store.replace(previous, with: CloudCredential(context: config.context, tokens: bundle))
        } catch {
            await revoke(config: config, session: bundle.session)
            throw error
        }
        stopBackgroundTasks()
        if let old = previous?.tokens.session, old != bundle.session {
            Task { await self.revoke(config: config, session: old) }
        }
        guard let result = try account() else { throw CloudAuthError.reauthorizationRequired }
        return result
    }

    private func verifyGitHubIdentity(_ bundle: CloudTokenBundle) async throws {
        struct User: Decodable { let id: Int64 }
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
        request.setValue("Bearer " + bundle.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("ReviewPlan", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.timeoutInterval = 25
        let limit = 256 * 1024
        let result: CloudResponse
        do {
            result = try await AcceleratedDownload.metadata(request, limit: limit) { [http] part, sink in
                try await CloudRequestBudget.shared.execute(userID: bundle.userID, lane: .read, pollKey: nil) {
                    try await http.identity(part, sink: sink)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let issue as CloudTransportError {
            switch issue {
            case .rateLimited: throw CloudAuthError.rateLimited
            case .network, .offline, .http: throw CloudAuthError.serviceUnavailable
            default: throw CloudAuthError.invalidResponse
            }
        }
        guard result.status != 403 && result.status != 404 else { throw CloudAuthError.identityUnavailable }
        guard result.status == 200 else { throw CloudBrokerHTTP.failure(result.status) }
        let type = result.headers["content-type"]?.split(separator: ";").first?.lowercased()
        guard type == "application/json" || type == "application/vnd.github+json",
            result.data.count <= limit,
            result.headers["content-length"].map({ Int($0) == result.data.count }) ?? true,
            let identity = try? JSONDecoder().decode(User.self, from: result.data)
        else { throw CloudAuthError.invalidResponse }
        guard identity.id == bundle.userID else { throw CloudAuthError.accountMismatch }
    }

    /// Supply the failed token only on the single, controlled retry after a 401.
    /// A concurrent refresh may have replaced it already.
    public func accessToken(
        userID: Int64, rejectedToken: String? = nil, expectedContext: String? = nil,
        expectedSessionID: String? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        let item = try credential(
            for: userID, expectedContext: expectedContext, expectedSessionID: expectedSessionID)
        let current = item.tokens
        let mayRefresh = min(current.refreshExpiresAt, current.sessionExpiresAt) > now
        if let pending = flight, pending.session == current.session {
            try await pending.task.value
        } else if (mayRefresh && current.expiresAt <= now + 60)
            || item.refreshing != nil || rejectedToken == current.accessToken
        {
            guard mayRefresh else {
                var revoked = item
                revoked.mustReconnect = true
                try store.replace(item, with: revoked)
                throw CloudAuthError.reauthorizationRequired
            }
            let id = UUID()
            let operation = Task { try await self.rotateOrJoin(item) }
            flight = (current.session, id, operation)
            defer { if flight?.id == id { flight = nil } }
            try await operation.value
        } else if let operation = item.awaitingAck, ackTask == nil,
            ackCooldown?.operation != operation || (ackCooldown?.until ?? 0) <= now
        {
            let id = UUID()
            let task = Task {
                await self.acknowledge(item)
                if self.ackTask?.id == id { self.ackTask = nil }
            }
            ackTask = (id, task)
        }
        try Task.checkCancellation()
        let actual = try credential(
            for: userID, expectedContext: item.context, expectedSessionID: item.sessionID
        ).tokens
        guard actual.session == current.session, actual.expiresAt > now, actual.accessToken != rejectedToken else {
            throw CloudAuthError.reauthorizationRequired
        }
        return actual.accessToken
    }

    // The same Keychain record can be used by two signed app processes.
    // A competing writer may already have persisted the generation we need.
    private func rotateOrJoin(_ current: CloudCredential) async throws {
        do {
            try await rotate(current)
        } catch CloudAuthError.refreshInProgress {
            for _ in 0..<20 {
                try Task.checkCancellation()
                let actual = try credential(
                    for: current.tokens.userID, expectedContext: current.context,
                    expectedSessionID: current.sessionID)
                guard current.tokens.session == actual.tokens.session else { throw CloudAuthError.accountMismatch }
                if actual.tokens.generation > current.tokens.generation { return }
                if actual.refreshing == nil { break }
                try await Task.sleep(for: .milliseconds(150))
            }
            throw CloudAuthError.refreshInProgress
        }
    }

    private func rotate(_ current: CloudCredential) async throws {
        struct Request: Encodable { let operationID: UUID; let generation: Int64; let refreshToken: String }
        try Task.checkCancellation()
        let config = try config()
        let old = current.tokens
        guard current.context == config.context else { throw CloudAuthError.configurationChanged }
        let live = try credential(
            for: old.userID, expectedContext: current.context, expectedSessionID: current.sessionID)
        guard live == current else { throw CloudAuthError.refreshInProgress }
        var pending = current
        let operation = current.refreshing ?? UUID()
        if pending.refreshing == nil {
            pending.refreshing = operation
            try store.replace(current, with: pending)
        }
        let body = Request(operationID: operation, generation: old.generation, refreshToken: old.refreshToken)
        let request = try CloudEndpoint.refresh.request(config, session: old.session, body: body)
        do {
            // If the previous process stopped after sending the request, this
            // reuses its exact operation ID, generation and refresh token.
            let data = try await http.call(request)
            guard let next = try? JSONDecoder().decode(CloudTokenBundle.self, from: data),
                next.userID == old.userID, next.generation == old.generation + 1, next.session == old.session,
                next.refreshToken != old.refreshToken, next.accessToken != old.accessToken,
                min(next.refreshExpiresAt, next.sessionExpiresAt, next.expiresAt) > now
            else { throw CloudAuthError.reauthorizationRequired }
            guard (try? next.validate()) != nil else { throw CloudAuthError.reauthorizationRequired }
            try Task.checkCancellation()
            guard config.context == configuration()?.context else { throw CloudAuthError.configurationChanged }
            let saved = CloudCredential(context: current.context, tokens: next, awaitingAck: operation)
            try store.replace(pending, with: saved)
            await acknowledge(saved)
        } catch CloudAuthError.reauthorizationRequired {
            var invalid = pending
            invalid.mustReconnect = true
            try store.replace(pending, with: invalid)
            throw CloudAuthError.reauthorizationRequired
        }
    }

    private func acknowledge(_ item: CloudCredential) async {
        struct Ack: Encodable { let generation: Int64; let operationID: UUID }
        guard let operation = item.awaitingAck, item.refreshing == nil,
            let config = configuration(), config.context == item.context, (try? store.read()) == item
        else { return }
        let body = Ack(generation: item.tokens.generation, operationID: operation)
        do {
            _ = try await http.call(
                CloudEndpoint.acknowledge.request(config, session: item.tokens.session, body: body))
            var done = item
            done.awaitingAck = nil
            try store.replace(item, with: done)
            ackCooldown = nil
        } catch {
            // The credential is already durable. During a broker outage avoid
            // retrying its acknowledgement for every individual Git blob.
            guard !Task.isCancelled, (try? store.read()) == item else { return }
            let previous = ackCooldown?.operation == operation ? ackCooldown?.backoff : nil
            let backoff = min(300, (previous ?? 2) * 2)
            let minimum = (error as? CloudServiceDelay)?.seconds ?? 0
            ackCooldown = (operation, now + max(backoff, minimum), backoff)
        }
    }

    private func stopBackgroundTasks() {
        for task in channels.values { task.cancel() }
        channels.removeAll()
        eventCursors.removeAll()
        flight?.task.cancel()
        flight = nil
        ackTask?.task.cancel()
        ackTask = nil
        ackCooldown = nil
    }

    private func revoke(config: CloudAuthConfiguration, session: String) async {
        _ = try? await http.call(CloudEndpoint.logout.request(config, session: session))
    }

    /// A failed remote logout never leaves working credentials on the Mac.
    public func signOut(
        expectedSessionID: String? = nil, onLocalRemoval: (@MainActor @Sendable () -> Void)? = nil
    ) async throws {
        let old = try store.read()
        if let expectedSessionID, old?.sessionID != expectedSessionID { throw CancellationError() }
        let deployment = configuration()
        if let old { try store.replace(old, with: nil) }
        starting = nil
        login = nil
        stopBackgroundTasks()
        // The UI and all active vaults must stop using this identity as soon
        // as the local record is gone, independently of broker latency.
        await onLocalRemoval?()
        guard let old else { return }
        guard let config = deployment, config.context == old.context else {
            throw CloudAuthError.logoutUnconfirmed
        }
        do {
            _ = try await http.call(CloudEndpoint.logout.request(config, session: old.tokens.session))
        } catch CloudAuthError.reauthorizationRequired { return } catch { throw CloudAuthError.logoutUnconfirmed }
    }
}
#endif
