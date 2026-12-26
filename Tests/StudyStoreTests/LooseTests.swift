import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class LooseTests: LibraryCase {
    func testRelativeLinksAreRebasedOnlyInTheCopy() async throws {
        let notes = Data("## 中文笔记\n[转录](原稿.txt) [讲义](附件/原件.pdf)".utf8)
        let handout = try XCTUnwrap(FileTree.read(v1).first { $0.key.hasSuffix(".pdf") }?.value)
        let batch = ["笔记.md": notes, "原稿.txt": Data("原稿".utf8), "附件/原件.pdf": handout]
        let loaded = try await library.apply(library.check(files: batch))
        XCTAssertEqual(loaded.catalog.lessons.count, 1)
        let lesson = try XCTUnwrap(loaded.catalog.lessons.first)
        XCTAssertEqual(lesson.attachments.count, 3)
        XCTAssertTrue(lesson.blocks.first?.text.contains("附件/原稿.txt") == true)
        XCTAssertEqual(try FileTree.read(root)[lesson.path + "/附件/笔记.md"], notes)
        let again = try await library.check(files: batch)
        XCTAssertTrue(again.isCurrent)
    }

    func testCannotReadUnselectedNeighbor() async throws {
        let text = sandbox.appendingPathComponent("笔记.md")
        try Data("[讲义](private.txt)".utf8).write(to: text)
        try Data("PRIVATE".utf8).write(to: sandbox.appendingPathComponent("private.txt"))
        await expectFailure { _ = try await self.library.check(urls: [text]) }
        XCTAssertTrue(try FileTree.read(root).isEmpty)
    }

    func testDropOneStructuredModuleKeepsBlockIdentity() async throws {
        let file = v1.appendingPathComponent("雅思/日常生活/日常作息/词汇.md")
        let original = try Markdown.parse(String(contentsOf: file, encoding: .utf8), at: file.lastPathComponent)
        let loaded = try await library.apply(library.check(urls: [file]))
        let lesson = try XCTUnwrap(loaded.catalog.lessons.first)
        XCTAssertTrue(lesson.isInbox)
        XCTAssertEqual(lesson.blocks.map(\.id), original.blocks.map(\.id))
    }
}

extension LooseTests {
    func testPartialLessonAndUnitDropsDoNotDeletePreviousInboxItems() async throws {
        let source = try Catalog(files: FileTree.read(v1))
        let roots = try XCTUnwrap(source.lessons.first { $0.title == "复数根" })
        let english = try XCTUnwrap(source.lessons.first { $0.title == "日常作息" })
        let lesson = v1.appendingPathComponent(roots.path)
        let unit = v1.appendingPathComponent(english.unit.path)
        let initial = try await library.apply(library.check(urls: [lesson]))
        XCTAssertEqual(initial.catalog.lessons.map(\.id), [roots.id])
        XCTAssertEqual(initial.catalog.lessons.first?.attachments.count, 1)
        XCTAssertTrue(initial.catalog.lessons.first?.isInbox == true)
        let next = try await library.check(urls: [unit])
        XCTAssertFalse(next.items.contains { $0.kind == .deletion })
        let updated = try await library.apply(next)
        XCTAssertEqual(Set(updated.catalog.lessons.map(\.id)), [roots.id, english.id])
        XCTAssertEqual(updated.catalog.lessons.first { $0.id == english.id }?.unit.id, english.unit.id)
        let repeated = try await library.check(urls: [lesson])
        XCTAssertTrue(repeated.isCurrent)
    }
}

extension LooseTests {
    func testFirstImportShowsStudyUnitsButUpdatesKeepFileLevelDifferences() async throws {
        let plan = try await library.check(folder: v1)
        XCTAssertEqual(plan.initialLessons.count, 3)
        XCTAssertTrue(plan.initialLessons.contains { $0.title == "日常作息" && $0.destination == "雅思 › 日常生活" })
        _ = try await library.apply(plan)
        let update = try await library.check(folder: v2)
        XCTAssertTrue(update.initialLessons.isEmpty)
        XCTAssertFalse(update.items.isEmpty)
        let single = try await library.check(files: ["讲义.txt": Data("今日内容".utf8)])
        XCTAssertEqual(single.initialLessons.first?.title, "讲义")
        XCTAssertEqual(single.initialLessons.first?.destination, "待整理")
    }
}
