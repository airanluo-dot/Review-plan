#if os(macOS)
import Foundation
import StudyCore
import Testing
@testable import StudyStore

/// A real local bare repository for wire-contract tests. Never inherit a
/// global credential helper, checkout filter, user hooks or remote. All
/// branches, author data, objects and paths are generated fixtures.
final class IsolatedGit: @unchecked Sendable {
    enum Failure: Error { case command(String, Int32), malformed, rejected }
    let root: URL
    let repository: URL
    let transportHeader = "sandbox-only-no-account"
    let branch: String
    var fixtureBranch: String { "refs/heads/" + branch }
    let nodeID = "SyntheticRepoNode"
    let referenceID = "SyntheticRefNode"
    let owner: String
    let name: String
    let userID: Int64
    let repoID: Int64
    let installation: Int64
    let vault = VaultManifest(displayName: "校验用库")

    var remote: GitHubVaultRepository {
        .init(
            id: repoID, nodeID: nodeID, installationID: installation, userID: userID,
            owner: owner, name: name, defaultBranch: branch, visibility: "private",
            canWrite: true, hashAlgorithm: "sha1")
    }

    init(linkedBroker: Bool = false) throws {
        branch = linkedBroker ? "main" : "course-notes"
        owner = linkedBroker ? "fixture" : "student-fixture"
        name = linkedBroker ? "vault" : "offline-fixture"
        userID = linkedBroker ? 740 : 445
        repoID = linkedBroker ? 71 : 840
        installation = linkedBroker ? 23 : 229
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-Git-" + UUID().uuidString)
        repository = root.appendingPathComponent("fixture.git")
        try FileTree.ensure(root)
        try FileTree.ensure(repository)
        try run(["init", "--bare", "-q", "--initial-branch=" + branch, "--object-format=sha1"])
        let base = try string(["mktree"], input: Data())
        let docs = try hash(Data("unmanaged original\n".utf8))
        let readme = try hash(Data("Documentation only.\n".utf8))
        let manifest = try hash(vault.encoded())
        let tree = try writeTree(
            base: base,
            updates: [
                ("README.md", readme), ("unmanaged/untouched.txt", docs), ("reviewplan-vault.json", manifest),
            ])
        let first = try commit(tree: tree, parent: nil, message: "Original")
        try move(before: String(repeating: "0", count: 40), after: first)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func run(_ arguments: [String], input: Data? = nil, allow: Set<Int32> = [0]) throws -> Data {
        guard let operation = arguments.first else { throw Failure.malformed }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = repository
        process.environment = [
            "HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C",
            "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "tests@example.invalid",
            "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "tests@example.invalid",
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        process.arguments =
            [
                "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false",
                "-c", "gc.auto=0", "-c", "maintenance.auto=false",
            ] + arguments
        let output = Pipe()
        let supplied = Pipe()
        process.standardInput = supplied
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        if let input { try supplied.fileHandleForWriting.write(contentsOf: input) }
        try supplied.fileHandleForWriting.close()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationReason == .exit, allow.contains(process.terminationStatus) else {
            throw Failure.command(operation, process.terminationStatus)
        }
        return data
    }

    func string(_ args: [String], input: Data? = nil) throws -> String {
        guard let result = String(data: try run(args, input: input), encoding: .utf8) else {
            throw Failure.malformed
        }
        return result.trimmingCharacters(in: .newlines)
    }

    func hash(_ bytes: Data) throws -> String {
        let value = try string(["hash-object", "--no-filters", "-w", "--stdin"], input: bytes)
        guard value == GitBlobHash.oid(bytes) else { throw Failure.malformed }
        return value
    }

    func head() throws -> String { try string(["rev-parse", "--verify", fixtureBranch]) }

    func move(before: String, after: String) throws {
        guard GitBlobHash.valid(before), GitBlobHash.valid(after) else { throw Failure.malformed }
        do { try run(["update-ref", fixtureBranch, after, before]) } catch { throw Failure.rejected }
    }

    func writeTree(base: String, updates: [(String, String?)]) throws -> String {
        guard GitBlobHash.valid(base) else { throw Failure.malformed }
        try run(["read-tree", base])
        var rows = Data()
        for (path, oid) in updates {
            if path != ".gitattributes" { try ContentPath.validate(path) }
            guard oid == nil || GitBlobHash.valid(oid ?? "") else { throw Failure.malformed }
            let line = (oid == nil ? "0 " : "100644 ") + (oid ?? String(repeating: "0", count: 40))
            rows.append(contentsOf: (line + "\t" + path + "\0").utf8)
        }
        try run(["update-index", "-z", "--index-info"], input: rows)
        return try string(["write-tree"])
    }

    func commit(tree: String, parent: String?, message: String) throws -> String {
        guard GitBlobHash.valid(tree), parent == nil || GitBlobHash.valid(parent ?? "") else {
            throw Failure.malformed
        }
        let arguments = ["commit-tree", tree] + (parent.map { ["-p", $0] } ?? []) + ["-m", message]
        return try string(arguments)
    }

    func files(_ tree: String, recursive: Bool) throws -> [[String: Any]] {
        guard GitBlobHash.valid(tree) else { throw Failure.malformed }
        let raw = try run(["ls-tree", "-z", "-l"] + (recursive ? ["-r", "-t"] : []) + [tree])
        return try raw.split(separator: 0).map { part in
            let fields = String(decoding: part, as: UTF8.self)
                .split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { throw Failure.malformed }
            let tokens = fields[0].split(separator: " ")
            guard tokens.count == 4 else { throw Failure.malformed }
            var item: [String: Any] = [
                "path": String(fields[1]), "mode": String(tokens[0]),
                "type": String(tokens[1]), "sha": String(tokens[2]),
            ]
            if let count = Int(tokens[3]) { item["size"] = count }
            return item
        }
    }

    func describe(_ oid: String, listed: Bool = false) throws -> [String: Any] {
        guard GitBlobHash.valid(oid) else { throw Failure.malformed }
        let parts = try string(["log", "-1", "--format=%T%x00%P%x00%B", oid])
            .components(separatedBy: "\0")
        guard parts.count == 3 else { throw Failure.malformed }
        let content: [String: Any] = [
            "tree": ["sha": parts[0]], "message": parts[2],
            "committer": ["date": "2026-12-27T13:00:00Z"],
        ]
        var data: [String: Any] = [
            "sha": oid, "parents": parts[1].split(separator: " ").map { ["sha": String($0)] },
        ]
        if listed { data["commit"] = content } else { data.merge(content) { _, new in new } }
        return data
    }

    func tree(of commit: String) throws -> String {
        guard GitBlobHash.valid(commit) else { throw Failure.malformed }
        return try string(["rev-parse", commit + "^{tree}"])
    }

    func append(_ path: String, bytes: Data) throws -> String {
        let parent = try head()
        let tree = try writeTree(base: self.tree(of: parent), updates: [(path, hash(bytes))])
        let next = try commit(tree: tree, parent: parent, message: "External change")
        try move(before: parent, after: next)
        return next
    }

    func read(_ path: String) throws -> Data {
        if path != ".gitattributes" { try ContentPath.validate(path) }
        return try run(["show", "HEAD:" + path])
    }
}
#endif
