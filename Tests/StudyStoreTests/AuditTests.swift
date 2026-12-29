import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class AuditTests: LibraryCase {
    func testRulesAttachmentCannotBreakNextScan() async throws {
        let initial = try await seed()
        let lesson = try XCTUnwrap(initial.catalog.lessons.first)
        let path = sandbox.appendingPathComponent("AGENTS.md")
        try Data("rules, not study content".utf8).write(to: path)
        let prior = try FileTree.read(root)
        await expectFailure { _ = try await self.library.attach([path], lesson: lesson.id) }
        let reopened = Library(root: root, home: home)
        _ = try await reopened.scan()
        XCTAssertEqual(Set(try FileTree.read(root).keys), Set(prior.keys))
    }

    func testSingleRulesFileIsNotALesson() async throws {
        let input = sandbox.appendingPathComponent("AGENTS.md")
        try Data("RULE_MARKER".utf8).write(to: input)
        do {
            let plan = try await library.check(urls: [input])
            let result = try await library.apply(plan)
            XCTAssertEqual(result.index.search("RULE_MARKER").count, 0)
        } catch { return }
    }

    func testLocalProgressMustNotMoveBetweenKinds() async throws {
        let initial = try await seed()
        let word = try XCTUnwrap(initial.index.search("通勤").first)
        var note = ProgressEntry()
        note.note = "private"
        _ = try await library.record(word.id, expected: .init(), value: note)
        var incoming = try FileTree.read(v1)
        let module = try XCTUnwrap(initial.catalog.identities[word.id])
        let source = String(decoding: try XCTUnwrap(incoming[module]), as: UTF8.self)
        incoming[module] = Data(
            source.replacingOccurrences(of: word.id.uuidString.lowercased(), with: UUID().uuidString).utf8)
        let extra = "数学/复数/另一个课次/review.json"
        incoming[extra] = try Header(id: word.id).encoded()
        do {
            let plan = try await library.check(files: incoming)
            if !plan.conflicts.isEmpty { return }
            let changed = try await library.apply(plan)
            XCTAssertFalse(
                changed.catalog.lessons.contains {
                    $0.id == word.id && changed.personal.entry($0.id).note == "private"
                })
        } catch { return }
    }

    func testKeepLocalAgainstDeletedLesson() async throws {
        let initial = try await seed()
        let word = try XCTUnwrap(initial.index.search("通勤").first)
        let module = try XCTUnwrap(word.moduleID)
        let lesson = try XCTUnwrap(initial.catalog.lessons.first { $0.id == word.lessonID })
        let block = try XCTUnwrap(lesson.blocks.first { $0.id == word.id })
        _ = try await library.edit(module: module, block: word.id, expected: block.text, text: "keep local")
        let incoming = try FileTree.read(v1).filter { !$0.key.hasPrefix(lesson.path + "/") }
        let plan = try await library.check(files: incoming)
        XCTAssertFalse(plan.conflicts.isEmpty)
        let choices = Dictionary(uniqueKeysWithValues: plan.conflicts.map { ($0.id, Resolution.local) })
        let kept = try await library.apply(plan, choices: choices)
        XCTAssertEqual(kept.index.search("keep local").first?.id, word.id)
    }

    func testMixedImportsDoNotDeleteUnrelatedCourses() async throws {
        var first = try FileTree.read(v1).filter { $0.key.hasPrefix("数学/") }
        var second = try FileTree.read(v1).filter { $0.key.hasPrefix("雅思/") }
        first["笔记.md"] = Data("common loose note".utf8)
        second["笔记.md"] = first["笔记.md"]
        _ = try await library.apply(library.check(files: first))
        let next = try await library.check(files: second)
        XCTAssertEqual(next.items.filter { $0.kind == .deletion }.count, 0)
        let result = try await library.apply(next)
        XCTAssertTrue(result.catalog.courses.contains { $0.title == "数学" })
    }

    func testPrivateBackupHandlesLargeState() async throws {
        let seeded = try await seed()
        let lesson = try XCTUnwrap(seeded.catalog.lessons.first)
        var entry = ProgressEntry()
        entry.note = String(repeating: "A", count: ContentPath.maxText + 1)
        let recorded = try await library.record(lesson.id, expected: .init(), value: entry)
        XCTAssertEqual(recorded.entry(lesson.id).note.count, ContentPath.maxText + 1)
        let target = sandbox.appendingPathComponent("backup")
        try await library.export(to: target, includePersonal: true)
        _ = try await library.previewRestore(from: target)
    }

    func testLegalAttachmentAlwaysSupportsTrashAndBackup() async throws {
        var files = try FileTree.read(v1)
        let path = "数学/复数/复数根/附件/a/b/c/d/e/f/g/document.txt"
        try ContentPath.validate(path)
        files[path] = Data("original".utf8)
        let applied = try await library.apply(library.check(files: files))
        let lesson = try XCTUnwrap(applied.catalog.lessons.first { $0.attachments.contains(path) })
        do { try await library.export(to: sandbox.appendingPathComponent("backup"), includePersonal: true) } catch {
            XCTFail("Backup failed: \(error)")
        }
        let trashed = try await library.trash([lesson.id])
        XCTAssertEqual(trashed.personal.trash.count, 1)
    }

    func testInterruptedApplyArchivesAThirdWriterBeforeRollback() async throws {
        let seeded = try await seed()
        let word = try XCTUnwrap(seeded.index.search("通勤").first)
        let path = try XCTUnwrap(seeded.catalog.identities[word.id])
        let previous = try FileTree.read(v1)
        var remote = previous
        let start = try XCTUnwrap(previous[path])
        remote[path] = start + Data("incoming".utf8)
        let plan = try await library.check(files: remote)
        await library.interrupt(after: 1)
        do {
            _ = try await library.apply(plan)
            XCTFail("Interruption was not triggered")
        } catch TestInterruption.crash {}
        let pending = try String(contentsOf: home.appendingPathComponent("pending"), encoding: .utf8)
        let third = start + Data("third".utf8)
        try third.write(to: root.appendingPathComponent(path), options: .atomic)
        let restored = try await Library(root: root, home: home).scan()
        XCTAssertEqual(restored.personal, seeded.personal)
        XCTAssertEqual(try FileTree.read(root), previous)
        let external = home.appendingPathComponent("history/\(pending)/external")
        XCTAssertTrue(try FileTree.read(external).values.contains(third))
        let message = try XCTUnwrap(restored.warnings.first)
        XCTAssertTrue(message.contains("external"))
        let reopened = Library(root: root, home: home)
        let points = try await reopened.history()
        XCTAssertTrue(points.contains { $0.rolledBack == true })
        try await reopened.acknowledgeRecovery(message)
        let final = try await reopened.scan()
        XCTAssertFalse(final.warnings.contains(message))
    }

    func testAttachmentConflictRetainsAlternativeOnlyInPrivateHistory() async throws {
        let seed = try await seed()
        let path = try XCTUnwrap(seed.catalog.lessons.flatMap(\.attachments).first { $0.hasSuffix(".txt") })
        let local = Data("local source".utf8)
        let incoming = Data("incoming source".utf8)
        var update = try FileTree.read(v1)
        update[path] = incoming
        try local.write(to: root.appendingPathComponent(path), options: .atomic)
        let plan = try await library.check(files: update)
        let conflict = try XCTUnwrap(plan.conflicts.first)
        XCTAssertEqual(conflict.label, path)
        let kept = try await library.apply(plan, choices: [conflict.id: .local])
        let point = try XCTUnwrap(kept.point)
        XCTAssertEqual(
            try Data(contentsOf: home.appendingPathComponent("history/\(point.id)/incoming/" + path)), incoming)
        let destination = sandbox.appendingPathComponent("shared")
        try await library.export(to: destination, includePersonal: false)
        let shared = try FileTree.read(destination)
        XCTAssertEqual(shared[path], local)
        XCTAssertFalse(shared.values.contains(incoming))
        let repeated = try await Library(root: root, home: home).check(files: update)
        XCTAssertTrue(repeated.isCurrent)
    }

    func testRestoreRejectsStalePlanAfterProgressOrContentChanged() async throws {
        let seeded = try await seed()
        let word = try XCTUnwrap(seeded.index.search("通勤").first)
        let backup = sandbox.appendingPathComponent("backup")
        try await library.export(to: backup, includePersonal: true)
        let plan = try await library.previewRestore(from: backup)
        var later = ProgressEntry()
        later.note = "later"
        _ = try await library.record(word.id, expected: .init(), value: later)
        await expectFailure { _ = try await self.library.restore(plan) }
        let second = try await library.previewRestore(from: backup)
        let path = try XCTUnwrap(seeded.catalog.identities[word.id])
        let url = root.appendingPathComponent(path)
        let newer = try Data(contentsOf: url) + Data("newer".utf8)
        try newer.write(to: url, options: .atomic)
        await expectFailure { _ = try await self.library.restore(second) }
        let latest = try await library.scan()
        XCTAssertEqual(latest.personal.entry(word.id), later)
        XCTAssertEqual(try Data(contentsOf: url), newer)
    }

    func testIndependentWindowsCanEditDistinctBlocks() async throws {
        let seeded = try await seed()
        let word = try XCTUnwrap(seeded.index.search("通勤").first)
        let module = try XCTUnwrap(seeded.catalog.lessons.flatMap(\.modules).first { $0.id == word.moduleID })
        let a = try XCTUnwrap(module.blocks.first)
        let b = try XCTUnwrap(module.blocks.dropFirst().first)
        let first = Library(root: root, home: home)
        let second = Library(root: root, home: home)
        // Do not return two entire Snapshots through async-let storage. The
        // Swift 6.3 Linux debug runtime aborts releasing that tuple. Exercise
        // the same two concurrent writes and propagate either error.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await first.edit(module: module.id, block: a.id, expected: a.text, text: "窗口甲")
            }
            group.addTask {
                _ = try await second.edit(module: module.id, block: b.id, expected: b.text, text: "窗口乙")
            }
            try await group.waitForAll()
        }
        let result = try await library.scan()
        XCTAssertEqual(result.index.search("窗口甲").first?.id, a.id)
        XCTAssertEqual(result.index.search("窗口乙").first?.id, b.id)
    }
}
