import Foundation
import StudyCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads a complete, pinned source. It has no reference to the local library or its baseline.
public struct GitHubClient: Sendable {
    private let protocolClasses: [URLProtocol.Type]?

    public init() { protocolClasses = nil }

    /// Inject URLProtocol only for offline transport tests. Never accept user-defined API hosts.
    init(protocolClasses: [URLProtocol.Type]) { self.protocolClasses = protocolClasses }

    public func download(_ source: GitHubSource, token: String?) async throws -> GitHubSnapshot {
        try Task.checkCancellation()
        if let token { try GitHubSource.validate(token: token) }
        let transport = GitHubTransport(protocolClasses: protocolClasses)
        let request = Download(source: source, token: token, transport: transport)
        return try await request.run()
    }
}

private struct Download {
    let source: GitHubSource
    let token: String?
    let transport: GitHubTransport

    private struct Commit: Decodable {
        struct Metadata: Decodable {
            struct Tree: Decodable { let sha: String }
            let tree: Tree
        }
        let sha: String
        let commit: Metadata
    }

    private struct Tree: Decodable {
        let sha: String
        let truncated: Bool
        let tree: [Entry]
    }

    private struct Entry: Decodable {
        let path: String
        let mode: String
        let type: String
        let sha: String
        let size: Int?

        var directory: Bool { mode == "040000" && type == "tree" }
        var regular: Bool { mode == "100644" && type == "blob" }
    }

    private static func validSHA(_ sha: String) -> Bool {
        sha.utf8.count == 40 && sha.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func run() async throws -> GitHubSnapshot {
        // Resolve the ref only once. A later branch update cannot mix versions of the library.
        let head: [Commit] = try await json(
            "commits?sha=\(GitHubSource.escaped(source.ref))&per_page=1",
            limit: 1 << 20)
        guard head.count == 1, let commit = head.first,
            Self.validSHA(commit.sha), Self.validSHA(commit.commit.tree.sha),
            !Self.validSHA(source.ref.lowercased()) || source.ref.lowercased() == commit.sha
        else { throw GitHubError.malformed }

        // Walk to the configured subdirectory before asking GitHub for a recursive listing.
        // Other parts of an application repository may be huge and are never downloaded.
        var directory = commit.commit.tree.sha
        for component in source.path.split(separator: "/") {
            let entries = try await tree(directory, recursive: false)
            let target = ContentPath.key(String(component))
            let matches = entries.filter { ContentPath.key($0.path) == target }
            guard matches.count == 1, let child = matches.first, child.path.utf8.elementsEqual(component.utf8),
                child.directory, Self.validSHA(child.sha)
            else { throw GitHubError.path }
            directory = child.sha
        }
        let entries = try await completeListing(directory)
        let files = try Self.manifest(entries)
        var byHash = [String: Data]()
        var result = [String: Data]()
        var unique = [String: (String, Int)]()
        for (entry, size) in files {
            if let known = unique[entry.sha], known.1 != size {
                throw ContentError(entry.path, GitHubError.damaged.localizedDescription)
            }
            unique[entry.sha] = (entry.path, size)
        }
        try await withThrowingTaskGroup(of: (String, Data).self) { group in
            var iterator = unique.makeIterator()
            func submit() {
                guard let (oid, (path, size)) = iterator.next() else { return }
                group.addTask {
                    do {
                        let data = try await get("git/blobs/\(oid)", raw: true, limit: size, oid: oid)
                        guard data.count == size, GitBlobHash.oid(data) == oid,
                            !data.starts(with: "version https://git-lfs.github.com/spec/v1".utf8)
                        else { throw GitHubError.damaged }
                        return (oid, data)
                    } catch let error as GitHubError {
                        throw ContentError(path, error.localizedDescription)
                    }
                }
            }
            for _ in 0..<4 { submit() }
            while let (oid, data) = try await group.next() {
                byHash[oid] = data
                submit()
            }
        }
        for (entry, _) in files { result[entry.path] = byHash[entry.sha] }
        try ContentPath.validateFiles(result)
        try Task.checkCancellation()
        return GitHubSnapshot(files: result, revision: commit.sha)
    }

    /// A truncated GitHub listing is not a deletion proposal. Drop every
    /// partial row and descend through verified, non-recursive tree pages.
    /// Common subtree OIDs are requested once, but each separate parent path
    /// still counts against the complete snapshot budget.
    private func completeListing(_ directory: String) async throws -> [Entry] {
        struct Work {
            let oid: String
            let prefix: String
            let parents: Set<String>
        }
        var pending = [Work(oid: directory, prefix: "", parents: [])]
        var cache = [String: (entries: [Entry], recursive: Bool)]()
        var output = [Entry]()
        var pathBytes = 0
        var inspected = 0
        while let work = pending.popLast() {
            try Task.checkCancellation()
            guard !work.parents.contains(work.oid), work.parents.count < 12, Self.validSHA(work.oid) else {
                throw GitHubError.unsafeEntry
            }
            let listing: (entries: [Entry], recursive: Bool)
            if let known = cache[work.oid] {
                listing = known
            } else {
                do { listing = (try await tree(work.oid, recursive: true), true) } catch let error as GitHubError
                    where error == .truncated || error == .tooLarge
                {
                    listing = (try await tree(work.oid, recursive: false), false)
                }
                cache[work.oid] = listing
            }
            var names = Set<String>()
            for entry in listing.entries {
                try Task.checkCancellation()
                inspected += 1
                let path = work.prefix + entry.path
                pathBytes += path.utf8.count
                guard inspected <= ContentPath.maxFiles * 2, pathBytes <= 64 << 20 else {
                    throw GitHubError.tooLarge
                }
                if !listing.recursive {
                    guard !entry.path.contains("/"), !entry.path.isEmpty, entry.path != ".", entry.path != "..",
                        entry.regular || entry.directory, Self.validSHA(entry.sha),
                        names.insert(ContentPath.key(entry.path)).inserted
                    else { throw GitHubError.unsafeEntry }
                    if ContentPath.ignored(entry.path) { continue }
                    try ContentPath.validate(path)
                    if entry.directory {
                        guard pending.count < ContentPath.maxFiles else { throw GitHubError.tooLarge }
                        pending.append(
                            .init(oid: entry.sha, prefix: path + "/", parents: work.parents.union([work.oid])))
                    }
                }
                output.append(
                    .init(path: path, mode: entry.mode, type: entry.type, sha: entry.sha, size: entry.size))
            }
        }
        return output
    }

    private func tree(_ sha: String, recursive: Bool) async throws -> [Entry] {
        let response: Tree = try await json("git/trees/\(sha)" + (recursive ? "?recursive=1" : ""), limit: 48 << 20)
        guard response.sha == sha else { throw GitHubError.malformed }
        guard !response.truncated else { throw GitHubError.truncated }
        guard response.tree.count <= ContentPath.maxFiles * 2 else { throw GitHubError.tooLarge }
        return response.tree
    }

    /// Validate the entire listing before requesting a single blob. A missing ancestor must
    /// never turn a partial listing into a seemingly valid proposal to delete local material.
    private static func manifest(_ entries: [Entry]) throws -> [(Entry, Int)] {
        var seen = Set<String>()
        var directories = Set<Data>()
        var parents = Set<Data>()
        var files = [(Entry, Int)]()
        var total = 0

        for entry in entries {
            try Task.checkCancellation()
            let path = entry.path
            guard path.utf8.count <= 960, !path.contains("\u{FFFD}"),
                entry.directory || entry.regular, validSHA(entry.sha)
            else { throw GitHubError.unsafeEntry }
            let parts = path.components(separatedBy: "/")
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw GitHubError.unsafeEntry
            }
            if parts.contains(where: ContentPath.ignored) { continue }
            try ContentPath.validate(path)
            guard seen.insert(ContentPath.key(path)).inserted else {
                throw ContentError(path, GitHubError.unsafeEntry.localizedDescription)
            }
            if parts.count > 1 { parents.insert(Data(parts.dropLast().joined(separator: "/").utf8)) }
            if entry.directory {
                directories.insert(Data(path.utf8))
                continue
            }

            let ext = (path as NSString).pathExtension.lowercased()
            let maxFile =
                ["md", "txt", "json"].contains(ext) ? ContentPath.maxText : min(64 << 20, ContentPath.maxFile)
            guard let size = entry.size, size > 0 else { throw ContentError(path, "GitHub 文件为空或缺少长度。请检查原件。") }
            guard size <= maxFile, size <= ContentPath.maxTotal - total,
                files.count < ContentPath.maxFiles
            else {
                throw ContentError(path, GitHubError.tooLarge.localizedDescription)
            }
            total += size
            files.append((entry, size))
        }
        guard parents.isSubset(of: directories) else { throw GitHubError.malformed }
        guard !files.isEmpty else { throw GitHubError.empty }
        return files
    }

    private func json<T: Decodable>(_ endpoint: String, limit: Int) async throws -> T {
        let data = try await get(endpoint, raw: false, limit: limit)
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw GitHubError.malformed }
    }

    private func get(_ endpoint: String, raw: Bool, limit: Int, oid: String? = nil) async throws -> Data {
        // Do not trust the URLs embedded in GitHub responses. All request routes are built here.
        guard let url = URL(string: "https://api.github.com/repos/\(source.repository)/\(endpoint)"),
            url.scheme == "https", url.host == "api.github.com"
        else { throw GitHubError.repository }
        var request = URLRequest(url: url)
        request.setValue(ReviewPlanVersion.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(
            raw ? "application/vnd.github.raw+json" : "application/vnd.github+json",
            forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return try await transport.get(request, limit: limit, blob: oid)
    }

}
