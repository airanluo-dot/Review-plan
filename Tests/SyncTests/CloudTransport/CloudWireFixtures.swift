import Foundation
import Testing

@testable import StudyStore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum RPFixture {
    static let base = String(repeating: "1", count: 40)
    static let commit = String(repeating: "2", count: 40)
    static let later = String(repeating: "3", count: 40)
    static let oldTree = String(repeating: "4", count: 40)
    static let newTree = String(repeating: "5", count: 40)
    static let subTree = String(repeating: "6", count: 40)
    static let other = String(repeating: "7", count: 40)
    static let token = "fixture-only-no-credential"
    static let server = "https://github-cloud.s3.amazonaws.com"
    static let repo = GitHubVaultRepository(
        id: 91, nodeID: "RepoNode91", installationID: 8, userID: 42, owner: "fixture", name: "vault",
        defaultBranch: "main", visibility: "private", canWrite: true, hashAlgorithm: "sha1")
    static let item = Data("abc\n".utf8)

    static func record(
        id: Int64 = 91, name: String = "vault", visibility: String = "private", push: Bool = true,
        description: String = "fixture", created: Date = Date()
    ) -> [String: Any] {
        [
            "id": id, "node_id": "RepoNode\(id)", "name": name, "owner": ["id": 42, "login": "fixture"],
            "default_branch": "main", "private": visibility == "private", "visibility": visibility,
            "permissions": ["pull": true, "push": push], "description": description,
            "created_at": ISO8601DateFormatter().string(from: created),
        ]
    }

    static func installation(id: Int = 8, level: String = "write", suspended: Bool = false) -> [String: Any] {
        var result: [String: Any] = [
            "id": id, "account": ["id": 42, "login": "fixture"], "permissions": ["contents": level],
            "repository_selection": "selected",
        ]
        if suspended { result["suspended_at"] = "2026-08-10T16:39:51Z" }
        return result
    }

    static func reference(_ oid: String = base, branch: String = "main") -> [String: Any] {
        ["ref": "refs/heads/" + branch, "node_id": "RefNode", "object": ["type": "commit", "sha": oid]]
    }

    static func gitCommit(
        _ oid: String, tree: String = newTree, parents: [String] = [base], message: String = "fixture",
        listing: Bool = false
    ) -> [String: Any] {
        var value: [String: Any] = ["sha": oid, "parents": parents.map { ["sha": $0] }]
        let metadata: [String: Any] = [
            "tree": ["sha": tree], "message": message, "committer": ["date": "2026-12-25T23:46:00Z"],
        ]
        if listing { value["commit"] = metadata } else { value.merge(metadata) { $1 } }
        return value
    }

    static func tree(_ oid: String, _ entries: [[String: Any]], cut: Bool = false) -> [String: Any] {
        ["sha": oid, "tree": entries, "truncated": cut]
    }

    static func file(
        _ path: String, oid: String = other, mode: String = "100644", size: Int64 = 4
    ) -> [String: Any] {
        [
            "path": path, "sha": oid, "size": size, "mode": mode,
            "type": mode == "040000" ? "tree" : (mode == "160000" ? "commit" : "blob"),
        ]
    }

    static func json(_ value: Any, _ status: Int = 200, headers: [String: String] = [:]) throws -> CloudResponse {
        CloudResponse(status: status, headers: headers, data: try JSONSerialization.data(withJSONObject: value))
    }

    static func requiredError<T>(
        _ error: CloudTransportError, _ operation: () async throws -> T, source: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await operation()
            Issue.record("Expected a transport refusal", sourceLocation: source)
        } catch let received {
            #expect(received as? CloudTransportError == error, sourceLocation: source)
        }
    }

    static func folder() throws -> URL {
        let location = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlanFixture-\(UUID())")
        try FileTree.ensure(location)
        return location
    }

    static func client(
        _ wire: any CloudWire, budget: CloudRequestBudget = .init(mutationInterval: 0),
        token: @escaping GitHubCloud.TokenProvider = { _ in RPFixture.token }
    ) -> GitHubCloud {
        GitHubCloud(userID: 42, token: token, wire: wire, budget: budget)
    }
}

struct RPRequest: Sendable {
    let url: URL
    let request: URLRequest
    let upload: URL?
    let sink: CloudSink
    let ordinal: Int
    var path: String { url.path }
    var method: String { request.httpMethod ?? "GET" }
    var route: String { method + " " + path }
    var query: [URLQueryItem] { URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    func value(_ item: String) -> String? { query.first { $0.name == item }?.value }
    var auth: String? { request.value(forHTTPHeaderField: "Authorization") }

    func body() throws -> [String: Any] {
        let bytes = try upload.map { try Data(contentsOf: $0) } ?? request.httpBody ?? Data()
        guard let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw CloudTransportError.invalidResponse
        }
        return result
    }

    func input() throws -> [String: Any] {
        guard let variables = try body()["variables"] as? [String: Any],
            let input = variables["input"] as? [String: Any]
        else { throw CloudTransportError.invalidResponse }
        return input
    }

    func receive(_ bytes: Data) throws -> CloudResponse {
        guard case .object(let target, let size, let oid, let git) = sink else {
            throw CloudTransportError.invalidResponse
        }
        let writer = try CloudObjectWriter(destination: target, size: size, oid: oid, git: git)
        try writer.append(bytes)
        try writer.finish()
        return CloudResponse(status: 200)
    }
}

/// No URL, header, body or fixture secret is included in the retained log.
actor RPWire: CloudWire {
    typealias Handler = @Sendable (RPRequest) throws -> CloudResponse?
    let handle: Handler
    private(set) var routes = [String]()
    private var counters = [String: Int]()

    init(_ handle: @escaping Handler = { _ in nil }) { self.handle = handle }

    func count(_ route: String) -> Int { counters[route, default: 0] }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
            !url.absoluteString.contains(RPFixture.token)
        else { throw CloudTransportError.unsafeRoute }
        let route = (request.httpMethod ?? "GET") + " " + url.path
        let ordinal = counters[route, default: 0] + 1
        counters[route] = ordinal
        routes.append(route)
        let call = RPRequest(url: url, request: request, upload: upload, sink: sink, ordinal: ordinal)
        if url.host == "api.github.com" {
            guard request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2026-03-10",
                call.auth?.hasPrefix("Bearer ") == true
            else { throw CloudTransportError.unauthorized }
        }
        if let response = try handle(call) { return response }
        switch route {
        case "GET /user": return try RPFixture.json(["id": 42, "login": "fixture"])
        case "GET /user/installations":
            return try RPFixture.json(["total_count": 1, "installations": [RPFixture.installation()]])
        case "GET /user/installations/8/repositories":
            return try RPFixture.json(["total_count": 1, "repositories": [RPFixture.record()]])
        case "GET /repos/fixture/vault": return try RPFixture.json(RPFixture.record())
        case "GET /repos/fixture/vault/hash-algorithm": return try RPFixture.json(["hash_algorithm": "sha1"])
        case "GET /repos/fixture/vault/git/ref/heads/main": return try RPFixture.json(RPFixture.reference())
        default: throw CloudTransportError.unsafeRoute
        }
    }
}
