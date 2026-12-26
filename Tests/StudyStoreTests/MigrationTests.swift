import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class MigrationTests: LibraryCase {
    func testBackwardReadStagedMigrationCrashAndIdempotence() async throws {
        let raw = sandbox.appendingPathComponent("legacy")
        var files = try FileTree.read(v1)
        let path = "雅思/日常生活/日常作息/词汇.md"
        for key in files.keys where key.hasSuffix("/review.json") || key == path {
            let content = String(decoding: try XCTUnwrap(files[key]), as: UTF8.self)
            files[key] = Data(
                content.replacingOccurrences(of: #""version":1"#, with: #""version":0,"origin":{"page":12}"#).utf8)
        }
        try FileTree.ensure(raw)
        try FileTree.writeNew(files, to: raw)
        let legacy = try Catalog(files: files)
        let plan = try await library.check(folder: raw)
        await library.interrupt(after: 2)
        await expectFailure { _ = try await self.library.apply(plan) }
        let fresh = Library(root: root, home: home)
        let rolledBack = try await fresh.scan()
        XCTAssertTrue(rolledBack.catalog.courses.isEmpty)
        let updated = try await fresh.apply(plan)
        XCTAssertEqual(updated.catalog.identities, legacy.identities)
        XCTAssertEqual(try FileTree.read(raw), files)
        let converted = try FileTree.read(root)
        let old = String(decoding: try XCTUnwrap(files[path]), as: UTF8.self)
        let new = String(decoding: try XCTUnwrap(converted[path]), as: UTF8.self)
        XCTAssertTrue(new.contains(#""origin":{"page":12}"#))
        XCTAssertTrue(new.contains(#""version":1"#))
        XCTAssertEqual(old.drop(while: { !$0.isNewline }), new.drop(while: { !$0.isNewline }))
        let second = try await fresh.check(folder: raw)
        XCTAssertTrue(second.isCurrent)
    }

    func testFutureVersionReadableInPlaceButCannotBeDowngraded() async throws {
        var files = try FileTree.read(v1)
        let path = "雅思/review.json"
        let header = String(decoding: try XCTUnwrap(files[path]), as: UTF8.self)
        files[path] = Data(header.replacingOccurrences(of: #""version":1"#, with: #""version":999"#).utf8)
        try FileTree.writeNew(files, to: root)
        let scope = try await library.scan()
        XCTAssertTrue(scope.readOnly)
        XCTAssertNotNil(scope.index.search("通勤").first)
        await expectFailure { try await self.library.create(.course, title: "不能写入") }
        XCTAssertEqual(try FileTree.read(root), files)
    }
}
