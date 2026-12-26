import Foundation
import StudyCanvas
import StudyCore
import XCTest

@testable import StudyStore

final class RecoveryTests: LibraryCase {
    func testCopyMoveRenameUndoAndTrash() async throws {
        let first = try await seed()
        let lesson = try XCTUnwrap(first.catalog.lessons.first { $0.title == "复数根" })
        var entry = ProgressEntry()
        entry.mastery = .mastered
        _ = try await library.record(lesson.id, expected: .init(), value: entry)
        let copied = try await library.duplicate(lesson.id)
        let clone = try XCTUnwrap(copied.catalog.lessons.first { $0.title.contains("副本") })
        XCTAssertNotEqual(clone.id, lesson.id)
        XCTAssertTrue(Set(clone.blocks.map(\.id)).isDisjoint(with: lesson.blocks.map(\.id)))
        XCTAssertEqual(copied.personal.entry(clone.id), .init())
        let renamed = try await library.rename([lesson.id, clone.id], to: "复习")
        XCTAssertEqual(renamed.catalog.lessons.filter { $0.title.hasPrefix("复习 ") }.count, 2)
        let destination = try XCTUnwrap(first.catalog.units.first { $0.id != lesson.unit.id })
        let moved = try await library.move([lesson.id, clone.id], to: destination.id)
        XCTAssertEqual(moved.catalog.lessons.first { $0.id == lesson.id }?.unit.id, destination.id)
        let undone = try await library.undo(XCTUnwrap(moved.point))
        XCTAssertEqual(undone.catalog.lessons.first { $0.id == lesson.id }?.unit, lesson.unit)
        let trashed = try await library.trash([lesson.id])
        XCTAssertNil(trashed.catalog.identities[lesson.id])
        let restored = try await library.recoverTrash(XCTUnwrap(trashed.personal.trash.first?.id))
        XCTAssertEqual(restored.personal.entry(lesson.id), entry)
        XCTAssertEqual(
            restored.catalog.lessons.first { $0.id == lesson.id }?.blocks,
            renamed.catalog.lessons.first { $0.id == lesson.id }?.blocks)
    }

    func testFreshLibraryRestoreAndPrivacy() async throws {
        let initial = try await seed()
        let word = try XCTUnwrap(initial.index.search("通勤").first)
        let other = try XCTUnwrap(initial.catalog.lessons.first { $0.title == "二次方程" })
        let math = try XCTUnwrap(initial.catalog.lessons.first { $0.title == "复数根" })
        let problem = try XCTUnwrap(math.blocks.first)
        var entry = ProgressEntry()
        entry.note = "PRIVATE_个人记录"
        entry.mastery = .mastered
        entry.favorite = true
        _ = try await library.record(word.id, expected: .init(), value: entry)
        var board = CanvasLayout()
        board.include([CanvasItem(id: problem.id, title: math.title, text: problem.text)])
        board.move([problem.id], by: CGSize(width: 882, height: -23))
        _ = board.addNote("PRIVATE_私人推演", centeredAt: CGPoint(x: 300, y: 300))
        _ = try await library.saveBoard(math.id, expected: nil, value: JSONEncoder().encode(board))
        _ = try await library.remember(ReadingPosition(lesson: math.id, block: problem.id, canvas: true))
        let next = try await library.apply(library.check(folder: v2))
        XCTAssertNotNil(next.catalog.identities[problem.id])
        let trashed = try await library.trash([other.id])
        let share = sandbox.appendingPathComponent("Share")
        let backup = sandbox.appendingPathComponent("Private.reviewbackup")
        try await library.export(to: share, includePersonal: false)
        try await library.export(to: backup, includePersonal: true)
        let publicFiles = try FileTree.read(share)
        XCTAssertEqual(publicFiles, try FileTree.read(root))
        XCTAssertFalse(publicFiles.values.contains { $0.range(of: Data("PRIVATE_".utf8)) != nil })
        let clean = sandbox.appendingPathComponent("clean")
        try FileTree.ensure(clean)
        let fresh = Library(root: clean, home: sandbox.appendingPathComponent("new-private"))
        let plan = try await fresh.previewRestore(from: backup)
        XCTAssertEqual(plan.existingLessons, 0)
        XCTAssertEqual(plan.restoredLessons, 2)
        let restored = try await fresh.restore(plan)
        XCTAssertEqual(restored.personal, trashed.personal)
        XCTAssertEqual(try FileTree.read(clean), try FileTree.read(root))
        XCTAssertEqual(
            try JSONDecoder().decode(CanvasLayout.self, from: XCTUnwrap(restored.personal.boards[math.id])), board)
        let undone = try await fresh.undo(XCTUnwrap(restored.point))
        XCTAssertEqual(undone.personal, Personal())
        XCTAssertTrue(undone.catalog.lessons.isEmpty)
        let redone = try await fresh.undo(XCTUnwrap(undone.point))
        XCTAssertEqual(redone.personal, restored.personal)
        let recovered = try await fresh.recoverTrash(XCTUnwrap(redone.personal.trash.first?.id))
        XCTAssertEqual(recovered.catalog.lessons.count, 3)
        try Data("corrupt".utf8).write(to: backup.appendingPathComponent("private/personal.json"))
        await expectFailure { _ = try await fresh.previewRestore(from: backup) }
        XCTAssertEqual(try FileTree.read(clean), try FileTree.read(v2))
    }

    func testCreateAndExternalChanges() async throws {
        let course = UUID(), unit = UUID(), lesson = UUID(), module = UUID(), block = UUID()
        try await library.create(.course, title: "历史", id: course)
        try await library.create(.unit(course: course), title: "近代", id: unit)
        try await library.create(.lesson(unit: unit), title: "第一课", id: lesson)
        try await library.create(.module(lesson: lesson, kind: "review"), title: "复习", id: module)
        let new = try await library.create(.block(module: module), title: "时间轴", id: block)
        let path = try XCTUnwrap(new.catalog.identities[module])
        let file = root.appendingPathComponent(path)
        let source = try String(contentsOf: file, encoding: .utf8)
        try source.replacingOccurrences(of: "时间轴", with: "更新后").write(to: file, atomically: true, encoding: .utf8)
        let updated = try await library.scan()
        XCTAssertEqual(updated.catalog.parsedCount, 1)
        XCTAssertEqual(updated.index.search("更新后").first?.id, block)
        let link = sandbox.appendingPathComponent("转录.txt")
        try Data("来源".utf8).write(to: link)
        let attached = try await library.attach([link], lesson: lesson)
        XCTAssertEqual(attached.catalog.lessons.first?.attachments.count, 1)
        let renamed = try await library.rename([course], to: "历史课")
        XCTAssertEqual(renamed.catalog.lessons.first?.course.id, course)
        XCTAssertTrue(renamed.catalog.identities[block]?.hasPrefix("历史课/") == true)
    }
}

extension RecoveryTests {
    func testTwoWindowsPreserveBothBoardVersions() async throws {
        let snapshot = try await seed()
        let lesson = try XCTUnwrap(snapshot.catalog.lessons.first?.id)
        var board = CanvasLayout()
        _ = board.addNote("First window", centeredAt: .zero)
        let a = try JSONEncoder().encode(board)
        _ = try await library.saveBoard(lesson, expected: nil, value: a)
        _ = board.addNote("Second window", centeredAt: .zero)
        let b = try JSONEncoder().encode(board)
        let other = Library(root: root, home: home)
        let conflict = try await other.saveBoard(lesson, expected: nil, value: b)
        XCTAssertEqual(conflict.boards[lesson], a)
        let copy = try XCTUnwrap(conflict.boardCopies.first)
        XCTAssertEqual(copy.data, b)
        let exchanged = try await library.exchangeBoard(copy, expected: a)
        XCTAssertEqual(exchanged.boards[lesson], b)
        XCTAssertEqual(exchanged.boardCopies.first?.data, a)
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertEqual(reopened.personal, exchanged)
    }
}
