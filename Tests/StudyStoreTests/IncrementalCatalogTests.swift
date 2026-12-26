import Foundation
import StudyCore
import XCTest

@testable import StudyStore

/// Compares the cached path with an independently reconstructed catalog,
/// including the positions used when editing the *next* block.
final class IncrementalCatalogTests: LibraryCase {
    private let path = "雅思/日常生活/日常作息/词汇.md"

    private func independentlyCheck(_ observed: Snapshot) async throws {
        let fresh = try await Library(root: root, home: home).scan(rebuild: true)
        XCTAssertEqual(observed.catalog.courses, fresh.catalog.courses)
        XCTAssertEqual(observed.catalog.units, fresh.catalog.units)
        XCTAssertEqual(observed.catalog.lessons, fresh.catalog.lessons)
        XCTAssertEqual(observed.catalog.identities, fresh.catalog.identities)
        XCTAssertEqual(observed.catalog.filesByIdentity, fresh.catalog.filesByIdentity)
        XCTAssertEqual(observed.catalog.roles, fresh.catalog.roles)
        XCTAssertEqual(observed.catalog.declaredTimes, fresh.catalog.declaredTimes)
        XCTAssertEqual(observed.catalog.timeWarnings, fresh.catalog.timeWarnings)
        XCTAssertEqual(observed.fileTimes, fresh.fileTimes)
        XCTAssertEqual(observed.loose, fresh.loose)
        XCTAssertEqual(observed.assetRevisions, fresh.assetRevisions)
        XCTAssertEqual(observed.warnings, fresh.warnings)
        for query in ["TRAM", "变化", "更新", "café", "修订稿", "例题", "答案", #"\sqrt"#, "rush hour"] {
            XCTAssertEqual(observed.index.search(query), fresh.index.search(query))
            XCTAssertEqual(observed.index.firstMatchingBlocks(query), fresh.index.firstMatchingBlocks(query))
        }
    }

    func testBodyDeltaAndUnchangedScanPreserveRangesAndOriginalSnapshot() async throws {
        let first = try await seed()
        let unchanged = try await library.scan()
        XCTAssertEqual(first.generation, unchanged.generation)
        XCTAssertEqual(unchanged.catalog.parsedCount, 0)
        XCTAssertEqual(unchanged.index.updatedCount, 0)
        let file = root.appendingPathComponent(path)
        let initial = try String(contentsOf: file, encoding: .utf8)
        let revised = initial.replacingOccurrences(of: "I commute by tram.", with: "正文变化 🌿\n\nCafe\u{301}。")
        try revised.write(to: file, atomically: true, encoding: .utf8)
        let next = try await library.scan()
        XCTAssertEqual(next.catalog.parsedCount, 1)
        XCTAssertEqual(next.index.updatedCount, 1)
        XCTAssertNotEqual(next.generation, first.generation)
        XCTAssertEqual(first.index.search("tram").count, 1)
        XCTAssertEqual(first.index.search("变化").count, 0)
        XCTAssertEqual(next.index.search("tram").count, 0)
        XCTAssertEqual(next.index.search("变化").count, 1)
        try await independentlyCheck(next)
        let hit = try XCTUnwrap(next.index.search("rush hour").first)
        let module = try XCTUnwrap(next.catalog.lessons.flatMap(\.modules).first { $0.id == hit.moduleID })
        let last = try XCTUnwrap(module.blocks.last)
        let edited = try await library.edit(module: module.id, block: last.id, expected: last.text, text: "更新第二段")
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(saved, revised.replacingOccurrences(of: last.text, with: "更新第二段"))
        try await independentlyCheck(edited)
    }

    func testChangesToMetadataOrderReferencesAndFilesFallBackToValidation() async throws {
        let old = try await seed()
        let module = try XCTUnwrap(old.catalog.lessons.flatMap(\.modules).first { $0.path == path })
        let file = root.appendingPathComponent(path)
        let revised = module.source.replacingOccurrences(of: "词汇", with: "修订稿")
            .replacingOccurrences(of: "2026-05-04T13:06:00Z", with: "2025-03-02T13:00:00Z")
        try revised.write(to: file, atomically: true, encoding: .utf8)
        let metadata = try await library.scan()
        XCTAssertNotEqual(metadata.fileTimes[path], old.fileTimes[path])
        XCTAssertEqual(metadata.index.search("tram").first?.title, "修订稿")
        try await independentlyCheck(metadata)
        let new = try Markdown.make(
            header: module.header, blocks: module.blocks.reversed().map { ($0.id, $0.text) } + [(UUID(), "更新")])
        try new.write(to: file, atomically: true, encoding: .utf8)
        let swapped = try await library.scan()
        try await independentlyCheck(swapped)
        let duplicate = try XCTUnwrap(
            swapped.catalog.lessons.flatMap(\.modules).first { $0.id != module.id }?.blocks.first)
        let collision = try Markdown.make(header: module.header, blocks: [(duplicate.id, "重复")])
        for data in [
            Data((new + "\n[缺失](附件/not-here.pdf)").utf8), Data(collision.utf8),
            Data(new.utf8) + Data([0xff, 0x01]),
            Data((new + "\u{0}").utf8),
        ] {
            try data.write(to: file, options: .atomic)
            await expectFailure { _ = try await self.library.scan() }
        }
        try Data(new.utf8).write(to: file, options: .atomic)
        let recovered = try await library.scan()
        try await independentlyCheck(recovered)
        let moved = root.appendingPathComponent("雅思/日常生活/日常作息/移动后.md")
        try FileManager.default.moveItem(at: file, to: moved)
        let renamed = try await library.scan()
        XCTAssertNil(renamed.fileTimes[path])
        try await independentlyCheck(renamed)
    }

    func testAnUnmarkedOriginalNeverInheritsIdentityFromTheOldPath() async throws {
        let old = try await seed()
        let id = try XCTUnwrap(old.index.search("tram").first?.blockID)
        var entry = ProgressEntry()
        entry.note = "previous personal note"
        _ = try await library.record(id, expected: ProgressEntry(), value: entry)
        let url = root.appendingPathComponent(path)
        let bytes = Data([0xff, 0x01])
        try bytes.write(to: url, options: .atomic)
        let current = try await library.scan()
        XCTAssertTrue(current.loose.contains(path))
        XCTAssertNil(current.catalog.identities[id])
        XCTAssertTrue(current.index.search("tram").isEmpty)
        XCTAssertFalse(try XCTUnwrap(current.fileTimes[path]).canOverride)
        XCTAssertEqual(current.personal.entry(id), entry)
        XCTAssertTrue(current.warnings.contains { $0.contains(path) && $0.contains("UUID") })
        try await independentlyCheck(current)
        let backup = sandbox.appendingPathComponent("backup")
        try await library.export(to: backup, includePersonal: true)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("loose/" + path)), bytes)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testLooseBytesAreInvalidatedEvenAtTheSameModificationTime() async throws {
        let raw = "笔记.txt"
        let file = root.appendingPathComponent(raw)
        let stamp = FileMoment(date: Date(timeIntervalSince1970: 1_600_000_000))
        let first = Data("ABC".utf8)
        let revised = Data("DEF".utf8)
        try first.write(to: file)
        try stamp.install(on: file)
        let old = try FileTree.list(root)
        let cached = try FileTree.list(root, previous: old)
        XCTAssertEqual(cached.loose[raw], first)
        XCTAssertTrue(cached.files.isEmpty)
        let before = try await library.scan()
        XCTAssertEqual(before.loose, [raw])
        try revised.write(to: file, options: .atomic)
        try stamp.install(on: file)
        let next = try FileTree.list(root, previous: cached)
        XCTAssertEqual(next.loose[raw], revised)
        XCTAssertNotEqual(next.stamps[raw], cached.stamps[raw])
        let observed = try await library.scan()
        XCTAssertNotEqual(observed.generation, before.generation)
        try await independentlyCheck(observed)
        try FileManager.default.removeItem(at: file)
        let external = sandbox.appendingPathComponent("unselected.txt")
        try first.write(to: external)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: external)
        await expectFailure { _ = try await self.library.scan() }
        XCTAssertEqual(try Data(contentsOf: external), first)
    }

    func testFirstReaderRefreshesItsTimelineWhenAnotherWindowUpdatesOnlyPrivateData() async throws {
        let initial = try await seed()
        let other = Library(root: root, home: home)
        let old = try await other.scan()
        _ = try await other.setEventTime(
            path: path, expected: XCTUnwrap(old.fileTimes[path]), to: Date(timeIntervalSince1970: 0))
        let changed = try await library.scan()
        XCTAssertNotEqual(changed.generation, initial.generation)
        XCTAssertEqual(changed.fileTimes[path]?.source, .personal)
        XCTAssertEqual(changed.catalog.parsedCount, 0)
        XCTAssertEqual(changed.index.updatedCount, 0)
        try await independentlyCheck(changed)
        let untouched = try await library.scan()
        XCTAssertEqual(changed.generation, untouched.generation)
        XCTAssertEqual(changed.fileTimes, untouched.fileTimes)
        let rebuilt = try await library.scan(rebuild: true)
        XCTAssertGreaterThan(rebuilt.catalog.parsedCount, 0)
        XCTAssertGreaterThan(rebuilt.index.updatedCount, 0)
    }
}
