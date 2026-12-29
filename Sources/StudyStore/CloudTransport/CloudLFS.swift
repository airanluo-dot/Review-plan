import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// This is the wire model for a single, bounded Batch request. Action URLs
/// and their headers intentionally cannot be encoded into a journal or a log.
private struct LFSBatch: Decodable, Sendable {
    struct Object: Decodable, Sendable {
        struct Problem: Decodable, Sendable {
            let code: Int
            let message: String?
        }
        let oid: String
        let size: Int64?
        let authenticated: Bool?
        let actions: [String: LFSAction]?
        let error: Problem?
    }
    let transfer: String?
    let hash_algo: String?
    let objects: [Object]
}

private struct LFSAction: Decodable, Sendable {
    let href: String
    let header: [String: String]?
    let expires_in: Int?
    let expires_at: String?

    /// Reviewed GitHub LFS origins. Neither bucket wildcards nor a host
    /// provided by a repository's .lfsconfig are accepted.
    private static let storage: Set<String> = [
        "github-cloud.s3.amazonaws.com", "github-cloud.githubusercontent.com",
    ]
    private static let headers: Set<String> = [
        "accept", "authorization", "content-type", "content-md5", "cache-control", "content-disposition",
        "x-amz-content-sha256", "x-amz-date", "x-amz-acl", "x-amz-storage-class", "x-amz-security-token",
        "x-amz-server-side-encryption", "x-amz-sdk-checksum-algorithm", "x-amz-checksum-sha256",
    ]

    func request(
        for repo: GitHubVaultRepository, pointer: LFSPointer, method: String, body: Data? = nil
    ) throws -> URLRequest {
        guard href.utf8.count <= 16 << 10, href.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
            let url = URL(string: href, encodingInvalidCharacters: false),
            url.scheme == "https", url.user == nil, url.password == nil, url.fragment == nil,
            url.port == nil || url.port == 443, let host = url.host?.lowercased(),
            url.absoluteString == href,
            let authority = href.dropFirst("https://".count).split(separator: "/").first,
            authority.lowercased() == host || authority.lowercased() == host + ":443"
        else { throw CloudTransportError.unsafeRoute }
        if host == "github.com" {
            let root = "/\(repo.fullName).git/info/lfs/objects/\(pointer.oid)"
            let path = url.path(percentEncoded: true).lowercased()
            guard path == root.lowercased() || path == root.lowercased() + "/verify" else {
                throw CloudTransportError.unsafeRoute
            }
        } else {
            guard Self.storage.contains(host) else { throw CloudTransportError.unsafeRoute }
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(ReviewPlanVersion.userAgent, forHTTPHeaderField: "User-Agent")
        if method == "PUT" { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        if method == "POST" {
            request.setValue(GitHubCloud.lfsJSON, forHTTPHeaderField: "Content-Type")
            request.setValue(GitHubCloud.lfsJSON, forHTTPHeaderField: "Accept")
        }
        var seen = Set<String>()
        guard (header?.count ?? 0) <= 64 else { throw CloudTransportError.unsafeRoute }
        for (key, value) in header ?? [:] {
            let name = key.lowercased()
            guard (1...128).contains(name.utf8.count),
                name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                seen.insert(name).inserted, GitHubCloud.validHeader(value)
            else { throw CloudTransportError.unsafeRoute }
            if name == "host" {
                guard value.lowercased() == host else { throw CloudTransportError.unsafeRoute }
                continue
            }
            if name == "content-length" {
                let expected = method == "PUT" ? pointer.size : Int64(body?.count ?? 0)
                guard method != "GET", value == String(expected) else { throw CloudTransportError.unsafeRoute }
                continue
            }
            guard Self.headers.contains(name) || name.hasPrefix("x-amz-meta-") else {
                throw CloudTransportError.unsafeRoute
            }
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    func checkExpiry(since received: ContinuousClock.Instant) throws {
        if let seconds = expires_in {
            guard seconds > 0, seconds <= 31_536_000, received.duration(to: .now) < .seconds(seconds) else {
                throw CloudTransportError.actionExpired
            }
        } else if let timestamp = expires_at {
            guard let expiration = GitHubCloud.isoDate(timestamp) else { throw CloudTransportError.invalidResponse }
            guard expiration > Date() else { throw CloudTransportError.actionExpired }
        }
    }
}

extension GitHubCloud: CloudTransport {
    private func lfsFailure(
        _ status: Int, message: String, action: Bool, retryAfter: String? = nil
    ) async -> CloudTransportError {
        let text = message.lowercased()
        if status == 402 || status == 507 || text.contains("quota") || text.contains("data pack")
            || text.contains("billing") || text.contains("bandwidth") || text.contains("over its storage")
            || text.contains("budget") || text.contains("storage limit")
        {
            return .lfsQuota
        }
        if status == 429 || text.contains("rate limit") {
            return await budget.pause(userID: userID, retryAfter: retryAfter)
        }
        if action && (status == 401 || status == 403 || text.contains("expired")) { return .actionExpired }
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404, 410: return .lfsUnavailable
        case 413: return .capacity
        case 422: return .invalidObject
        case 500...599: return .http(status)
        default: return .lfsUnavailable
        }
    }

    /// Use a separate Basic auth adapter for the GitHub LFS Batch endpoint.
    /// Each response must match the requested object, even if HTTP was 200.
    private func batch(
        _ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, upload: Bool
    ) async throws -> LFSBatch.Object {
        guard let url = URL(string: "https://github.com/\(repo.fullName).git/info/lfs/objects/batch") else {
            throw CloudTransportError.unsafeRoute
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.lfsJSON, forHTTPHeaderField: "Content-Type")
        request.setValue(Self.lfsJSON, forHTTPHeaderField: "Accept")
        request.httpBody = try Self.json([
            "operation": upload ? "upload" : "download", "transfers": ["basic"], "hash_algo": "sha256",
            "ref": ["name": "refs/heads/" + branch], "objects": [["oid": pointer.oid, "size": pointer.size]],
        ])
        let response = try await authenticated(request, sink: .bytes(1 << 20), lane: .lfs, lfsRepository: repo)
        guard response.status == 200 else {
            if response.headers["x-github-sso"] != nil { throw CloudTransportError.organizationPolicy }
            throw await lfsFailure(
                response.status, message: response.message, action: false,
                retryAfter: response.headers["retry-after"])
        }
        let batch = try response.decode(LFSBatch.self)
        guard (batch.transfer ?? "basic") == "basic", (batch.hash_algo ?? "sha256") == "sha256",
            batch.objects.count == 1, let item = batch.objects.first, item.oid == pointer.oid
        else { throw CloudTransportError.invalidResponse }
        if let problem = item.error {
            throw await lfsFailure(
                problem.code, message: problem.message ?? "", action: false,
                retryAfter: response.headers["retry-after"])
        }
        guard item.size == pointer.size else { throw CloudTransportError.invalidObject }
        return item
    }

    /// Only a previously validated, repository-specific github.com action
    /// can opt into Basic. Storage gets exactly its own action credentials.
    private func action(
        _ request: URLRequest, authorization: LFSAction, received: ContinuousClock.Instant,
        authenticated: Bool?, upload: URL? = nil, sink: CloudSink
    ) async throws -> CloudResponse {
        let gitHub = request.url?.host?.lowercased() == "github.com"
        let isStorageRead = request.httpMethod == "GET" && !gitHub
        let needsBasic =
            gitHub && authenticated != true && request.value(forHTTPHeaderField: "Authorization") == nil
        let (response, _) = try await budget.executeAuthorized(
            userID: userID, lane: isStorageRead ? .signedPart : .lfs, pollKey: nil,
            credential: { [token] in needsBasic ? try await token(nil) : nil }
        ) { [wire, validateSession] credential in
            try Task.checkCancellation()
            var scoped = request
            if let credential {
                guard (try? GitHubSource.validate(token: credential)) != nil else {
                    throw CloudTransportError.unauthorized
                }
                let basic = Data("x-access-token:\(credential)".utf8).base64EncodedString()
                scoped.setValue("Basic " + basic, forHTTPHeaderField: "Authorization")
            }
            // A signed URL can outlive the session that obtained it. Check
            // even when the storage host requires no GitHub credential.
            try await validateSession()
            try Task.checkCancellation()
            try authorization.checkExpiry(since: received)
            return try await wire.send(scoped, upload: upload, sink: sink)
        }
        if (300...399).contains(response.status) { throw CloudTransportError.unsafeRoute }
        if request.httpMethod == "GET", response.status == 408 || (500...599).contains(response.status) {
            return response
        }
        if !(200...299).contains(response.status) && response.status != 416 {
            throw await lfsFailure(
                response.status, message: response.message, action: true,
                retryAfter: response.headers["retry-after"])
        }
        return response
    }

    public func uploadLFS(
        _ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, file: URL
    ) async throws -> LFSUploadEvidence {
        try await budget.withLFSObject(userID: userID) { [self] in
            guard (0...5 << 30).contains(pointer.size), let stamp = try? Stamp.inspect(file),
                stamp.size == pointer.size, try GitBlobHash.sha256(file: file) == pointer.oid
            else { throw CloudTransportError.invalidObject }
            for attempt in 0..<3 {
                do {
                    let current = try await checked(repo, branch: branch, writing: true)
                    let object = try await batch(current, branch: branch, pointer: pointer, upload: true)
                    let received = ContinuousClock.now
                    guard (try? Stamp.inspect(file)) == stamp else { throw CloudTransportError.invalidObject }
                    guard let actions = object.actions, !actions.isEmpty else { return .alreadyPresent }
                    guard let put = actions["upload"], Set(actions.keys).isSubset(of: ["upload", "verify"]) else {
                        throw CloudTransportError.invalidResponse
                    }
                    let upload = try put.request(for: current, pointer: pointer, method: "PUT")
                    // Validate even a later action before transmitting the original.
                    let verify = actions["verify"]
                    let verification = try verify?.request(
                        for: current, pointer: pointer, method: "POST",
                        body: Self.json(["oid": pointer.oid, "size": pointer.size]))
                    let response = try await action(
                        upload, authorization: put, received: received, authenticated: object.authenticated,
                        upload: file, sink: .bytes(64 << 10))
                    guard response.status == 200, (try? Stamp.inspect(file)) == stamp else {
                        throw CloudTransportError.invalidObject
                    }
                    if let verify, let verification {
                        let confirmation = try await action(
                            verification, authorization: verify, received: received,
                            authenticated: object.authenticated, sink: .bytes(64 << 10))
                        guard confirmation.status == 200 else { throw CloudTransportError.lfsUnavailable }
                        return .verifyCompleted
                    }
                    return .uploadCompleted
                } catch CloudTransportError.actionExpired where attempt < 2 {
                    continue
                }
            }
            throw CloudTransportError.actionExpired
        }
    }

    public func downloadLFS(
        _ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, to destination: URL
    ) async throws {
        guard (0...5 << 30).contains(pointer.size) else { throw CloudTransportError.capacity }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let scope = try encoder.encode(repo) + Data("\n\(downloadSession)\n\(branch)".utf8)
        _ = try await AcceleratedDownload.tracked(
            destination: destination, size: pointer.size, oid: pointer.oid, git: false, authority: Digest.of(scope),
            validateSession: validateSession
        ) { [self] output, observation in
            try await fetchLFS(repo, branch: branch, pointer: pointer, output: output, observation: observation)
        }
    }

    private func fetchLFS(
        _ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, output: URL,
        observation: DownloadObservation
    ) async throws -> CloudResponse {
        try await budget.withLFSObject(userID: userID) { [self] in
            for attempt in 0..<3 {
                do {
                    let current = try await checked(repo, branch: branch)
                    let object = try await batch(current, branch: branch, pointer: pointer, upload: false)
                    let received = ContinuousClock.now
                    guard let download = object.actions?["download"], object.actions?.count == 1 else {
                        throw CloudTransportError.lfsUnavailable
                    }
                    let request = try download.request(for: current, pointer: pointer, method: "GET")
                    let transfer = ObjectDownload(
                        request: request, output: output, length: pointer.size, oid: pointer.oid,
                        git: false, observation: observation
                    ) { [self] part, sink in
                        guard part.url == request.url, part.httpMethod == "GET" else {
                            throw CloudTransportError.unsafeRoute
                        }
                        do {
                            return try await action(
                                part, authorization: download, received: received,
                                authenticated: object.authenticated, sink: sink)
                        } catch CloudTransportError.rateLimited(let until) {
                            // Preserve long cooldowns for the durable queue.
                            // A brief signed-storage burst can recover under
                            // a lower adaptive ceiling after releasing its lease.
                            let seconds = max(1, ceil(until.timeIntervalSinceNow))
                            guard seconds <= 120, part.url?.host != "github.com" else {
                                throw CloudTransportError.rateLimited(until: until)
                            }
                            return CloudResponse(status: 429, headers: ["retry-after": String(Int(seconds))])
                        }
                    }
                    let result = try await transfer.run()
                    guard result.status == 200 else { throw CloudTransportError.lfsUnavailable }
                    return result
                } catch CloudTransportError.actionExpired where attempt < 2 {
                    continue
                }
            }
            throw CloudTransportError.actionExpired
        }
    }
}
