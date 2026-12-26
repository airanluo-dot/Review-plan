import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class NormalizedPathTests: LibraryCase {
    let nfc = "Caf\u{e9}"
    let nfd = "Cafe\u{301}"
    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testStampSetsIncludeRawPathSpelling() throws {
        let url = root.appendingPathComponent("sample.txt")
        try Data("sample".utf8).write(to: url)
        let stamp = try Stamp.inspect(url)
        var original = Tree()
        original.stamps[nfc] = stamp
        XCTAssertTrue(original.matchesStamps([nfc: stamp]))
        XCTAssertFalse(original.matchesStamps([nfd: stamp]))
    }

    #if os(Linux)
    // This filesystem supports spelling-only renames. Most APFS volumes
    // intentionally treat these two names as the same directory.
    func testParentNormalizationRenameLoose() async throws {
        let filename = "/notes.txt"
        let oldPath = nfc + filename
        let newPath = nfd + filename
        try FileTree.writeNew([oldPath: Data("loose".utf8)], to: root)
        let first = try await library.scan()
        let old = try Stamp.inspect(root.appendingPathComponent(oldPath))
        try FileManager.default.moveItem(at: root.appendingPathComponent(nfc), to: root.appendingPathComponent(nfd))
        let now = try Stamp.inspect(root.appendingPathComponent(newPath))
        XCTAssertEqual(old, now)
        let next = try await library.scan()
        let fresh = try await Library(root: root, home: home).scan(rebuild: true)
        XCTAssertNotEqual(first.generation, next.generation)
        XCTAssertEqual(next.loose.first.map(bytes), fresh.loose.first.map(bytes))
        XCTAssertEqual(next.fileTimes.keys.first.map(bytes), fresh.fileTimes.keys.first.map(bytes))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent(try XCTUnwrap(next.loose.first)).path))
    }

    func testParentNormalizationRenameManaged() async throws {
        let dir = nfc + "/U/L"
        let doc = dir + "/D.md"
        let asset = dir + "/附件/a.txt"
        let metadata = Header(title: nfc)
        let text = try Markdown.make(header: metadata, blocks: [(UUID(), "first")])
        try FileTree.writeNew(
            [
                nfc + "/review.json": Header().encoded(), nfc + "/U/review.json": Header().encoded(),
                dir + "/review.json": Header().encoded(), doc: Data(text.utf8), asset: Data("a".utf8),
            ], to: root)
        let first = try await library.scan()
        try FileManager.default.moveItem(at: root.appendingPathComponent(nfc), to: root.appendingPathComponent(nfd))
        let next = try await library.scan()
        let fresh = try await Library(root: root, home: home).scan(rebuild: true)
        XCTAssertNotEqual(first.generation, next.generation)
        XCTAssertEqual(
            next.catalog.lessons.first?.modules.first.map { bytes($0.path) },
            fresh.catalog.lessons.first?.modules.first.map { bytes($0.path) })
        XCTAssertEqual(
            next.catalog.identities[metadata.id].map(bytes), fresh.catalog.identities[metadata.id].map(bytes))
        XCTAssertEqual(next.fileTimes.keys.sorted().map(bytes), fresh.fileTimes.keys.sorted().map(bytes))
        XCTAssertEqual(next.assetRevisions.keys.sorted().map(bytes), fresh.assetRevisions.keys.sorted().map(bytes))
    }

    func testOldDateTokenAndStalePlansAfterDirectorySpellingChange() async throws {
        let dir = nfc + "/U/L", doc = dir + "/D.md"
        let text = try Markdown.make(header: Header(title: nfc), blocks: [(UUID(), "first")])
        var files = try [
            nfc + "/review.json": Header().encoded(), nfc + "/U/review.json": Header().encoded(),
            dir + "/review.json": Header().encoded(), doc: Data(text.utf8),
        ]
        let old = try await library.apply(library.check(files: files))
        let backup = sandbox.appendingPathComponent("Backup")
        try await library.export(to: backup, includePersonal: true)
        let preview = try await library.previewRestore(from: backup)
        let token = try XCTUnwrap(old.fileTimes[doc])
        files[doc] = Data((text + "\nupdated").utf8)
        let change = try await library.check(files: files)
        try FileManager.default.moveItem(at: root.appendingPathComponent(nfc), to: root.appendingPathComponent(nfd))
        let moved = try await library.scan()
        let actual = nfd + "/U/L/D.md"
        XCTAssertNotEqual(old.generation, moved.generation)
        await expectFailure { _ = try await self.library.restore(preview) }
        for path in [doc, actual] {
            await expectFailure {
                _ = try await self.library.setEventTime(
                    path: path, expected: token, to: Date(timeIntervalSince1970: 0))
            }
        }
        await expectFailure { _ = try await self.library.apply(change) }
        let fresh = try XCTUnwrap(moved.fileTimes[actual])
        let applied = try await library.setEventTime(
            path: actual, expected: fresh, to: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(applied.fileTimes[actual]?.source, .personal)
        XCTAssertTrue(applied.index.search("updated").isEmpty)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(actual)), Data(text.utf8))
    }

    #endif

    func testTitleCanonicalRename() async throws {
        let dir = "C/U/L"
        let doc = dir + "/D.md"
        let metadata = Header(title: nfc)
        let text = try Markdown.make(header: metadata, blocks: [(UUID(), "first")])
        try FileTree.writeNew(
            [
                "C/review.json": Header().encoded(), "C/U/review.json": Header().encoded(),
                dir + "/review.json": Header().encoded(), doc: Data(text.utf8),
            ], to: root)
        _ = try await library.scan()
        let freshText = text.replacingOccurrences(of: nfc, with: nfd)
        try Data(freshText.utf8).write(to: root.appendingPathComponent(doc), options: .atomic)
        let next = try await library.scan()
        let fresh = try await Library(root: root, home: home).scan(rebuild: true)
        XCTAssertEqual(
            next.index.search("first").first.map { bytes($0.title) },
            fresh.index.search("first").first.map { bytes($0.title) })
        XCTAssertEqual(
            next.index.search("Cafe").first.map { bytes($0.excerpt) },
            fresh.index.search("Cafe").first.map { bytes($0.excerpt) })
    }
}
