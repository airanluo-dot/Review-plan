import Foundation
import StudyCore
import XCTest

@testable import StudyStore

class LibraryCase: XCTestCase {
    var sandbox: URL!
    var root: URL!
    var home: URL!
    var library: Library!
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    var v1: URL { repo.appendingPathComponent("Examples/Starter") }
    var v2: URL { repo.appendingPathComponent("Examples/v2") }

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = sandbox.appendingPathComponent("library")
        home = sandbox.appendingPathComponent("private")
        try FileTree.ensure(root)
        library = Library(root: root, home: home)
    }
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: sandbox)
    }
    @discardableResult
    func seed() async throws -> Snapshot {
        try await library.apply(library.check(folder: v1))
    }

    func expectFailure(_ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line)
        async
    {
        do { try await operation(); XCTFail("Expected error", file: file, line: line) } catch {}
    }
}

extension Library {
    func interrupt(after: Int?) { journal.failAfter = after }
}

final class LibraryTests: LibraryCase {
    func testStudyReopenUpdateAndRepeat() async throws {
        let initial = try await seed()
        let word = try XCTUnwrap(initial.index.search("通勤").first)
        let lesson = try XCTUnwrap(initial.index.search("复数根").first)
        var entry = ProgressEntry()
        entry.favorite = true
        entry.note = "记得把重音放在第二音节"
        entry.mastery = .mastered
        _ = try await library.record(word.id, expected: ProgressEntry(), value: entry)
        let position = ReadingPosition(
            lesson: word.lessonID, module: word.moduleID, block: word.blockID, anchor: word.blockID, fraction: 0.48)
        _ = try await library.remember(position)
        let reopened = Library(root: root, home: home)
        let snapshot = try await reopened.scan()
        XCTAssertEqual(snapshot.personal.last, position)
        let again = try await reopened.check(folder: v1)
        XCTAssertTrue(again.isCurrent)
        let unchanged = try await reopened.apply(again)
        XCTAssertNil(unchanged.point)
        let plan = try await reopened.check(folder: v2)
        XCTAssertTrue(plan.conflicts.isEmpty)
        XCTAssertTrue(plan.items.contains { $0.kind == .move })
        let next = try await reopened.apply(plan)
        XCTAssertEqual(next.personal.entry(word.id), entry)
        XCTAssertEqual(next.index.search("通勤").first?.id, word.id)
        XCTAssertEqual(next.index.search("复数根").first?.lessonID, lesson.lessonID)
        let added = try XCTUnwrap(next.index.search("工作日").first)
        XCTAssertEqual(next.personal.entry(added.id), ProgressEntry())
        XCTAssertEqual(try FileTree.read(root), try FileTree.read(v2))
        let againV2 = try await reopened.check(folder: v2)
        XCTAssertTrue(againV2.isCurrent)
    }

    func testCrashRecovery() async throws {
        let original = try await seed()
        let prior = try FileTree.read(root)
        let plan = try await library.check(folder: v2)
        for index in [0, 1, 3, 6] {
            await library.interrupt(after: index)
            do { _ = try await library.apply(plan); XCTFail("No interruption") } catch TestInterruption.crash {}
            let newProcess = Library(root: root, home: home)
            let restored = try await newProcess.scan()
            XCTAssertEqual(restored.personal, original.personal)
            XCTAssertEqual(try FileTree.read(root), prior)
        }
        await library.interrupt(after: nil)
        _ = try await library.apply(plan)
        XCTAssertEqual(try FileTree.read(root), try FileTree.read(v2))
    }

    func testStaleEditsAndTwoSidedConflict() async throws {
        let first = try await seed()
        let word = try XCTUnwrap(first.index.search("通勤").first)
        let module = try XCTUnwrap(word.moduleID)
        let block = try XCTUnwrap(first.catalog.lessons.flatMap(\.blocks).first { $0.id == word.id })
        let stale = try await library.check(folder: v2)
        let other = Library(root: root, home: home)
        _ = try await other.edit(module: module, block: block.id, expected: block.text, text: "私人校订")
        await expectFailure { _ = try await self.library.apply(stale) }
        await expectFailure {
            _ = try await self.library.edit(module: module, block: block.id, expected: block.text, text: "覆盖")
        }
        let plan = try await library.check(folder: v2)
        let conflict = try XCTUnwrap(plan.conflicts.first)
        XCTAssertTrue(conflict.localText?.contains("私人校订") == true)
        await expectFailure { _ = try await self.library.apply(plan) }
        let next = try await library.apply(plan, choices: [conflict.id: .local])
        XCTAssertEqual(next.index.search("私人校订").first?.id, block.id)
        let point = try XCTUnwrap(next.point)
        let incoming = home.appendingPathComponent("history/\(point.id)/incoming/\(conflict.label)")
        XCTAssertTrue(try String(contentsOf: incoming, encoding: .utf8).contains("weekdays"))
        let repeatPlan = try await library.check(folder: v2)
        XCTAssertTrue(repeatPlan.isCurrent)
    }

    func testPrivateCASAndMigration() async throws {
        let id = UUID()
        var old = ProgressEntry()
        old.note = "原文"
        struct Legacy: Codable { let version: Int; let entries: [UUID: ProgressEntry] }
        let data = try JSONEncoder().encode(Legacy(version: 0, entries: [id: old]))
        try FileTree.ensure(home)
        try FileTree.write(data, path: "personal.json", root: home)
        let first = try await library.scan()
        XCTAssertEqual(first.personal.entry(id), old)
        var edit = old
        edit.note = "新"
        _ = try await library.record(id, expected: old, value: edit)
        XCTAssertEqual(try FileTree.value("legacy-v0.json", root: home), data)
        var other = old
        other.note = "冲突"
        await expectFailure { _ = try await self.library.record(id, expected: old, value: other) }
        var independent = old
        independent.favorite = true
        let final = try await library.record(id, expected: old, value: independent)
        XCTAssertEqual(final.entry(id).note, "新")
        XCTAssertTrue(final.entry(id).favorite)
        let future = Data(#"{"version":999}"#.utf8)
        try FileTree.write(future, path: "personal.json", root: home)
        await expectFailure { _ = try await self.library.scan() }
        XCTAssertEqual(try FileTree.value("personal.json", root: home), future)
    }

    func testPlainImportAndSymlinkRejection() async throws {
        let url = sandbox.appendingPathComponent("录音.md")
        let bytes = Data("未整理的转录".utf8)
        try bytes.write(to: url)
        let snap = try await library.apply(library.check(urls: [url]))
        XCTAssertTrue(snap.catalog.lessons.first?.isInbox == true)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let plan = try await library.check(urls: [url])
        XCTAssertTrue(plan.isCurrent)
        let alias = root.appendingPathComponent("跳转")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home)
        await expectFailure { _ = try await self.library.scan() }
        XCTAssertThrowsError(try FileTree.write(bytes, path: "跳转/x", root: root))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("x").path))
    }
}
