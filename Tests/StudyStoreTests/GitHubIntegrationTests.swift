#if os(macOS)
import Foundation
import StudyCore
import StudyStore
import XCTest

/// Explicit CI-only read of this checkout's public fictional fixtures. The app never
/// reads environment credentials. The job owns a short-lived, contents-read token.
final class GitHubIntegrationTests: LibraryCase {
    func testPinnedRepositorySnapshot() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true",
            let repository = env["GITHUB_REPOSITORY"], let sha = env["GITHUB_SHA"],
            let token = env["REVIEW_PLAN_FIXTURE_READ"]
        else {
            throw XCTSkip("Only exercised on a read-only GitHub Actions runner.")
        }
        let source = try GitHubSource(repository: repository, ref: sha)
        let received = try await GitHubClient().download(source, token: token)
        XCTAssertEqual(received.revision, sha)
        let checkout = try FileTree.read(repo.appendingPathComponent("content"))
        XCTAssertTrue(received.files == checkout)
        let plan = try await library.check(files: received.files, source: source.key, revision: received.revision)
        XCTAssertTrue(try FileTree.read(root).isEmpty)
        _ = try await library.apply(plan)
        XCTAssertTrue(try FileTree.read(root) == checkout)
        let unchanged = try await library.check(
            files: received.files, source: source.key, revision: received.revision)
        XCTAssertTrue(unchanged.isCurrent)
    }
}
#endif
