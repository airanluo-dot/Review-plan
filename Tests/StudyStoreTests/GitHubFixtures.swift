import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// All requests, including unexpected hosts, terminate inside this protocol.
final class GitHubFixtures: URLProtocol {
    static let didBeginWaiting = Notification.Name("GitHubFixtures.Waiting")
    static let token = "only-an-offline-fixture"
    static let revision = String(repeating: "a", count: 40)
    private let root = String(repeating: "b", count: 40)
    private let content = String(repeating: "c", count: 40)
    private let nested = String(repeating: "d", count: 40)
    private let folder = String(repeating: "e", count: 40)
    // git hash-object --stdin on "hello\n", and a synthetic Git LFS pointer header.
    private let hello = "ce013625030ba8dba906f756967f9e9ca394464a"
    private let pointer = "f8a898db217a5a85ed8b3d25b34c1df1d1094c46"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.scheme == "https", url.host == "api.github.com",
            url.pathComponents.count >= 5, url.pathComponents[1] == "repos",
            url.pathComponents[2] == "fixture", request.httpMethod == "GET",
            request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2026-03-10",
            !url.absoluteString.contains(Self.token)
        else { return failure() }
        let test = url.pathComponents[3]
        let expected = test == "private" ? "Bearer " + Self.token : nil
        guard request.value(forHTTPHeaderField: "Authorization") == expected else { return failure() }
        let path = url.pathComponents.dropFirst(4).joined(separator: "/")
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if path == "commits" {
            let expectedRef = test == "private" ? "week/第一课&second=1" : "main"
            guard
                fields == [
                    URLQueryItem(name: "sha", value: expectedRef), URLQueryItem(name: "per_page", value: "1"),
                ]
            else { return failure() }
            switch test {
            case "offline": return failure(.notConnectedToInternet)
            case "error": return failure(.cannotFindHost)
            case "wait":
                NotificationCenter.default.post(name: Self.didBeginWaiting, object: nil)
                return
            case "redirect":
                return response(code: 307, headers: ["Location": "https://example.invalid/"], Self.token)
            case "rate": return response(code: 403, headers: ["X-RateLimit-Remaining": "0"], Self.token)
            case "retry": return response(code: 403, headers: ["Retry-After": "30"], Self.token)
            case "long": return response(headers: ["Content-Length": "9500000"], Self.token)
            case "invalid": return response(Self.token)
            case "empty": return response("[]")
            case "badsha": return response(#"[{"sha":"../wrong","commit":{"tree":{"sha":"bad"}}}]"#)
            default: break
            }
            if let status = Int(test) { return response(code: status, Self.token) }
            return response(#"[{"sha":"\#(Self.revision)","commit":{"tree":{"sha":"\#(root)"}}}]"#)
        }

        let recursive = fields == [URLQueryItem(name: "recursive", value: "1")]
        if path == "git/trees/" + root, fields.isEmpty {
            if test == "linkparent" { return tree(root, [file("content", mode: "120000")]) }
            if test == "noparent" { return tree(root, []) }
            if test == "ambiguous" {
                return tree(root, [directory("content", content), directory("Content", nested)])
            }
            return tree(root, [directory("content", content), directory("src", folder)])
        }
        if path == "git/trees/" + content, fields.isEmpty {
            if test == "truncated" { return tree(content, [], truncated: true) }
            if test == "tree-fallback" {
                return tree(content, [directory("甲", nested), directory("乙", nested)])
            }
            if test == "tree-cycle" { return tree(content, [directory("递归", content)]) }
            if test == "tree-sibling" { return tree(content, [directory("../bad", nested)]) }
            return tree(content, [directory("学习", nested)])
        }
        if path == "git/trees/" + nested, recursive, test == "tree-fallback" {
            return tree(nested, [file("笔记.md")])
        }
        if recursive, [root, content, nested].contains(where: { path == "git/trees/" + $0 }) {
            var hash = String(path.suffix(40))
            let truncated = ["truncated", "tree-fallback", "tree-cycle", "tree-sibling"].contains(test)
            let entries: [String]
            switch test {
            case "private" where hash != nested, "root" where hash != root: return failure()
            case "tree-fallback", "tree-cycle", "tree-sibling": entries = [file("discard.md")]
            case "mismatch": hash = folder; entries = [file("a.md")]
            case "symlink": entries = [file("x", mode: "120000")]
            case "executable": entries = [file("x", mode: "100755")]
            case "submodule": entries = [#"{ "mode":"160000","type":"commit","path":"link","sha":"\#(folder)" }"#]
            case "unsafe": entries = [file("../escape.md")]
            case "absolute": entries = [file("/escape.md")]
            case "traversal": entries = [file(".cache/../escape.md")]
            case "encoded": entries = [file("%2e%2e.md")]
            case "missingdir": entries = [file("sub/a.md")]
            case "collision": entries = [file("A.md"), file("a.md")]
            case "normalized": entries = [file("café.md"), file("cafe\u{301}.md")]
            case "filedir": entries = [file("notes"), file("notes/a.md")]
            case "onlyhidden": entries = [file("AGENTS.md"), file(".local")]
            case "oversized": entries = [file("too-big.pdf", size: (64 << 20) + 1)]
            case "toolong": entries = [file("note.md", size: (8 << 20) + 1)]
            case "overcount": entries = (0...100_000).map { file("\($0).md") }
            case "many": entries = (0...4000).map { file("\($0).md") }
            case "total": entries = (0...16).map { file("\($0).pdf", size: 64 << 20) }
            case "zero": entries = [file("a.md", size: 0)]
            case "overflow": entries = [file("a.pdf", size: Int.max)]
            case "lfs": entries = [file("x.pdf", sha: pointer, size: 43)]
            case "mismatchsize": entries = [file("a.md"), file("b.md", size: 9)]
            default:
                entries = [
                    directory("课程", folder), file("课程/a.md"), file("课程/b.md"),
                    file("AGENTS.md", sha: folder), file("课程/README.md", sha: folder),
                    file(".local", sha: folder), directory(".backup", folder),
                    file(".backup/review.json", sha: folder),
                ]
            }
            return tree(hash, entries, truncated: truncated)
        }
        guard fields.isEmpty, request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json"
        else { return failure() }
        if path == "git/blobs/" + hello {
            if test == "corrupt" { return response("jello\n") }
            if test == "partial" { return response("hel") }
            if test == "stream" { return response("hello\n", extra: "another chunk") }
            return response("hello\n")
        }
        if path == "git/blobs/" + pointer {
            return response("version https://git-lfs.github.com/spec/v1\n")
        }
        failure()
    }

    private func file(_ path: String, mode: String = "100644", sha: String? = nil, size: Int = 6) -> String {
        #"{"path":"\#(path)","type":"blob","sha":"\#(sha ?? hello)","mode":"\#(mode)","size":\#(size),"url":"https://example.invalid/blob"}"#
    }

    private func directory(_ path: String, _ sha: String) -> String {
        #"{"path":"\#(path)","type":"tree","sha":"\#(sha)","mode":"040000","url":"https://example.invalid/tree"}"#
    }

    private func tree(_ sha: String, _ entries: [String], truncated: Bool = false) {
        response(#"{"sha":"\#(sha)","tree":[\#(entries.joined(separator: ","))],"truncated":\#(truncated)}"#)
    }

    private func failure(_ code: URLError.Code = .badURL) {
        client?.urlProtocol(
            self, didFailWithError: URLError(code, userInfo: [NSLocalizedDescriptionKey: Self.token]))
    }

    private func response(code: Int = 200, headers: [String: String] = [:], _ body: String, extra: String? = nil) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
            headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        if let extra { client?.urlProtocol(self, didLoad: Data(extra.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
