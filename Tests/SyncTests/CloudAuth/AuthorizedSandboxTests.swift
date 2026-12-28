#if os(macOS)
import Darwin
import Foundation
import StudyCore
import Testing

@testable import StudyStore

/// Never inspect another client's credential store or inherit a general GitHub
/// token. The normal test build has no path to the operator's dedicated UAT.
private enum SandboxStop: Error {
    case disabled, configuration, confirmation, credential, wrongAccount, notIsolated, branchMoved
    case invalidMarker, unexpectedMutation, missingRejection, missingProof, officialPointerMismatch
}

private struct SandboxApproval: Sendable {
    enum Mode: String {
        case read, cas, fast, lfs, large
        var bytes: Int64? {
            switch self {
            case .lfs: return 64 << 10
            case .large: return 129 << 20
            default: return nil
            }
        }
    }

    static let prefix = "REVIEWPLAN_SANDBOX_"
    static let markerPath = "REVIEWPLAN-SANDBOX.txt"
    static let inputs = [
        "RUN", "USER_ID", "APP_ID", "INSTALLATION_ID", "REPOSITORY_ID",
        "REPOSITORY", "BRANCH", "HEAD", "APPROVE", "LFS_BUDGET",
    ]
    let mode: Mode
    let user: Int64
    let app: Int64
    let installation: Int64
    let repository: Int64
    let name: String
    let branch: String
    let head: String
    var owner: String { String(name.prefix { $0 != "/" }) }
    var marker: Data { Data("reviewplan-sandbox-v1 \(repository) \(branch)\n".utf8) }

    private static func variable(_ name: String) -> String? {
        getenv(name).flatMap { String(validatingCString: $0) }
    }

    static var enabled: Bool {
        #if REVIEWPLAN_AUTHORIZED_SANDBOX
        guard variable("CI") == nil, variable("GITHUB_ACTIONS") == nil else { return false }
        return Mode(rawValue: variable(prefix + "RUN") ?? "") != nil
        #else
        return false
        #endif
    }

    static func live() throws -> Self {
        guard enabled else { throw SandboxStop.disabled }
        return try Self(
            Dictionary(
                uniqueKeysWithValues: inputs.compactMap { key in
                    variable(prefix + key).map { (key, $0) }
                }))
    }

    init(_ values: [String: String]) throws {
        func identifier(_ key: String) throws -> Int64 {
            guard let value = values[key], let id = Int64(value), id > 0, String(id) == value else {
                throw SandboxStop.configuration
            }
            return id
        }
        guard let mode = Mode(rawValue: values["RUN"] ?? ""),
            let name = values["REPOSITORY"], let branch = values["BRANCH"], let head = values["HEAD"],
            let repo = name.split(separator: "/").last,
            repo.hasPrefix("reviewplan-sandbox-"), repo.count > "reviewplan-sandbox-".count,
            let nonce = UUID(uuidString: String(branch.split(separator: "/").last ?? "")),
            branch == "reviewplan-sandbox/" + nonce.uuidString.lowercased(),
            (try? GitHubSource(repository: name, ref: branch)) != nil,
            GitBlobHash.valid(head), head.contains(where: { $0 != "0" })
        else { throw SandboxStop.configuration }
        self.mode = mode
        self.name = name
        self.branch = branch
        self.head = head
        user = try identifier("USER_ID")
        app = try identifier("APP_ID")
        installation = try identifier("INSTALLATION_ID")
        repository = try identifier("REPOSITORY_ID")
        guard repository != 1_512_006_981 else { throw SandboxStop.notIsolated }
        let confirmation = "\(mode.rawValue)|\(user)|\(app)|\(installation)|\(repository)|\(name)|\(branch)|\(head)"
        guard values["APPROVE"] == confirmation else { throw SandboxStop.confirmation }
        if let count = mode.bytes {
            guard values["LFS_BUDGET"] == "accept-storage-and-bandwidth-\(count)" else {
                throw SandboxStop.confirmation
            }
        }
    }

    func validate(
        _ repo: GitHubVaultRepository, selection: CloudInstallation, userLogin: String, appID: Int64
    ) throws {
        guard repo.userID == user, owner == userLogin, appID == app, selection.account == owner else {
            throw SandboxStop.wrongAccount
        }
        guard selection.id == installation, selection.selection == "selected", !selection.suspended,
            repo.installationID == installation, repo.id == repository, repo.fullName == name,
            repo.isPrivate, !repo.nodeID.isEmpty, repo.hashAlgorithm == "sha1", repo.defaultBranch != branch,
            mode == .read || (repo.canWrite && selection.contents == "write")
        else { throw SandboxStop.notIsolated }
    }

    func verifyInitial(_ files: [CloudFile]) throws {
        guard files.count <= 2, files.filter({ $0.path == Self.markerPath }).count == 1,
            files.allSatisfy({
                $0.mode == "100644" && $0.size <= (1 << 20)
                    && [Self.markerPath, "README.md"].contains($0.path)
            }),
            let proof = files.first(where: { $0.path == Self.markerPath }),
            proof.oid == GitBlobHash.oid(marker), proof.size == marker.count
        else { throw SandboxStop.invalidMarker }
    }

    func credential() throws -> String {
        #if REVIEWPLAN_AUTHORIZED_SANDBOX
        guard Self.enabled, let path = Self.variable(Self.prefix + "CREDENTIAL_DIR"),
            path.hasPrefix("/"), !path.hasSuffix("/")
        else { throw SandboxStop.credential }
        guard let source = Self.variable("REVIEWPLAN_SOURCE_ROOT"),
            (try? FileTree.disjoint(URL(fileURLWithPath: source), URL(fileURLWithPath: path))) != nil
        else { throw SandboxStop.credential }
        let directory = open(path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw SandboxStop.credential }
        defer { close(directory) }
        var attributes = stat()
        guard fstat(directory, &attributes) == 0, attributes.st_uid == geteuid(),
            attributes.st_mode & 0o777 == 0o700
        else { throw SandboxStop.credential }
        let fd = openat(directory, "reviewplan-\(repository).uat", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw SandboxStop.credential }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        guard fstat(fd, &attributes) == 0, attributes.st_uid == geteuid(), attributes.st_nlink == 1,
            attributes.st_mode & S_IFMT == S_IFREG, [0o400, 0o600].contains(attributes.st_mode & 0o777),
            (5...1025).contains(attributes.st_size), let bytes = try? input.read(upToCount: 1026),
            bytes.count == attributes.st_size, var token = String(data: bytes, encoding: .utf8)
        else { throw SandboxStop.credential }
        if token.hasSuffix("\n") { token.removeLast() }
        guard token.hasPrefix("ghu_"), (try? GitHubSource.validate(token: token)) != nil else {
            throw SandboxStop.credential
        }
        return token
        #else
        throw SandboxStop.disabled
        #endif
    }

    func officialTool() throws -> URL? {
        guard mode.bytes != nil else { return nil }
        guard Self.enabled, let path = Self.variable(Self.prefix + "LFS_TOOL"), path.hasPrefix("/"),
            URL(fileURLWithPath: path).lastPathComponent == "git-lfs",
            FileManager.default.isExecutableFile(atPath: path)
        else { throw SandboxStop.officialPointerMismatch }
        return URL(fileURLWithPath: path)
    }
}

/// A second, test-specific fence under the production transport. Only the
/// verified repository can receive Git objects. No REST ref edits, repository
/// creation, changes of visibility or file deletion are accepted here.
private actor SandboxWire: CloudWire {
    let approval: SandboxApproval
    private let transport = CloudURLSession()
    private var bound: (repoNode: String, refNode: String, pointer: LFSPointer?)?
    private var fastExpected: String?
    private var putCount = 0
    private(set) var lostReply = false
    private(set) var graphCalls = 0

    init(_ approval: SandboxApproval) { self.approval = approval }

    func arm(repo: GitHubVaultRepository, refNode: String, pointer: LFSPointer?) throws {
        guard bound == nil, approval.mode != .read, repo.id == approval.repository, repo.fullName == approval.name,
            repo.installationID == approval.installation, repo.userID == approval.user, !repo.nodeID.isEmpty,
            repo.defaultBranch != approval.branch, repo.hashAlgorithm == "sha1",
            repo.canWrite, repo.isPrivate, !refNode.isEmpty, pointer?.size == approval.mode.bytes
        else { throw SandboxStop.notIsolated }
        bound = (repo.nodeID, refNode, pointer)
    }

    func loseNextFastReply(expected: String) { fastExpected = expected }

    func check(_ request: URLRequest) throws -> Bool {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, url.fragment == nil
        else { throw SandboxStop.unexpectedMutation }
        let root = "/repos/" + approval.name
        let path = url.path
        if request.httpMethod == "GET", url.host == "api.github.com" {
            guard
                ["/user", "/user/installations", "/user/installations/\(approval.installation)/repositories", root]
                    .contains(path) || path.hasPrefix(root + "/")
            else { throw SandboxStop.notIsolated }
            return false
        }
        guard let bound, approval.mode != .read else { throw SandboxStop.unexpectedMutation }
        if url.host == "api.github.com" {
            guard request.httpMethod == "POST", url.query == nil else { throw SandboxStop.unexpectedMutation }
            if ["blobs", "trees", "commits"].contains(where: { path == root + "/git/" + $0 }) { return false }
            guard path == "/graphql", let body = request.httpBody,
                let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                let inputs = json["variables"] as? [String: Any], let input = inputs["input"] as? [String: Any],
                let query = json["query"] as? String
            else { throw SandboxStop.unexpectedMutation }
            if let refs = input["refUpdates"] as? [[String: Any]] {
                guard query.contains("updateRefs(input:"), refs.count == 1,
                    input["repositoryId"] as? String == bound.repoNode,
                    refs[0]["name"] as? String == "refs/heads/" + approval.branch,
                    refs[0]["force"] as? Bool == false,
                    refs[0]["beforeOid"] as? String == approval.head,
                    let after = refs[0]["afterOid"] as? String, GitBlobHash.valid(after),
                    after.contains(where: { $0 != "0" })
                else { throw SandboxStop.unexpectedMutation }
                return false
            }
            guard approval.mode == .fast, let expected = fastExpected, !lostReply,
                query.contains("createCommitOnBranch(input:"),
                (input["branch"] as? [String: String])?["id"] == bound.refNode,
                input["expectedHeadOid"] as? String == expected,
                let changes = input["fileChanges"] as? [String: Any],
                (changes["deletions"] as? [Any])?.isEmpty == true,
                let additions = changes["additions"] as? [[String: String]], additions.count == 1,
                additions[0]["path"] == SyntheticVault.document
            else { throw SandboxStop.unexpectedMutation }
            return true
        }
        guard let pointer = bound.pointer else { throw SandboxStop.unexpectedMutation }
        if url.host == "github.com", path == "/\(approval.name).git/info/lfs/objects/batch" {
            guard request.httpMethod == "POST", let body = request.httpBody,
                let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                (json["ref"] as? [String: String])?["name"] == "refs/heads/" + approval.branch,
                let objects = json["objects"] as? [[String: Any]], objects.count == 1,
                objects[0]["oid"] as? String == pointer.oid, objects[0]["size"] as? Int64 == pointer.size
            else { throw SandboxStop.unexpectedMutation }
            return false
        }
        // Only production-validated LFS actions can reach this branch.
        let github = "/\(approval.name).git/info/lfs/objects/\(pointer.oid)"
        guard
            (url.host == "github.com" && (path == github || path == github + "/verify"))
                || ["github-cloud.s3.amazonaws.com", "github-cloud.githubusercontent.com"].contains(url.host ?? ""),
            ["GET", "PUT", "POST"].contains(request.httpMethod ?? "")
        else { throw SandboxStop.unexpectedMutation }
        if request.httpMethod == "PUT" {
            guard putCount == 0 else { throw SandboxStop.unexpectedMutation }
            putCount += 1
        }
        return false
    }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        let dropFastSuccess = try check(request)
        if request.url?.host == "api.github.com", request.url?.path == "/graphql" { graphCalls += 1 }
        let result = try await transport.send(request, upload: upload, sink: sink)
        if dropFastSuccess, result.status == 200,
            let graph = try? JSONSerialization.jsonObject(with: result.data) as? [String: Any],
            graph["errors"] == nil || (graph["errors"] as? [Any])?.isEmpty == true,
            let data = graph["data"] as? [String: Any],
            let payload = data["createCommitOnBranch"] as? [String: Any], payload["commit"] is [String: Any]
        {
            lostReply = true
            throw CloudTransportError.network
        }
        return result
    }
}

private struct SyntheticVault {
    static let lessonRoot = "content/Sandbox/Unit/Lesson"
    static let document = lessonRoot + "/Example.md"
    static let asset = lessonRoot + "/附件/Probe.txt"
    let lesson = UUID(), module = UUID(), block = UUID(), attachment = UUID()
    let manifest = VaultManifest(displayName: "ReviewPlan sandbox", personalStatePolicy: "disabled")
    let store: DiskVaultObjects
    let original: URL
    let pointer: LFSPointer?

    init(at home: URL, bytes: Int64?) throws {
        store = DiskVaultObjects(home: home, namespace: UUID())
        original = home.appendingPathComponent("original.txt")
        guard let bytes else { pointer = nil; return }
        try store.checkSpace(bytes * 3)
        try Data("Synthetic ReviewPlan original \(UUID())\n".utf8).write(to: original, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: original)
        defer { try? handle.close() }
        var remaining = bytes - Int64(try handle.seekToEnd())
        let part = Data(repeating: 65, count: 1 << 20)
        while remaining > 0 {
            try Task.checkCancellation()
            let length = min(Int(remaining), part.count)
            try handle.write(contentsOf: part.prefix(length))
            remaining -= Int64(length)
        }
        try handle.synchronize()
        try handle.close()
        pointer = try LFSPointer(oid: GitBlobHash.sha256(file: original), size: bytes)
    }

    func moduleData(_ text: String) throws -> Data {
        let body = text + (pointer == nil ? "" : "\n[Probe](附件/Probe.txt)")
        return try Data(Markdown.make(header: Header(id: module, title: "Example"), blocks: [(block, body)]).utf8)
    }

    func snapshot() throws -> VaultSnapshot {
        var files: Files = [
            VaultManifest.path: try manifest.encoded(),
            "content/Sandbox/review.json": try Header().encoded(),
            "content/Sandbox/Unit/review.json": try Header().encoded(),
            Self.lessonRoot + "/review.json": try Header(id: lesson).encoded(),
            Self.document: try moduleData("Synthetic test"),
        ]
        if let pointer {
            let item = VaultAttachment(
                attachmentId: attachment, relativePath: "附件/Probe.txt", byteLength: pointer.size,
                mediaType: "text/plain", sha256: pointer.oid, storage: .lfs(pointer.oid))
            files[manifest.registryPath(lesson)] = try VaultRegistry(lessonId: lesson, attachments: [item])
                .encoded()
            files[Self.asset] = pointer.data
            files[".gitattributes"] = try LFSAttributes.merging(nil, paths: [Self.asset])
        }
        let value = VaultSnapshot(files: try files.mapValues { try store.store($0) })
        _ = try VaultFormat(objects: store).validate(value)
        return value
    }

    /// The CLI runs locally, outside any checkout, without a token or access to
    /// inherited Git configuration. It checks the native pointer in both directions.
    func verifyOfficialPointer(tool: URL, original: URL, in root: URL) throws {
        guard let pointer else { throw SandboxStop.officialPointerMismatch }
        let file = root.appendingPathComponent("native.pointer")
        try pointer.data.write(to: file, options: .atomic)
        func run(_ arguments: [String], capture: Bool) throws -> Data {
            let process = Process()
            process.executableURL = tool
            process.currentDirectoryURL = root
            process.arguments = ["pointer"] + arguments
            process.environment = [
                "HOME": root.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0",
            ]
            let pipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = capture ? pipe : FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            let output = capture ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw SandboxStop.officialPointerMismatch }
            return output
        }
        _ = try run(["--check", "--strict", "--file=" + file.path], capture: false)
        guard try run(["--file=" + original.path], capture: true) == pointer.data else {
            throw SandboxStop.officialPointerMismatch
        }
    }
}

private struct SandboxExercise {
    struct User: Decodable { let id: Int64; let login: String }
    struct Installations: Decodable {
        struct Item: Decodable { let id: Int64; let app_id: Int64; let repository_selection: String }
        let total_count: Int
        let installations: [Item]
    }
    struct Repositories: Decodable {
        struct Item: Decodable {
            let id: Int64
            let full_name: String
            let owner: User
            let visibility: String
            let fork: Bool
            let is_template: Bool?
            let archived: Bool
            let disabled: Bool
            let default_branch: String
        }
        let total_count: Int
        let repositories: [Item]
    }
    let approval: SandboxApproval
    let root: URL
    let client: GitHubCloud
    let wire: SandboxWire

    init(_ approval: SandboxApproval, at root: URL) throws {
        let token = try approval.credential()
        self.approval = approval
        self.root = root
        wire = SandboxWire(approval)
        client = GitHubCloud(
            userID: approval.user,
            token: { rejected in
                guard rejected == nil else { throw SandboxStop.credential }
                return token
            }, wire: wire, budget: .shared)
    }

    // Reject broader installation scopes before discovery can inspect another
    // repository. The preflight queries return only the authenticated user's scope.
    func target() async throws -> GitHubVaultRepository {
        let person = try await client.api("user").decode(User.self)
        guard person.id == approval.user, person.login == approval.owner else { throw SandboxStop.wrongAccount }
        let apps = try await client.api("user/installations?per_page=100&page=1").decode(Installations.self)
        guard apps.total_count == 1, apps.installations.count == 1, let app = apps.installations.first,
            app.id == approval.installation, app.app_id == approval.app, app.repository_selection == "selected"
        else { throw SandboxStop.notIsolated }
        let path = "user/installations/\(app.id)/repositories?per_page=100&page=1"
        let selected = try await client.api(path).decode(Repositories.self)
        guard selected.total_count == 1, selected.repositories.count == 1, let repo = selected.repositories.first,
            repo.id == approval.repository, repo.owner.id == approval.user, repo.full_name == approval.name,
            !repo.fork, repo.is_template != true, !repo.archived, !repo.disabled, repo.visibility == "private",
            repo.default_branch != approval.branch
        else { throw SandboxStop.notIsolated }
        let directory = try await client.discover()
        guard directory.installations.count == 1, directory.repositories.count == 1,
            let installation = directory.installations.first, let chosen = directory.repositories.first
        else { throw SandboxStop.notIsolated }
        let verified = try await client.authorize(chosen)
        try approval.validate(verified, selection: installation, userLogin: person.login, appID: app.app_id)
        return verified
    }

    func ensureHead(_ repo: GitHubVaultRepository, _ expected: String) async throws {
        guard try await client.head(repo, branch: approval.branch, etag: nil)?.oid == expected else {
            throw SandboxStop.branchMoved
        }
    }

    func run(officialTool: URL?) async throws {
        let repository = try await target()
        guard let ref = try await client.reference(repository, branch: approval.branch, etag: nil),
            ref.head.oid == approval.head, let refNode = ref.node, !refNode.isEmpty
        else { throw SandboxStop.branchMoved }
        let original = try await client.commit(repository, oid: ref.head.oid)
        let listing = try await client.tree(repository, oid: original.tree)
        try approval.verifyInitial(listing)
        let proof = root.appendingPathComponent("marker")
        try await client.downloadBlob(
            repository, oid: GitBlobHash.oid(approval.marker),
            size: Int64(approval.marker.count), to: proof)
        guard try FileTree.readFile(proof, limit: 512) == approval.marker else { throw SandboxStop.invalidMarker }
        try await ensureHead(repository, approval.head)
        print("Sandbox identity, selected-only private repository, pinned branch and marker verified.")
        guard approval.mode != .read else { return }

        let fixture = try SyntheticVault(at: root, bytes: approval.mode.bytes)
        let snapshot = try fixture.snapshot()
        if let officialTool {
            try fixture.verifyOfficialPointer(tool: officialTool, original: fixture.original, in: root)
        }
        guard try await target() == repository else { throw SandboxStop.notIsolated }
        try await ensureHead(repository, approval.head)
        try await wire.arm(repo: repository, refNode: refNode, pointer: fixture.pointer)
        if let pointer = fixture.pointer {
            let evidence = try await client.uploadLFS(
                repository, branch: approval.branch, pointer: pointer, file: fixture.original)
            guard evidence != .alreadyPresent else { throw SandboxStop.missingProof }
            print("LFS upload evidence \(evidence.rawValue), synthetic bytes \(pointer.size).")
            guard
                try await client.uploadLFS(
                    repository, branch: approval.branch, pointer: pointer, file: fixture.original)
                    == .alreadyPresent
            else { throw SandboxStop.missingProof }
        }
        var changes = [CloudChange]()
        for (path, blob) in snapshot.files.sorted(by: { $0.key < $1.key }) {
            let url = try fixture.store.url(blob)
            try await client.uploadBlob(repository, file: url, oid: blob.oid, size: blob.size)
            changes.append(CloudChange(path: path, oid: blob.oid, file: url))
        }
        let tree = try await client.createTree(repository, baseTree: original.tree, changes: changes)
        let batch = UUID()
        let commit = try await client.createCommit(repository, parent: original.oid, tree: tree, batchID: batch)
        guard try await target() == repository else { throw SandboxStop.notIsolated }
        try await ensureHead(repository, original.oid)
        try await client.publish(
            repository, branch: approval.branch, before: original.oid, after: commit, batchID: batch)
        try await ensureHead(repository, commit)
        guard
            try await client.findPublished(
                repository, before: original.oid, head: commit,
                changes: changes, batchID: batch) == commit
        else { throw SandboxStop.missingProof }
        // Fresh disk namespace forces the real reader to fetch and validate the
        // published manifest, headers, content, registry and Git pointer again.
        let reader = CloudReader(
            transport: client, objects: DiskVaultObjects(home: root, namespace: UUID()),
            repository: repository, budget: .init(), progress: { _ in })
        let accepted = try await reader.read(.init(oid: commit))
        guard accepted.snapshot == snapshot, accepted.commit.parents == [original.oid] else {
            throw SandboxStop.missingProof
        }
        print("Verified conditional publication and readback at \(commit).")
        if let pointer = fixture.pointer, let officialTool {
            let download = root.appendingPathComponent("downloaded.txt")
            guard accepted.index.attachments[fixture.attachment]?.contentHash.hex == pointer.oid else {
                throw SandboxStop.missingProof
            }
            try await client.downloadLFS(repository, branch: approval.branch, pointer: pointer, to: download)
            guard try GitBlobHash.sha256(file: download) == pointer.oid,
                try Stamp.inspect(download).size == pointer.size
            else { throw SandboxStop.missingProof }
            try fixture.verifyOfficialPointer(tool: officialTool, original: download, in: root)
            print("LFS verified by size, SHA-256, repeated Batch query and official git-lfs pointer round trip.")
        }

        // D descends from C, so a mere fast-forward check would accept it. The
        // expected R must still make publication fail when HEAD is already C.
        let next = try fixture.store.store(fixture.moduleData("Second synthetic revision"))
        let nextFile = try fixture.store.url(next)
        var revised = snapshot
        revised.files[SyntheticVault.document] = next
        _ = try VaultFormat(objects: fixture.store).validate(revised)
        try await client.uploadBlob(repository, file: nextFile, oid: next.oid, size: next.size)
        let delta = [CloudChange(path: SyntheticVault.document, oid: next.oid, file: nextFile)]
        let nextTree = try await client.createTree(repository, baseTree: tree, changes: delta)
        let staleBatch = UUID()
        let successor = try await client.createCommit(
            repository, parent: commit, tree: nextTree, batchID: staleBatch)
        guard try await target() == repository else { throw SandboxStop.notIsolated }
        try await ensureHead(repository, commit)
        do {
            try await client.publish(
                repository, branch: approval.branch, before: original.oid, after: successor,
                batchID: staleBatch)
            throw SandboxStop.missingRejection
        } catch CloudTransportError.headMoved {}
        guard await wire.graphCalls == 2 else { throw SandboxStop.missingRejection }
        try await ensureHead(repository, commit)
        print("GitHub rejected the stale beforeOid even for a fast-forward candidate.")
        guard approval.mode == .fast else { return }

        guard try await target() == repository else { throw SandboxStop.notIsolated }
        let fast = UUID()
        await wire.loseNextFastReply(expected: commit)
        do {
            _ = try await client.publishSmall(
                repository, branch: approval.branch, before: commit,
                changes: delta, batchID: fast)
            throw SandboxStop.missingProof
        } catch CloudTransportError.network {
            guard await wire.lostReply else { throw SandboxStop.missingProof }
        }
        guard let head = try await client.head(repository, branch: approval.branch, etag: nil),
            try await client.findPublished(
                repository, before: commit, head: head.oid,
                changes: delta, batchID: fast) == head.oid,
            try await reader.read(head).snapshot == revised, await wire.graphCalls == 3
        else { throw SandboxStop.missingProof }
        print("Recovered the exact fast-path commit after suppressing its successful reply at \(head.oid).")
    }
}

struct AuthorizedSandboxTests {
    private static let sample: [String: String] = {
        let branch = "reviewplan-sandbox/" + UUID().uuidString.lowercased()
        let head = String(repeating: "b", count: 40)
        return [
            "RUN": "cas", "USER_ID": "23", "APP_ID": "17", "INSTALLATION_ID": "19", "REPOSITORY_ID": "37",
            "REPOSITORY": "fixture/reviewplan-sandbox-synthetic", "BRANCH": branch, "HEAD": head,
            "APPROVE": "cas|23|17|19|37|fixture/reviewplan-sandbox-synthetic|\(branch)|\(head)",
        ]
    }()

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlanSandbox-\(UUID())")
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        return root
    }

    @Test func publicGatesRefusePartialOrChangedTargetsWithoutOpeningAnyCredentials() throws {
        let valid = try SandboxApproval(Self.sample)
        #expect(valid.mode == .cas)
        for field in SandboxApproval.inputs where field != "LFS_BUDGET" {
            var incomplete = Self.sample
            incomplete.removeValue(forKey: field)
            #expect(throws: SandboxStop.self) { try SandboxApproval(incomplete) }
        }
        for (field, value) in [
            ("RUN", "unknown"), ("REPOSITORY_ID", "1512006981"),
            ("REPOSITORY", "fixture/ReviewPlan"), ("USER_ID", "20"), ("APP_ID", "12"), ("INSTALLATION_ID", "30"),
            ("BRANCH", "main"), ("BRANCH", "reviewplan-sandbox/../../main"),
            ("HEAD", String(repeating: "c", count: 40)),
        ] {
            var changed = Self.sample
            changed[field] = value
            #expect(throws: SandboxStop.self) { try SandboxApproval(changed) }
        }
        for mode in ["lfs", "large"] {
            var withLFS = Self.sample
            withLFS["RUN"] = mode
            withLFS["APPROVE"] = mode + String(Self.sample["APPROVE"]!.dropFirst(3))
            #expect(throws: SandboxStop.self) { try SandboxApproval(withLFS) }
            withLFS["LFS_BUDGET"] = "accept-storage-and-bandwidth-" + (mode == "lfs" ? "65536" : "135266304")
            #expect(try SandboxApproval(withLFS).mode.bytes != nil)
        }
        #if !REVIEWPLAN_AUTHORIZED_SANDBOX
        #expect(!SandboxApproval.enabled)
        #expect(throws: SandboxStop.self) { try SandboxApproval.live() }
        #endif
    }

    @Test func userScopeDefaultBranchAndNonemptyTreeAreCheckedBeforeAnyWrite() throws {
        let gate = try SandboxApproval(Self.sample)
        func repo(_ id: Int64 = 37, branch: String = "main", visibility: String = "private")
            -> GitHubVaultRepository
        {
            GitHubVaultRepository(
                id: id, nodeID: "fixture", installationID: 19, userID: 23,
                owner: "fixture", name: "reviewplan-sandbox-synthetic", defaultBranch: branch,
                visibility: visibility, canWrite: true, hashAlgorithm: "sha1")
        }
        let one = CloudInstallation(
            id: 19, account: "fixture", selection: "selected", suspended: false, contents: "write")
        let all = CloudInstallation(
            id: 19, account: "fixture", selection: "all", suspended: false, contents: "write")
        try gate.validate(repo(), selection: one, userLogin: "fixture", appID: 17)
        #expect(throws: SandboxStop.self) {
            try gate.validate(repo(), selection: all, userLogin: "fixture", appID: 17)
        }
        #expect(throws: SandboxStop.self) {
            try gate.validate(repo(), selection: one, userLogin: "other", appID: 17)
        }
        for item in [repo(99), repo(branch: gate.branch), repo(visibility: "public")] {
            #expect(throws: SandboxStop.self) {
                try gate.validate(item, selection: one, userLogin: "fixture", appID: 17)
            }
        }
        let proof = CloudFile(
            path: SandboxApproval.markerPath, oid: GitBlobHash.oid(gate.marker),
            size: Int64(gate.marker.count))
        try gate.verifyInitial([proof])
        #expect(throws: SandboxStop.self) { try gate.verifyInitial([]) }
        for item in ["reviewplan-vault.json", ".github/workflows/example.yml", ".gitattributes", "personal.json"] {
            #expect(throws: SandboxStop.self) {
                try gate.verifyInitial([proof, CloudFile(path: item, oid: proof.oid, size: proof.size)])
            }
        }
    }

    @Test func transportFenceRejectsUnexpectedWritesWithoutSendingARequest() async throws {
        let gate = try SandboxApproval(Self.sample)
        let wire = SandboxWire(gate)
        let repository = GitHubVaultRepository(
            id: gate.repository, nodeID: "fixture", installationID: gate.installation, userID: gate.user,
            owner: gate.owner, name: "reviewplan-sandbox-synthetic", defaultBranch: "main", visibility: "private",
            canWrite: true, hashAlgorithm: "sha1")
        func mutation(_ path: String, method: String = "POST") -> URLRequest {
            var request = URLRequest(url: URL(string: "https://api.github.com/" + path)!)
            request.httpMethod = method
            return request
        }
        let root = "repos/" + gate.name
        let blob = mutation(root + "/git/blobs")
        await #expect(throws: SandboxStop.self) { _ = try await wire.check(blob) }
        var readOnly = Self.sample
        readOnly["RUN"] = "read"
        readOnly["APPROVE"] = "read" + String(Self.sample["APPROVE"]!.dropFirst(3))
        let reader = SandboxWire(try SandboxApproval(readOnly))
        await #expect(throws: SandboxStop.self) {
            try await reader.arm(repo: repository, refNode: "ref", pointer: nil)
        }
        try await wire.arm(repo: repository, refNode: "ref", pointer: nil)
        for request in [
            mutation("user/repos"), mutation(root, method: "DELETE"), mutation(root, method: "PATCH"),
            mutation(root + "/git/refs/heads/main", method: "PATCH"),
            mutation("repos/other/reviewplan-sandbox-new/git/trees"),
            mutation("repos/other/private", method: "GET"),
        ] {
            await #expect(throws: SandboxStop.self) { _ = try await wire.check(request) }
        }
        for (target, forced, before, after) in [
            ("main", false, gate.head, String(repeating: "a", count: 40)),
            (gate.branch, true, gate.head, String(repeating: "a", count: 40)),
            (gate.branch, false, gate.head, String(repeating: "0", count: 40)),
            (gate.branch, false, String(repeating: "c", count: 40), String(repeating: "a", count: 40)),
        ] {
            var request = mutation("graphql")
            let update: [String: Any] = [
                "name": "refs/heads/" + target, "force": forced, "beforeOid": before, "afterOid": after,
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "query": "updateRefs(input: ...)",
                "variables": ["input": ["repositoryId": "fixture", "refUpdates": [update]]],
            ])
            await #expect(throws: SandboxStop.self) { _ = try await wire.check(request) }
        }
        #expect(await wire.graphCalls == 0)
    }

    @Test func syntheticVaultAndOfflinePointerRoundTrip() throws {
        let home = try directory()
        defer { try? FileManager.default.removeItem(at: home) }
        for size: Int64? in [nil, 64 << 10] {
            let fixture = try SyntheticVault(at: home, bytes: size)
            let value = try fixture.snapshot()
            let index = try VaultFormat(objects: fixture.store).validate(value)
            #expect(index.entities[fixture.lesson]?.kind == "lesson")
            if let pointer = fixture.pointer {
                #expect(index.attachments[fixture.attachment]?.byteLength == pointer.size)
                let ref = try #require(value.files[SyntheticVault.asset])
                #expect(try LFSPointer(data: fixture.store.read(ref)) == pointer)
                if let path = getenv("REVIEWPLAN_OFFLINE_GIT_LFS_TOOL").flatMap({ String(validatingCString: $0) }),
                    !path.isEmpty
                {
                    guard path.hasPrefix("/"), URL(fileURLWithPath: path).lastPathComponent == "git-lfs",
                        FileManager.default.isExecutableFile(atPath: path)
                    else { throw SandboxStop.officialPointerMismatch }
                    try fixture.verifyOfficialPointer(
                        tool: URL(fileURLWithPath: path), original: fixture.original, in: home)
                }
            }
        }
    }

    @Test(
        .enabled(
            if: SandboxApproval.enabled,
            "Real GitHub sandbox disabled. See Docs/Sync/Sandbox.md for the separate build flag, approval and isolated target."
        ))
    func explicitlyAuthorizedGitHubRoundTrip() async throws {
        let approval = try SandboxApproval.live()
        let tool = try approval.officialTool()
        let home = try directory()
        defer { try? FileManager.default.removeItem(at: home) }
        try await SandboxExercise(approval, at: home).run(officialTool: tool)
    }
}
#endif
