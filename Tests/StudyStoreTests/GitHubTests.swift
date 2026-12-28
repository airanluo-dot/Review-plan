import Foundation
import StudyCore
import XCTest

@testable import StudyStore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class GitHubTests: XCTestCase {
    private let client = GitHubClient(protocolClasses: [GitHubFixtures.self])

    func testSourceValidationCodingAndIsolation() throws {
        let source = try GitHubSource(repository: "Owner/Study-Plan_2.1", ref: "term/课程&x=1", path: "示例/内容")
        XCTAssertEqual(source.repository, "owner/study-plan_2.1")
        XCTAssertEqual(try JSONDecoder().decode(GitHubSource.self, from: JSONEncoder().encode(source)), source)
        XCTAssertFalse(source.key.contains("&x="))
        XCTAssertNotEqual(source.key, try GitHubSource(repository: source.repository, ref: source.ref).key)
        XCTAssertNotEqual(source.key, try GitHubSource(repository: source.repository, path: source.path).key)
        let first = try GitHubSource(repository: source.repository, ref: "café")
        let second = try GitHubSource(repository: source.repository, ref: "cafe\u{301}")
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first.key, second.key)
        for repo in ["/", "a", "a/b/c", "https://example.com/a", "a@b/c", "a/..", "a/b?x", "a/b.git", "a/%2F"] {
            XCTAssertThrowsError(try GitHubSource(repository: repo), repo)
        }
        for ref in ["", "../x", "/main", "main/", "x//y", "a..b", "main?query", "@{1}", "r\nx", "x.lock"] {
            XCTAssertThrowsError(try GitHubSource(repository: "a/b", ref: ref), ref)
        }
        for path in [".", "a/..", "/content", "c\\d", ".cache", "a/AGENTS.md", "a/%2E%2E"] {
            XCTAssertThrowsError(try GitHubSource(repository: "a/b", path: path), path)
        }
        let unsafe = Data(#"{"repository":"a/..","ref":"main","path":"content"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(GitHubSource.self, from: unsafe))
    }

    func testPinnedPublicAndPrivateSnapshots() async throws {
        let sources = [
            try GitHubSource(repository: "fixture/public"),
            try GitHubSource(repository: "fixture/private", ref: "week/第一课&second=1", path: "content/学习"),
            try GitHubSource(repository: "fixture/root", path: ""),
        ]
        for source in sources {
            let token = source.repository == "fixture/private" ? GitHubFixtures.token : nil
            let snapshot = try await client.download(source, token: token)
            XCTAssertEqual(snapshot.revision, GitHubFixtures.revision)
            XCTAssertEqual(snapshot.files, ["课程/a.md": Data("hello\n".utf8), "课程/b.md": Data("hello\n".utf8)])
        }
    }

    func testRedactedTransportFailures() async throws {
        let cases: [String: GitHubError] = [
            "401": .unauthorized, "403": .unauthorized, "404": .unavailable, "429": .rateLimited,
            "500": .http(500), "redirect": .redirect, "rate": .rateLimited, "retry": .rateLimited,
            "offline": .offline, "error": .network, "invalid": .malformed, "badsha": .malformed,
            "empty": .malformed, "long": .tooLarge,
        ]
        for (test, expected) in cases {
            try await expectFailure(test, expected: expected)
        }
        for token in ["", "invalid\nheader", "abc def", String(repeating: "r", count: 1025)] {
            let source = try GitHubSource(repository: "fixture/public")
            do {
                _ = try await client.download(source, token: token)
                XCTFail("Malformed token accepted")
            } catch {
                XCTAssertEqual(error as? GitHubError, .token)
            }
        }
    }

    func testRedirectDelegateDeniesEvenSameHost() throws {
        let receiver = GitHubTransport.Receiver()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let first = try XCTUnwrap(URL(string: "https://api.github.com/repos/fixture/example"))
        let response = try XCTUnwrap(
            HTTPURLResponse(url: first, statusCode: 301, httpVersion: nil, headerFields: nil))
        for host in ["api.github.com", "example.invalid"] {
            let redirect = try XCTUnwrap(URL(string: "https://\(host)/not-a-blob"))
            let finished = expectation(description: "Denied redirect")
            receiver.urlSession(
                session, task: session.dataTask(with: first), willPerformHTTPRedirection: response,
                newRequest: URLRequest(url: redirect)
            ) { request in
                XCTAssertNil(request)
                finished.fulfill()
            }
            wait(for: [finished], timeout: 1)
        }
    }

    func testInvalidOrIncompleteTreesNeverCreateSnapshots() async throws {
        for test in ["linkparent", "noparent", "ambiguous"] { try await expectFailure(test, expected: .path) }
        for test in ["mismatch", "missingdir", "filedir"] { try await expectFailure(test, expected: .malformed) }
        for test in ["symlink", "submodule", "unsafe", "absolute", "traversal", "executable"] {
            try await expectFailure(test, expected: .unsafeEntry)
        }
        try await expectFailure("truncated", expected: .truncated)
        try await expectFailure("onlyhidden", expected: .empty)
        for test in ["encoded", "collision", "normalized"] { try await expectFailure(test) }
    }

    func testTruncatedListingsRestartFromExactIndependentSubtrees() async throws {
        let result = try await client.download(GitHubSource(repository: "fixture/tree-fallback"), token: nil)
        XCTAssertEqual(result.files, ["甲/笔记.md": Data("hello\n".utf8), "乙/笔记.md": Data("hello\n".utf8)])
        XCTAssertNil(result.files["discard.md"])
        try await expectFailure("tree-cycle", expected: .unsafeEntry)
        try await expectFailure("tree-sibling", expected: .unsafeEntry)
    }

    func testReadOnlySnapshotBeyondOldFourThousandFileLimit() async throws {
        let snapshot = try await client.download(GitHubSource(repository: "fixture/many"), token: nil)
        XCTAssertEqual(snapshot.files.count, 4001)
        XCTAssertTrue(snapshot.files.values.allSatisfy { $0 == Data("hello\n".utf8) })
    }

    func testSizeDigestAndStreamingChecks() async throws {
        for test in [
            "oversized", "toolong", "overcount", "total", "zero", "overflow", "lfs", "mismatchsize",
            "corrupt", "partial", "stream",
        ] {
            try await expectFailure(test)
        }
    }

    func testCancellationWhileReceivingAndBeforeStart() async throws {
        let source = try GitHubSource(repository: "fixture/wait")
        let started = expectation(forNotification: GitHubFixtures.didBeginWaiting, object: nil)
        let client = client
        let task = Task { try await client.download(source, token: nil) }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A cancelled download produced a snapshot")
        } catch is CancellationError {}

        let early = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.download(source, token: nil)
        }
        do {
            _ = try await early.value
            XCTFail("A cancelled download issued a request")
        } catch is CancellationError {}
    }

    private func expectFailure(
        _ test: String, expected: GitHubError? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let source = try GitHubSource(repository: "fixture/" + test)
        do {
            _ = try await client.download(source, token: nil)
            XCTFail("Unexpectedly accepted " + test, file: file, line: line)
        } catch {
            XCTAssertFalse(error.localizedDescription.contains(GitHubFixtures.token), test, file: file, line: line)
            if let expected {
                XCTAssertEqual(error as? GitHubError, expected, test, file: file, line: line)
            } else {
                XCTAssertTrue(error is ContentError, "\(test): \(error)", file: file, line: line)
            }
        }
    }

    #if os(macOS)
    func testKeychainOnAnIsolatedSource() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["REVIEW_PLAN_KEYCHAIN_TESTS"] == "1",
            "Explicit opt-in required to exercise the macOS login keychain.")
        let repository = "fixture/" + UUID().uuidString
        let first = try GitHubSource(repository: repository)
        let other = try GitHubSource(repository: repository, ref: "second")
        defer { try? GitHubKeychain.save(nil, for: first) }
        XCTAssertNil(try GitHubKeychain.read(first))
        try GitHubKeychain.save(GitHubFixtures.token, for: first)
        XCTAssertEqual(try GitHubKeychain.read(first), GitHubFixtures.token)
        XCTAssertNil(try GitHubKeychain.read(other))
        try GitHubKeychain.save("replacement", for: first)
        XCTAssertEqual(try GitHubKeychain.read(first), "replacement")
        try GitHubKeychain.save(nil, for: first)
        try GitHubKeychain.save(nil, for: first)
        XCTAssertNil(try GitHubKeychain.read(first))
    }
    #endif
}

final class GitHubLibraryTests: LibraryCase {
    func testReviewAndCancelNeverMoveTheAppliedRevision() async throws {
        let source = try GitHubSource(repository: "fixture/course")
        let other = try GitHubSource(repository: source.repository, ref: "other")
        let first = GitHubFixtures.revision
        let second = String(repeating: "2", count: 40)
        let initial = try await library.check(files: FileTree.read(v1), source: source.key, revision: first)
        let loaded = try await library.apply(initial)
        let word = try XCTUnwrap(loaded.index.search("通勤").first)
        var saved = ProgressEntry()
        saved.note = "我自己的笔记"
        _ = try await library.record(word.id, expected: ProgressEntry(), value: saved)
        let next = try await library.check(files: FileTree.read(v2), source: source.key, revision: second)
        XCTAssertEqual(next.previousRevision, first)
        XCTAssertEqual(next.revision, second)
        XCTAssertTrue(next.items.contains { $0.kind == .move })
        let stillOld = try await Library(root: root, home: home).scan()
        XCTAssertEqual(stillOld.personal.revision(for: source.key), first)
        XCTAssertNil(stillOld.personal.revision(for: other.key))
        let applied = try await library.apply(next)
        XCTAssertEqual(applied.personal.revision(for: source.key), second)
        XCTAssertEqual(applied.personal.entry(word.id), saved)
        XCTAssertEqual(applied.index.search("通勤").first?.id, word.id)
    }

    func testPrivateSourceIsStagedThenAppliedWithoutWritingTheToken() async throws {
        let source = try GitHubSource(repository: "fixture/private", ref: "week/第一课&second=1", path: "content/学习")
        let client = GitHubClient(protocolClasses: [GitHubFixtures.self])
        let downloaded = try await client.download(source, token: GitHubFixtures.token)
        let plan = try await library.check(
            files: downloaded.files, source: source.key, revision: downloaded.revision)
        XCTAssertNil(plan.previousRevision)
        XCTAssertFalse(plan.items.isEmpty)
        let before = try await library.scan()
        XCTAssertTrue(before.catalog.lessons.isEmpty)
        XCTAssertNil(before.personal.revision(for: source.key))

        let applied = try await library.apply(plan)
        XCTAssertEqual(applied.personal.revision(for: source.key), downloaded.revision)
        XCTAssertEqual(applied.catalog.lessons.count, 2)
        let reopened = Library(root: root, home: home)
        let repeatCheck = try await reopened.check(
            files: downloaded.files, source: source.key,
            revision: downloaded.revision)
        XCTAssertTrue(repeatCheck.isCurrent)
        let unchanged = try await reopened.apply(repeatCheck)
        XCTAssertNil(unchanged.point)

        let files = try FileTree.read(root)
        let broken = try GitHubSource(repository: "fixture/truncated")
        await expectFailure { _ = try await client.download(broken, token: nil) }
        let after = try await reopened.scan()
        XCTAssertEqual(try FileTree.read(root), files)
        XCTAssertEqual(after.personal, applied.personal)
        let shared = sandbox.appendingPathComponent("share")
        let backup = sandbox.appendingPathComponent("backup")
        try await reopened.export(to: shared, includePersonal: false)
        try await reopened.export(to: backup, includePersonal: true)
        XCTAssertEqual(try FileTree.read(shared), files)
        let preview = try await reopened.previewRestore(from: backup)
        XCTAssertEqual(preview.restoredLessons, 2)
        try assertNoStoredToken(in: sandbox)
    }

    private func assertNoStoredToken(in directory: URL) throws {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        for case let url as URL in try XCTUnwrap(files) {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                XCTAssertNil(try Data(contentsOf: url).range(of: Data(GitHubFixtures.token.utf8)))
            }
        }
    }
}
