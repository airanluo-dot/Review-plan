import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Production transport exclusively for the GitHub App user token. A rejected
/// token is passed back once so a credential actor can join a concurrent refresh.
public final class GitHubCloud: Sendable {
    public typealias TokenProvider = @Sendable (_ rejectedToken: String?) async throws -> String
    public typealias SessionValidator = @Sendable () async throws -> Void

    public let userID: Int64
    let token: TokenProvider
    let validateSession: SessionValidator
    let wire: any CloudWire
    let budget: CloudRequestBudget
    let downloadSession = UUID()
    let access = CloudAccessCache()
    let subtrees = CloudSubtrees()
    static let apiVersion = "2026-03-10"
    static let githubJSON = "application/vnd.github+json"
    static let lfsJSON = "application/vnd.git-lfs+json"

    public convenience init(
        userID: Int64, validateSession: @escaping SessionValidator = { try Task.checkCancellation() },
        token: @escaping TokenProvider
    ) {
        self.init(
            userID: userID, token: token, wire: CloudURLSession(), budget: .shared,
            validateSession: validateSession)
    }

    init(
        userID: Int64, token: @escaping TokenProvider, wire: any CloudWire, budget: CloudRequestBudget,
        validateSession: @escaping SessionValidator = { try Task.checkCancellation() }
    ) {
        self.userID = userID
        self.token = token
        self.validateSession = validateSession
        self.wire = wire
        self.budget = budget
    }

    /// Ignore provider-supplied URLs, including pagination links. The route is always built locally.
    func api(
        _ endpoint: String, method: String = "GET", body: Data? = nil, upload: URL? = nil,
        accept: String = githubJSON, etag: String? = nil, poll: Bool = false,
        sink: CloudSink = .bytes(2 << 20), expected: Set<Int> = [200],
        creation: (@Sendable (CloudCreationEvent) throws -> Void)? = nil
    ) async throws -> CloudResponse {
        guard let url = URL(string: "https://api.github.com/" + endpoint),
            url.scheme == "https", url.host == "api.github.com", url.port == nil,
            url.user == nil, url.password == nil, url.fragment == nil
        else { throw CloudTransportError.unsafeRoute }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        if let etag {
            guard Self.validHeader(etag) else { throw CloudTransportError.invalidResponse }
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if body != nil || upload != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let result: CloudResponse
        if method == "GET" {
            let route = request.url
            let pollKey = poll ? Digest.of(Data(endpoint.utf8)) : nil
            let send: AcceleratedDownload.Send = { [self] part, destination in
                guard part.url == route, part.httpMethod == "GET" else { throw CloudTransportError.unsafeRoute }
                return try await authenticated(part, sink: destination, lane: .read, pollKey: pollKey)
            }
            switch sink {
            case .bytes(let limit):
                result = try await AcceleratedDownload.metadata(request, limit: limit, send: send)
                try await validateSession()
            case .object(let destination, let size, let oid, let git):
                result = try await AcceleratedDownload.transfer(
                    request, destination: destination, size: size, oid: oid, git: git,
                    session: downloadSession, validateSession: validateSession, send: send)
            case .range:
                throw CloudTransportError.unsafeRoute
            }
        } else {
            guard creation == nil || (method == "POST" && endpoint == "user/repos") else {
                throw CloudTransportError.unsafeRoute
            }
            result = try await authenticated(
                request, upload: upload, sink: sink, lane: .mutation, creation: creation)
        }
        try Self.check(result, expected: expected)
        return result
    }

    func authenticated(
        _ request: URLRequest, upload: URL? = nil, sink: CloudSink, lane: CloudRequestBudget.Lane,
        pollKey: String? = nil, lfsRepository: GitHubVaultRepository? = nil,
        creation: (@Sendable (CloudCreationEvent) throws -> Void)? = nil
    ) async throws -> CloudResponse {
        let isLFS = lfsRepository != nil
        guard userID > 0, let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
            url.port == nil, url.fragment == nil,
            url.host == (isLFS ? "github.com" : "api.github.com")
        else { throw CloudTransportError.unsafeRoute }
        if let lfsRepository {
            guard url.absoluteString == "https://github.com/\(lfsRepository.fullName).git/info/lfs/objects/batch",
                lfsRepository.userID == userID
            else { throw CloudTransportError.unsafeRoute }
        }
        var rejected: String?
        for _ in 0..<2 {
            try Task.checkCancellation()
            let (result, credential) = try await budget.executeAuthorized(
                userID: userID, lane: lane, pollKey: pollKey,
                credential: { [rejected, token] in try await token(rejected) }
            ) { [wire, validateSession] credential in
                try Task.checkCancellation()
                guard (try? GitHubSource.validate(token: credential)) != nil else {
                    throw CloudTransportError.unauthorized
                }
                var authorized = request
                let auth =
                    isLFS
                    ? "Basic " + Data("x-access-token:\(credential)".utf8).base64EncodedString()
                    : "Bearer " + credential
                authorized.setValue(auth, forHTTPHeaderField: "Authorization")
                authorized.setValue(ReviewPlanVersion.userAgent, forHTTPHeaderField: "User-Agent")
                authorized.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                try await validateSession()
                try Task.checkCancellation()
                // Admission, credentials and session checks can all fail before
                // a POST is possible. Persist uncertainty only at the wire.
                try creation?(.submitting)
                let response = try await wire.send(authorized, upload: upload, sink: sink)
                if let creation, let refusal = response.creationRejection {
                    try creation(.rejected(refusal))
                }
                return response
            }
            if result.status != 401 { return result }
            rejected = credential
        }
        throw CloudTransportError.unauthorized
    }

    static func check(_ response: CloudResponse, expected: Set<Int>) throws {
        guard !expected.contains(response.status) else { return }
        switch response.status {
        case 300..<400: throw CloudTransportError.unsafeRoute
        case 401: throw CloudTransportError.unauthorized
        case 403 where response.headers["x-github-sso"] != nil: throw CloudTransportError.organizationPolicy
        case 403, 409, 422:
            let message = response.message
            if message.contains("protected branch") || message.contains("repository rule")
                || message.contains("gh006") || message.contains("gh013")
            {
                throw CloudTransportError.rulesRejected
            }
            if response.status == 403 { throw CloudTransportError.forbidden }
            throw CloudTransportError.http(response.status)
        case 404: throw CloudTransportError.notFound
        default: throw CloudTransportError.http(response.status)
        }
    }

    static func validHeader(_ value: String) -> Bool {
        (1...8192).contains(value.utf8.count) && value.utf8.allSatisfy { (32...126).contains($0) }
    }

    static func requireOID(_ oid: String) throws {
        guard GitBlobHash.valid(oid), oid.utf8.contains(where: { $0 != 48 }) else {
            throw CloudTransportError.invalidObject
        }
    }

    static func validate(_ repo: GitHubVaultRepository, branch: String? = nil) throws {
        guard repo.id > 0, repo.installationID > 0, repo.userID > 0, validHeader(repo.nodeID),
            (try? GitHubSource(repository: repo.fullName, ref: branch ?? repo.defaultBranch, path: "")) != nil
        else { throw CloudTransportError.unsafeRoute }
    }

    static func isoDate(_ string: String?) -> Date? {
        guard let string else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string)
    }

    static func json(_ values: [String: Any]) throws -> Data {
        do { return try JSONSerialization.data(withJSONObject: values, options: [.withoutEscapingSlashes]) } catch {
            throw CloudTransportError.invalidResponse
        }
    }
}

actor CloudAccessCache {
    private var approved: [Int64: (repo: GitHubVaultRepository, checkedAt: ContinuousClock.Instant)] = [:]

    private var algorithms = [Int64: (node: String, name: String)]()

    func remember(_ algorithm: String, for id: Int64, node: String) {
        algorithms[id] = (node, algorithm)
    }

    func algorithm(for id: Int64, node: String) -> String? {
        guard let entry = algorithms[id], entry.node == node else { return nil }
        return entry.name
    }

    func store(_ repository: GitHubVaultRepository) {
        approved[repository.id] = (repository, .now)
    }

    func remove(_ id: Int64) { approved[id] = nil }

    func contains(_ repository: GitHubVaultRepository) -> Bool {
        guard let record = approved[repository.id] else { return false }
        return record.repo == repository && record.checkedAt.duration(to: .now) < .seconds(60)
    }
}
