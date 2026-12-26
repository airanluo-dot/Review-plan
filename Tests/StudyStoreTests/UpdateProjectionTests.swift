import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class UpdateProjectionTests: LibraryCase {
    private func changed(_ path: String) throws -> Files {
        var files = try FileTree.read(v1)
        files[path] = try XCTUnwrap(files[path]) + Data("\n远端修订标记\n".utf8)
        return files
    }

    func testIncomingEditAfterLocalRename() async throws {
        let first = try await seed()
        let hit = try XCTUnwrap(first.index.search("通勤").first)
        let path = try XCTUnwrap(first.catalog.identities[hit.id])
        _ = try await library.rename([hit.lessonID], to: "新的名字")
        let plan = try await library.check(files: changed(path))
        let choices = Dictionary(uniqueKeysWithValues: plan.conflicts.map { ($0.id, Resolution.incoming) })
        let result = try await library.apply(plan, choices: choices)
        XCTAssertEqual(result.index.search("远端修订标记").first?.lessonID, hit.lessonID)
        XCTAssertTrue(result.catalog.identities[hit.id]?.contains("/新的名字/") == true)
    }

    func testIncomingEditAfterLocalTrashRestoresAttachments() async throws {
        let first = try await seed()
        let hit = try XCTUnwrap(first.index.search("通勤").first)
        let path = try XCTUnwrap(first.catalog.identities[hit.id])
        _ = try await library.trash([hit.lessonID])
        let plan = try await library.check(files: changed(path))
        XCTAssertTrue(plan.conflicts.contains { $0.newPath?.hasSuffix("/review.json") == true })
        let choices = Dictionary(uniqueKeysWithValues: plan.conflicts.map { ($0.id, Resolution.incoming) })
        let result = try await library.apply(plan, choices: choices)
        XCTAssertEqual(result.index.search("远端修订标记").first?.lessonID, hit.lessonID)
        XCTAssertEqual(try FileTree.read(root), try changed(path))
    }

    func testImportOneCourseFromFinder() async throws {
        let plan = try await library.check(urls: [v1.appendingPathComponent("雅思")])
        let result = try await library.apply(plan)
        XCTAssertEqual(result.catalog.courses.map(\.title), ["雅思"])
        XCTAssertNotNil(result.index.search("通勤").first)
    }
}
