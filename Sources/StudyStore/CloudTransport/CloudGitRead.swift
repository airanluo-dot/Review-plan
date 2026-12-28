import Foundation

private struct GitID: Decodable { let sha: String }
private struct GitPerson: Decodable { let date: String? }

private struct GitMetadata: Decodable {
    let tree: GitID
    let message: String
    let committer: GitPerson?

    func value(oid: String, parents: [GitID]) throws -> CloudCommit {
        try GitHubCloud.requireOID(oid)
        try GitHubCloud.requireOID(tree.sha)
        guard parents.count <= 1_024, Set(parents.map(\.sha)).count == parents.count else {
            throw CloudTransportError.invalidResponse
        }
        for parent in parents { try GitHubCloud.requireOID(parent.sha) }
        return CloudCommit(
            oid: oid, tree: tree.sha, parents: parents.map(\.sha), message: message,
            date: GitHubCloud.isoDate(committer?.date))
    }
}

struct GitCommitRecord: Decodable {
    private let sha: String
    private let parents: [GitID]
    private let metadata: GitMetadata

    private enum CodingKeys: CodingKey { case sha, parents }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        sha = try fields.decode(String.self, forKey: .sha)
        parents = try fields.decode([GitID].self, forKey: .parents)
        metadata = try GitMetadata(from: decoder)
    }

    func commit() throws -> CloudCommit { try metadata.value(oid: sha, parents: parents) }
}

private struct ListedCommit: Decodable {
    let sha: String
    let parents: [GitID]
    let commit: GitMetadata
}

private struct GitTreePage: Decodable {
    struct Entry: Decodable {
        let path: String
        let mode: String
        let type: String
        let sha: String
        let size: Int64?
    }
    let sha: String
    let truncated: Bool
    let tree: [Entry]
}

/// Only complete, immutable subtrees are memoized. A large recursive listing
/// can then resume after a rate limit without replaying all completed requests.
actor CloudSubtrees {
    private struct Key: Hashable { let repo: Int64; let oid: String }
    private var complete = [Key: [CloudFile]]()
    private var count = 0
    private var cost = 0

    func get(_ repo: Int64, _ oid: String) -> [CloudFile]? { complete[Key(repo: repo, oid: oid)] }
    func put(_ repo: Int64, _ oid: String, files: [CloudFile]) {
        guard files.count <= 100_000 else { return }
        let key = Key(repo: repo, oid: oid)
        guard complete[key] == nil else { return }
        let bytes = files.reduce(0) { $0 + 160 + $1.path.utf8.count }
        guard bytes <= 48 << 20 else { return }
        if count + files.count > 160_000 || complete.count >= 40_000 || cost + bytes > 48 << 20 {
            complete.removeAll()
            count = 0
            cost = 0
        }
        complete[key] = files
        count += files.count
        cost += bytes
    }
}

private struct TreeListing {
    var entries = [CloudFile]()
    private var directories = Set<Data>()
    private var required = Set<Data>()
    private var paths = Set<Data>()
    private var pathBytes = 0

    mutating func read(_ page: GitTreePage, recursive: Bool) throws -> [(path: String, oid: String)] {
        var children = [(String, String)]()
        for item in page.tree {
            try Task.checkCancellation()
            let path = item.path
            guard path.utf8.count <= 4_096, !path.contains("\u{FFFD}"), !path.utf8.contains(0),
                paths.insert(Data(path.utf8)).inserted
            else { throw CloudTransportError.incompleteTree }
            pathBytes += path.utf8.count
            guard paths.count <= 250_000, pathBytes <= 64 << 20 else { throw CloudTransportError.capacity }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count <= 128, recursive || parts.count == 1,
                !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
            else { throw CloudTransportError.incompleteTree }
            if let slash = path.lastIndex(of: "/") { required.insert(Data(path[..<slash].utf8)) }
            try GitHubCloud.requireOID(item.sha)
            let size: Int64
            switch (item.type, item.mode) {
            case ("tree", "040000"):
                directories.insert(Data(path.utf8))
                if !recursive { children.append((path, item.sha)) }
                continue
            case ("blob", "100644"), ("blob", "100755"), ("blob", "120000"):
                guard let bytes = item.size, bytes >= 0 else { throw CloudTransportError.incompleteTree }
                size = bytes
            case ("commit", "160000"): size = 0
            default: throw CloudTransportError.incompleteTree
            }
            entries.append(CloudFile(path: path, oid: item.sha, mode: item.mode, size: size))
        }
        guard required.isSubset(of: directories) else { throw CloudTransportError.incompleteTree }
        return children
    }
}

extension GitHubCloud {
    /// Git ref, not a path-based contents request or a tag with the same name.
    func reference(
        _ repo: GitHubVaultRepository, branch: String, etag: String?
    ) async throws -> (head: CloudHead, node: String?)? {
        struct Reference: Decodable {
            struct Target: Decodable {
                let type: String
                let sha: String
            }
            let ref: String
            let node_id: String?
            let object: Target
        }
        let name = branch.components(separatedBy: "/").map(GitHubSource.escaped).joined(separator: "/")
        let response = try await api(
            "repos/\(repo.fullName)/git/ref/heads/\(name)", etag: etag,
            poll: etag != nil, expected: etag == nil ? [200] : [200, 304])
        if response.status == 304 { return nil }
        let result = try response.decode(Reference.self)
        guard result.ref.utf8.elementsEqual(("refs/heads/" + branch).utf8), result.object.type == "commit" else {
            throw CloudTransportError.invalidResponse
        }
        try Self.requireOID(result.object.sha)
        return (CloudHead(oid: result.object.sha, etag: response.headers["etag"]), result.node_id)
    }

    public func head(_ repo: GitHubVaultRepository, branch: String, etag: String?) async throws -> CloudHead? {
        let current = try await checked(repo, branch: branch)
        return try await reference(current, branch: branch, etag: etag)?.head
    }

    public func commit(_ repo: GitHubVaultRepository, oid: String) async throws -> CloudCommit {
        try Self.requireOID(oid)
        let current = try await checked(repo)
        let response = try await api("repos/\(current.fullName)/git/commits/\(oid)")
        let value = try response.decode(GitCommitRecord.self).commit()
        guard value.oid == oid else { throw CloudTransportError.invalidObject }
        return value
    }

    public func history(_ repo: GitHubVaultRepository, branch: String, page: Int) async throws -> [CloudCommit] {
        guard let pin = try await head(repo, branch: branch, etag: nil) else {
            throw CloudTransportError.historyUnknown
        }
        return try await pinnedHistory(repo, oid: pin.oid, page: page)
    }

    func pinnedHistory(_ repo: GitHubVaultRepository, oid: String, page: Int) async throws -> [CloudCommit] {
        try Self.requireOID(oid)
        guard (1...100_000).contains(page) else { throw CloudTransportError.capacity }
        let current = try await checked(repo)
        let response = try await api(
            "repos/\(current.fullName)/commits?sha=\(oid)&per_page=100&page=\(page)",
            sink: .bytes(16 << 20))
        let commits = try response.decode([ListedCommit].self)
        guard commits.count <= 100, Set(commits.map(\.sha)).count == commits.count,
            page != 1 || commits.first?.sha == oid
        else { throw CloudTransportError.historyUnknown }
        return try commits.map { try $0.commit.value(oid: $0.sha, parents: $0.parents) }
    }

    public func tree(_ repo: GitHubVaultRepository, oid: String) async throws -> [CloudFile] {
        try Self.requireOID(oid)
        let current = try await checked(repo)
        var work = [(prefix: "", oid: oid)]
        var files = [CloudFile]()
        var bytes = 0
        var requests = 0
        while let item = work.popLast() {
            try Task.checkCancellation()
            requests += 1
            guard requests <= 100_000, item.prefix.utf8.count <= 4_096,
                item.prefix.utf8.filter({ $0 == 47 }).count <= 128
            else { throw CloudTransportError.capacity }
            let subtree: [CloudFile]
            if let cached = await subtrees.get(current.id, item.oid) {
                subtree = cached
            } else {
                let page = try await treePage(current, oid: item.oid)
                var listing = TreeListing()
                let children = try listing.read(page.contents, recursive: page.recursive)
                if page.recursive {
                    await subtrees.put(current.id, item.oid, files: listing.entries)
                } else {
                    guard children.count + work.count <= 100_000 else { throw CloudTransportError.capacity }
                    for child in children.reversed() {
                        work.append((item.prefix + child.path + "/", child.oid))
                    }
                }
                subtree = listing.entries
            }
            for file in subtree {
                let path = item.prefix + file.path
                bytes += path.utf8.count
                guard path.utf8.count <= 4_096, bytes <= 64 << 20, files.count < 200_000 else {
                    throw CloudTransportError.capacity
                }
                files.append(CloudFile(path: path, oid: file.oid, mode: file.mode, size: file.size))
            }
        }
        return files
    }

    private func treePage(
        _ repo: GitHubVaultRepository, oid: String
    ) async throws -> (contents: GitTreePage, recursive: Bool) {
        let endpoint = "repos/\(repo.fullName)/git/trees/\(oid)"
        do {
            let response = try await api(endpoint + "?recursive=1", sink: .bytes(48 << 20))
            let page = try response.decode(GitTreePage.self)
            guard page.sha == oid else { throw CloudTransportError.incompleteTree }
            if !page.truncated { return (page, true) }
        } catch CloudTransportError.capacity {
            // Discard every partial item and retry without the recursive flag.
        }
        let response = try await api(endpoint, sink: .bytes(48 << 20))
        let page = try response.decode(GitTreePage.self)
        guard page.sha == oid, !page.truncated else { throw CloudTransportError.incompleteTree }
        return (page, false)
    }

    public func downloadBlob(_ repo: GitHubVaultRepository, oid: String, size: Int64, to: URL) async throws {
        try Self.requireOID(oid)
        guard (0...100 << 20).contains(size) else { throw CloudTransportError.capacity }
        let current = try await checked(repo)
        _ = try await api(
            "repos/\(current.fullName)/git/blobs/\(oid)", accept: "application/vnd.github.raw+json",
            sink: .object(destination: to, size: size, oid: oid, git: true))
    }

    /// Compare is used only as an ancestry proof. Its capped files array is
    /// never an input to the snapshot, the diff, or deletion detection.
    public func isAncestor(_ repo: GitHubVaultRepository, ancestor: String, descendant: String) async throws -> Bool
    {
        try Self.requireOID(ancestor)
        try Self.requireOID(descendant)
        let current = try await checked(repo)
        if ancestor == descendant { return true }
        struct Comparison: Decodable {
            let status: String
            let base_commit: GitID
            let merge_base_commit: GitID
            let ahead_by: Int
            let behind_by: Int
        }
        let response = try await api(
            "repos/\(current.fullName)/compare/\(ancestor)...\(descendant)?per_page=1&page=1",
            sink: .bytes(32 << 20))
        let relation = try response.decode(Comparison.self)
        try Self.requireOID(relation.merge_base_commit.sha)
        guard relation.base_commit.sha == ancestor else { throw CloudTransportError.historyUnknown }
        switch relation.status {
        case "ahead"
        where relation.ahead_by > 0 && relation.behind_by == 0
            && relation.merge_base_commit.sha == ancestor:
            return true
        case "behind" where relation.ahead_by == 0 && relation.behind_by > 0:
            return false
        case "diverged" where relation.ahead_by > 0 && relation.behind_by > 0:
            return false
        default: throw CloudTransportError.historyUnknown
        }
    }
}
