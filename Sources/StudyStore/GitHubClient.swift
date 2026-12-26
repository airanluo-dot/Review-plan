import Foundation
import StudyCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#elseif os(Linux)
import COpenSSL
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
        let entries = try await tree(directory, recursive: true)
        let files = try Self.manifest(entries)
        var byHash = [String: Data]()
        var result = [String: Data]()
        for (entry, size) in files {
            try Task.checkCancellation()
            do {
                let data: Data
                if let cached = byHash[entry.sha] {
                    data = cached
                } else {
                    data = try await get("git/blobs/\(entry.sha)", raw: true, limit: size)
                    guard data.count == size, try Self.blobID(data) == entry.sha,
                        !data.starts(with: "version https://git-lfs.github.com/spec/v1".utf8)
                    else { throw GitHubError.damaged }
                    byHash[entry.sha] = data
                }
                guard data.count == size else { throw GitHubError.damaged }
                result[entry.path] = data
            } catch let error as GitHubError {
                throw ContentError(entry.path, error.localizedDescription)
            }
        }
        try ContentPath.validateFiles(result)
        try Task.checkCancellation()
        return GitHubSnapshot(files: result, revision: commit.sha)
    }

    private func tree(_ sha: String, recursive: Bool) async throws -> [Entry] {
        let response: Tree = try await json("git/trees/\(sha)" + (recursive ? "?recursive=1" : ""), limit: 8 << 20)
        guard response.sha == sha else { throw GitHubError.malformed }
        guard !response.truncated else { throw GitHubError.truncated }
        guard response.tree.count <= 20_000 else { throw GitHubError.tooLarge }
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
            guard size <= maxFile, size <= min(ContentPath.maxTotal, 256 << 20) - total,
                files.count < min(ContentPath.maxFiles, 4_000)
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

    private func get(_ endpoint: String, raw: Bool, limit: Int) async throws -> Data {
        // Do not trust the URLs embedded in GitHub responses. All request routes are built here.
        guard let url = URL(string: "https://api.github.com/repos/\(source.repository)/\(endpoint)"),
            url.scheme == "https", url.host == "api.github.com"
        else { throw GitHubError.repository }
        var request = URLRequest(url: url)
        request.setValue("ReviewPlan/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(
            raw ? "application/vnd.github.raw+json" : "application/vnd.github+json",
            forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return try await transport.get(request, limit: limit)
    }

    // SHA-1 here is Git's existing object identifier. Authenticity comes from HTTPS.
    private static func blobID(_ bytes: Data) throws -> String {
        let prefix = Data("blob \(bytes.count)\0".utf8)
        #if canImport(CryptoKit)
        var hash = Insecure.SHA1()
        hash.update(data: prefix)
        hash.update(data: bytes)
        let digest = hash.finalize()
        #elseif os(Linux)
        let object = prefix + bytes
        var digest = [UInt8](repeating: 0, count: Int(SHA_DIGEST_LENGTH))
        let valid = object.withUnsafeBytes { buffer in
            COpenSSL.SHA1(buffer.bindMemory(to: UInt8.self).baseAddress, object.count, &digest) != nil
        }
        guard valid else { throw GitHubError.damaged }
        #endif
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
