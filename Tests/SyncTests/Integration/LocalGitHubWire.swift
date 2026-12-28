#if os(macOS)
import Foundation
import StudyCore
import Testing
@testable import StudyStore

/// Simulates only the provider-facing HTTP boundary. Auth scoping, budgets,
/// GraphQL input, byte serialization, merge, the journal and the downloader
/// all run their production code. Git itself owns objects and ref atomicity.
actor LocalGitHubWire: CloudWire {
    enum Fault { case competingCommit, loseResponse, advanceThenLose, unauthorized, nonFastForward, rejectRule }
    private(set) var events = [String]()
    private(set) var gitObjects = 0
    private(set) var pushes = 0
    private(set) var smallPushes = 0
    private(set) var lostOID: String?
    private(set) var stale = 0
    private var authorized = true
    private var next: Fault?
    private var objects = [String: Data]()
    private var verified = Set<String>()
    private var truncateNextTree = false
    private var hideAfterPush = false
    let git: IsolatedGit

    private let credentialIsValid: @Sendable (String) throws -> Bool

    init(_ git: IsolatedGit, credential: (@Sendable (String) throws -> Bool)? = nil) {
        self.git = git
        credentialIsValid = credential ?? { [git] value in value == git.transportHeader }
    }
    func arm(_ fault: Fault) { next = fault }
    func allow(_ yes: Bool) { authorized = yes }
    func cutTree() { truncateNextTree = true }
    func revokeAfterPush() { hideAfterPush = true }

    nonisolated func engine(_ library: Library, fast: Bool = false) -> CloudCoordinator {
        let service = GitHubCloud(
            userID: git.userID, token: { [git] _ in git.transportHeader },
            wire: self, budget: .init(mutationInterval: 0, minuteBudget: 10_000))
        return .init(
            library: library, transport: service, userID: git.userID,
            credentialContext: "isolated-git", enableVerifiedFastPath: fast)
    }

    private func response(_ data: Any, _ status: Int = 200, headers: [String: String] = [:]) throws -> CloudResponse
    {
        .init(
            status: status, headers: headers,
            data: try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys, .withoutEscapingSlashes]))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw IsolatedGit.Failure.malformed }
        return result
    }

    private func deliver(_ data: Data, to sink: CloudSink) throws -> CloudResponse {
        guard case .object(let url, let length, let oid, let isGit) = sink else {
            throw IsolatedGit.Failure.malformed
        }
        let output = try CloudObjectWriter(destination: url, size: length, oid: oid, git: isGit)
        try output.append(data)
        try output.finish()
        return CloudResponse(status: 200)
    }

    private func repository() -> [String: Any] {
        [
            "id": git.repoID, "name": git.name, "node_id": git.nodeID,
            "owner": ["login": git.owner, "id": git.userID] as [String: Any],
            "default_branch": git.branch, "visibility": "private", "private": true,
            "permissions": ["pull": true, "push": true], "disabled": false, "archived": false,
        ]
    }

    private func graph(_ body: [String: Any]) throws -> CloudResponse {
        guard let query = body["query"] as? String,
            let input = (body["variables"] as? [String: Any])?["input"] as? [String: Any],
            let request = input["clientMutationId"] as? String
        else { throw IsolatedGit.Failure.malformed }
        let small = query.contains("createCommitOnBranch(input:")
        let parent: String
        let commit: String
        if small {
            guard let before = input["expectedHeadOid"] as? String,
                (input["branch"] as? [String: String])?["id"] == git.referenceID,
                let changes = input["fileChanges"] as? [String: [[String: String]]],
                let message = (input["message"] as? [String: String])?["headline"],
                message == "ReviewPlan sync [\(request)]"
            else { throw IsolatedGit.Failure.malformed }
            parent = before
            var updates = [(String, String?)]()
            for change in changes["additions"] ?? [] {
                guard let path = change["path"], let raw = change["contents"], let bytes = Data(base64Encoded: raw)
                else { throw IsolatedGit.Failure.malformed }
                updates.append((path, try git.hash(bytes)))
            }
            for change in changes["deletions"] ?? [] {
                guard let path = change["path"] else { throw IsolatedGit.Failure.malformed }
                updates.append((path, nil))
            }
            let tree = try git.writeTree(base: git.tree(of: parent), updates: updates)
            commit = try git.commit(tree: tree, parent: parent, message: message)
        } else {
            guard query.contains("updateRefs(input:"), input["repositoryId"] as? String == git.nodeID,
                let refs = input["refUpdates"] as? [[String: Any]], refs.count == 1, let ref = refs.first,
                let before = ref["beforeOid"] as? String, let after = ref["afterOid"] as? String,
                ref["name"] as? String == git.fixtureBranch, ref["force"] as? Bool == false,
                try git.string(["rev-parse", after + "^"]) == before
            else { throw IsolatedGit.Failure.malformed }
            parent = before
            commit = after
        }
        let active = next
        next = nil
        switch active {
        case .competingCommit:
            _ = try git.append("unmanaged/manual.txt", bytes: Data("concurrent".utf8))
        case .nonFastForward:
            let earlier = try git.string(["rev-parse", parent + "^"])
            try git.move(before: parent, after: earlier)
        case .rejectRule:
            return try response(["errors": [["type": "FORBIDDEN", "message": "protected branch rule"]]])
        case .unauthorized: return try response(["message": "unauthorized"], 401)
        default: break
        }
        do { try git.move(before: parent, after: commit) } catch IsolatedGit.Failure.rejected {
            stale += 1
            return try response([
                "errors": [["type": "STALE_DATA", "message": "beforeOid does not match the expected head"]]
            ])
        }
        pushes += 1
        if small { smallPushes += 1 }
        if hideAfterPush {
            authorized = false
            hideAfterPush = false
            throw CloudTransportError.network
        }
        if active == .advanceThenLose {
            _ = try git.append("inbox/later.txt", bytes: Data("arrived after C".utf8))
        }
        if active == .loseResponse || active == .advanceThenLose {
            lostOID = commit
            throw CloudTransportError.network
        }
        var result: [String: Any] = ["clientMutationId": request]
        if small { result["commit"] = ["oid": commit] }
        return try response(["data": [small ? "createCommitOnBranch" : "updateRefs": result]])
    }

    private func batch(_ request: URLRequest, body: [String: Any]) throws -> CloudResponse {
        guard let header = request.value(forHTTPHeaderField: "Authorization"), header.hasPrefix("Basic "),
            let decoded = Data(base64Encoded: String(header.dropFirst(6))),
            let credential = String(data: decoded, encoding: .utf8), credential.hasPrefix("x-access-token:"),
            try credentialIsValid(String(credential.dropFirst("x-access-token:".count))),
            request.value(forHTTPHeaderField: "Content-Type") == GitHubCloud.lfsJSON,
            let operation = body["operation"] as? String,
            body["transfers"] as? [String] == ["basic"],
            (body["ref"] as? [String: String])?["name"] == git.fixtureBranch,
            let target = (body["objects"] as? [[String: Any]])?.first, let oid = target["oid"] as? String,
            GitBlobHash.valid(oid, length: 64), let size = target["size"] as? Int
        else { throw IsolatedGit.Failure.malformed }
        var row: [String: Any] = ["oid": oid, "size": size, "authenticated": true]
        let path = "https://github-cloud.s3.amazonaws.com/fixture/"
        func action(_ method: String) -> [String: Any] {
            [
                "href": path + method + "/" + oid, "header": ["Authorization": "Scoped-to-this-object"],
                "expires_in": 60,
            ]
        }
        if operation == "upload", !verified.contains(oid) {
            row["actions"] = ["upload": action("upload"), "verify": action("verify")]
        } else if operation == "download" {
            guard verified.contains(oid) else { return try response(["message": "missing"], 404) }
            row["actions"] = ["download": action("download")]
        }
        return try response(["transfer": "basic", "objects": [row]])
    }

    private func lfsObject(_ request: URLRequest, path: String, upload: URL?, sink: CloudSink) throws
        -> CloudResponse
    {
        guard request.value(forHTTPHeaderField: "Authorization") == "Scoped-to-this-object",
            request.value(forHTTPHeaderField: "Cookie") == nil,
            let oid = path.split(separator: "/").last.map(String.init),
            GitBlobHash.valid(oid, length: 64)
        else { throw IsolatedGit.Failure.malformed }
        switch request.httpMethod {
        case "PUT":
            guard path == "/fixture/upload/" + oid, let upload else { throw IsolatedGit.Failure.malformed }
            let data = try Data(contentsOf: upload)
            guard Digest.of(data) == oid else { throw IsolatedGit.Failure.malformed }
            objects[oid] = data
            return .init(status: 200)
        case "POST":
            let input = try object(request.httpBody ?? Data())
            guard path == "/fixture/verify/" + oid, input["oid"] as? String == oid,
                let value = objects[oid], input["size"] as? Int == value.count
            else { throw IsolatedGit.Failure.malformed }
            verified.insert(oid)
            return .init(status: 200)
        case "GET":
            guard path == "/fixture/download/" + oid, verified.contains(oid), let data = objects[oid] else {
                throw IsolatedGit.Failure.malformed
            }
            return try deliver(data, to: sink)
        default: throw IsolatedGit.Failure.malformed
        }
    }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        guard let url = request.url, url.scheme == "https", let host = url.host, let method = request.httpMethod,
            url.user == nil, url.password == nil
        else { throw IsolatedGit.Failure.malformed }
        let path = url.path
        let folder = "/repos/\(git.owner)/\(git.name)"
        if !authorized { return try response(["message": "unavailable"], 404) }
        if host == "github-cloud.s3.amazonaws.com" {
            events.append("storage-" + method)
            return try lfsObject(request, path: path, upload: upload, sink: sink)
        }
        let data = try upload.map { try Data(contentsOf: $0) } ?? request.httpBody ?? Data()
        if host == "github.com" {
            guard method == "POST", path == "/\(git.owner)/\(git.name).git/info/lfs/objects/batch"
            else { throw IsolatedGit.Failure.malformed }
            events.append("batch")
            return try batch(request, body: object(data))
        }
        guard host == "api.github.com", let header = request.value(forHTTPHeaderField: "Authorization"),
            header.hasPrefix("Bearer "), try credentialIsValid(String(header.dropFirst(7))),
            request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == GitHubCloud.apiVersion
        else { throw IsolatedGit.Failure.malformed }
        if method == "GET" && path == "/user" {
            return try response(["login": git.owner, "id": git.userID] as [String: Any])
        }
        if method == "GET" && path == "/user/installations" {
            let installation: [String: Any] = [
                "id": git.installation, "repository_selection": "selected",
                "account": ["id": git.userID, "login": git.owner] as [String: Any],
                "permissions": ["contents": "write"],
            ]
            return try response(["total_count": 1, "installations": [installation]] as [String: Any])
        }
        if method == "GET" && path == "/user/installations/\(git.installation)/repositories" {
            return try response(["total_count": 1, "repositories": [repository()]] as [String: Any])
        }
        if method == "GET" && path == folder { return try response(repository()) }
        if method == "GET" && path == folder + "/hash-algorithm" { return try response(["hash_algorithm": "sha1"]) }
        if method == "GET" && path == folder + "/git/ref/heads/" + git.branch {
            let oid = try git.head()
            let tag = "\"\(oid)\""
            if request.value(forHTTPHeaderField: "If-None-Match") == tag {
                events.append("304")
                return .init(status: 304)
            }
            events.append("head")
            let payload: [String: Any] = [
                "object": ["type": "commit", "sha": oid],
                "ref": git.fixtureBranch, "node_id": git.referenceID,
            ]
            return try response(payload, headers: ["etag": tag])
        }
        if method == "GET" && path.hasPrefix(folder + "/git/commits/") {
            return try response(git.describe(url.lastPathComponent))
        }
        if method == "GET" && path.hasPrefix(folder + "/git/trees/") {
            let recursive = url.query == "recursive=1"
            let cut = truncateNextTree && recursive
            if cut { truncateNextTree = false; events.append("truncated") }
            let values = cut ? [] : try git.files(url.lastPathComponent, recursive: recursive)
            return try response(["sha": url.lastPathComponent, "truncated": cut, "tree": values] as [String: Any])
        }
        if method == "GET" && path.hasPrefix(folder + "/git/blobs/") {
            guard GitBlobHash.valid(url.lastPathComponent) else { throw IsolatedGit.Failure.malformed }
            gitObjects += 1
            return try deliver(git.run(["cat-file", "blob", url.lastPathComponent]), to: sink)
        }
        if method == "GET" && path == folder + "/commits" {
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let oid = params.first(where: { $0.name == "sha" })?.value, GitBlobHash.valid(oid),
                let n = params.first(where: { $0.name == "page" })?.value.flatMap(Int.init), n > 0
            else {
                throw IsolatedGit.Failure.malformed
            }
            let commits = try git.string(["rev-list", "--max-count=100", "--skip=\((n - 1) * 100)", oid]).split(
                separator: "\n")
            return try response(commits.map { try git.describe(String($0), listed: true) })
        }
        if method == "GET" && path.hasPrefix(folder + "/compare/") {
            let params = url.lastPathComponent.components(separatedBy: "...")
            guard params.count == 2, params.allSatisfy({ GitBlobHash.valid($0) }) else {
                throw IsolatedGit.Failure.malformed
            }
            let base = try git.string(["merge-base"] + params)
            let a = try git.string(["rev-list", "--count", base + ".." + params[0]])
            let b = try git.string(["rev-list", "--count", base + ".." + params[1]])
            let json: [String: Any] = [
                "status": base == params[0] ? "ahead" : base == params[1] ? "behind" : "diverged",
                "base_commit": ["sha": params[0]], "merge_base_commit": ["sha": base],
                "ahead_by": Int(b) ?? -1, "behind_by": Int(a) ?? -1,
            ]
            return try response(json)
        }
        if method == "POST" && path == folder + "/git/blobs" {
            events.append("blob")
            let input = try object(data)
            guard let base64 = input["content"] as? String, input["encoding"] as? String == "base64",
                let bytes = Data(base64Encoded: base64)
            else { throw IsolatedGit.Failure.malformed }
            return try response(["sha": git.hash(bytes)], 201)
        }
        if method == "POST" && path == folder + "/git/trees" {
            events.append("tree")
            let input = try object(data)
            guard let base = input["base_tree"] as? String, let rows = input["tree"] as? [[String: Any]]
            else { throw IsolatedGit.Failure.malformed }
            let changes = try rows.map { row -> (String, String?) in
                guard let path = row["path"] as? String, row["mode"] as? String == "100644",
                    row["type"] as? String == "blob", row["sha"] != nil
                else { throw IsolatedGit.Failure.malformed }
                return (path, row["sha"] as? String)
            }
            return try response(["sha": git.writeTree(base: base, updates: changes)], 201)
        }
        if method == "POST" && path == folder + "/git/commits" {
            events.append("commit")
            let input = try object(data)
            guard let tree = input["tree"] as? String, let message = input["message"] as? String,
                let parents = input["parents"] as? [String], parents.count == 1
            else { throw IsolatedGit.Failure.malformed }
            let oid = try git.commit(tree: tree, parent: parents[0], message: message)
            return try response(git.describe(oid), 201)
        }
        if method == "POST" && path == "/graphql" {
            events.append("graph")
            return try graph(object(data))
        }
        throw IsolatedGit.Failure.malformed
    }
}
#endif
