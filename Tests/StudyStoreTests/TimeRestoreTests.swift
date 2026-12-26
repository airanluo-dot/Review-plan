import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class TimeRestoreTests: LibraryCase {
    private let original = FileMoment(date: Date(timeIntervalSince1970: 1_500_000_000))
    private let newer = FileMoment(date: Date(timeIntervalSince1970: 1_600_000_000))
    private let later = FileMoment(date: Date(timeIntervalSince1970: 1_700_000_000))
    private let loosePath = "散件/手稿.txt"
    private let contents = Data("文字未变".utf8)
    private var file: URL { root.appendingPathComponent(loosePath) }

    private func backup(_ names: [String]? = nil, legacy: Bool = false) async throws -> URL {
        let paths = names ?? [loosePath]
        let files = Dictionary(uniqueKeysWithValues: paths.map { ($0, contents) })
        try FileTree.writeNew(files, to: root, times: files.mapValues { _ in original })
        let backup = sandbox.appendingPathComponent("private-backup")
        try await library.export(to: backup, includePersonal: true)
        if legacy {
            let manifest = backup.appendingPathComponent("backup.json")
            var archive = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
            var checksums = try XCTUnwrap(archive["checksums"] as? [String: String])
            checksums["private/file-times.json"] = nil
            archive["checksums"] = checksums
            try JSONSerialization.data(withJSONObject: archive).write(to: manifest)
            try FileManager.default.removeItem(at: backup.appendingPathComponent("private/file-times.json"))
        }
        for path in paths { try newer.install(on: root.appendingPathComponent(path)) }
        return backup
    }

    func testRestoreAndUndoOnlyTheTimeOnAnExistingLooseOriginal() async throws {
        let source = try await backup()
        try later.install(on: source.appendingPathComponent("loose/" + loosePath))
        let before = try Stamp.inspect(file)
        let plan = try await library.previewRestore(from: source)
        XCTAssertEqual(plan.retimedOriginals, 1)
        XCTAssertEqual(plan.personalTimeCount, 0)
        let snapshot = try await library.restore(plan)
        XCTAssertEqual(snapshot.fileTimes[loosePath]?.date, original.date)
        XCTAssertEqual(try Stamp.inspect(file).moment, original)
        XCTAssertEqual(try Stamp.inspect(file).inode, before.inode)
        XCTAssertEqual(try Data(contentsOf: file), contents)
        let same = try await library.restore(library.previewRestore(from: source))
        XCTAssertNil(same.point)
        let undo = try await library.undo(XCTUnwrap(snapshot.point))
        XCTAssertEqual(undo.fileTimes[loosePath]?.date, newer.date)
        XCTAssertEqual(try Stamp.inspect(file).inode, before.inode)
        XCTAssertEqual(try Data(contentsOf: file), contents)
    }

    func testLegacyBackupUsesTheArchivedLooseOriginalTime() async throws {
        let source = try await backup(legacy: true)
        try later.install(on: source.appendingPathComponent("loose/" + loosePath))
        let plan = try await library.previewRestore(from: source)
        XCTAssertEqual(plan.retimedOriginals, 1)
        XCTAssertEqual(plan.personalTimeCount, 0)
        let snapshot = try await library.restore(plan)
        XCTAssertEqual(snapshot.fileTimes[loosePath]?.date, later.date)
        XCTAssertEqual(try Stamp.inspect(file).moment, later)
        XCTAssertEqual(try Data(contentsOf: file), contents)
    }

    func testStaleLooseRestoreAndUndoRejectTimeOnlyChangesAcrossWindows() async throws {
        let source = try await backup()
        let second = Library(root: root, home: home)
        let stale = try await library.previewRestore(from: source)
        try later.install(on: file)
        await expectFailure { _ = try await self.library.restore(stale) }
        XCTAssertEqual(try Stamp.inspect(file).moment, later)
        let preview = try await library.previewRestore(from: source)
        let restored = try await second.restore(second.previewRestore(from: source))
        let point = try XCTUnwrap(restored.point)
        await expectFailure { _ = try await self.library.restore(preview) }
        try newer.install(on: file)
        await expectFailure { _ = try await second.undo(point) }
        XCTAssertEqual(try Stamp.inspect(file).moment, newer)
        XCTAssertEqual(try Data(contentsOf: file), contents)
    }

    func testSharedInodeRefusesTimeOnlyRestoration() async throws {
        let source = try await backup()
        let other = sandbox.appendingPathComponent("outside")
        try FileManager.default.linkItem(at: file, to: other)
        let before = try Stamp.inspect(file)
        let preview = try await library.previewRestore(from: source)
        await expectFailure { _ = try await self.library.restore(preview) }
        XCTAssertEqual(try Stamp.inspect(file), before)
        XCTAssertEqual(try Stamp.inspect(other), before)
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertEqual(reopened.fileTimes[loosePath]?.date, newer.date)
    }

    func testInterruptedTimeOnlyRestoreRollsBackWithoutReplacingTheOriginal() async throws {
        let source = try await backup(["a.txt", "b.txt"])
        let first = root.appendingPathComponent("a.txt")
        let inode = try Stamp.inspect(first).inode
        await library.interrupt(after: 1)
        do {
            _ = try await library.restore(library.previewRestore(from: source))
            XCTFail("还原必须触发中断")
        } catch TestInterruption.crash {}
        XCTAssertEqual(try Stamp.inspect(first).moment, original)
        let recovered = try await Library(root: root, home: home).scan()
        XCTAssertEqual(recovered.fileTimes["a.txt"]?.date, newer.date)
        XCTAssertEqual(recovered.fileTimes["b.txt"]?.date, newer.date)
        XCTAssertEqual(try Stamp.inspect(first).inode, inode)
        XCTAssertEqual(try Data(contentsOf: first), contents)
    }
}

extension TimeRestoreTests {
    func testExternalChangesDuringTimeOnlyRollbackStayInPlace() async throws {
        let source = try await backup(["a.txt", "b.txt", "c.txt", "d.txt", "e.txt"])
        let a = root.appendingPathComponent("a.txt")
        let b = root.appendingPathComponent("b.txt")
        let c = root.appendingPathComponent("c.txt")
        await library.interrupt(after: 4)
        do {
            _ = try await library.restore(library.previewRestore(from: source))
            XCTFail("还原必须触发中断")
        } catch TestInterruption.crash {}
        let replacement = Data("中断后新写入的文字".utf8)
        try replacement.write(to: a, options: .atomic)
        try later.install(on: b)
        try FileManager.default.removeItem(at: c)
        let refreshed = try await Library(root: root, home: home).scan()
        XCTAssertTrue(refreshed.warnings.contains { $0.contains("保留外部修改") })
        XCTAssertEqual(try Data(contentsOf: a), replacement)
        XCTAssertEqual(try Stamp.inspect(b).moment, later)
        XCTAssertFalse(FileManager.default.fileExists(atPath: c.path))
        XCTAssertEqual(refreshed.fileTimes["d.txt"]?.date, newer.date)
        XCTAssertEqual(refreshed.fileTimes["e.txt"]?.date, newer.date)
    }

    func testRestorePlanCannotBeUsedWithAnotherPrivateDirectory() async throws {
        let source = try await backup()
        let preview = try await library.previewRestore(from: source)
        let other = Library(root: root, home: sandbox.appendingPathComponent("other-private"))
        await expectFailure { _ = try await other.restore(preview) }
        XCTAssertEqual(try Stamp.inspect(file).moment, newer)
    }

    func testRestoreRejectsTrashTimeChangesAfterPreview() async throws {
        let seeded = try await seed()
        let lesson = try XCTUnwrap(seeded.catalog.lessons.first)
        let trashed = try await library.trash([lesson.id])
        let item = try XCTUnwrap(trashed.personal.trash.first)
        let path = try XCTUnwrap(item.files.keys.sorted().first)
        let file = home.appendingPathComponent("trash/\(item.id)/" + path)
        let bytes = try Data(contentsOf: file)
        let source = sandbox.appendingPathComponent("backup")
        try original.install(on: file)
        try await library.export(to: source, includePersonal: true)
        try newer.install(on: file)
        let stale = try await library.previewRestore(from: source)
        try later.install(on: file)
        await expectFailure { _ = try await self.library.restore(stale) }
        XCTAssertEqual(try Stamp.inspect(file).moment, later)
        let restored = try await library.restore(library.previewRestore(from: source))
        XCTAssertEqual(try Stamp.inspect(file).moment, original)
        _ = try await library.undo(XCTUnwrap(restored.point))
        XCTAssertEqual(try Stamp.inspect(file).moment, later)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testJournalRejectsOrphanTimestampAndMismatchedOriginal() async throws {
        _ = try await backup()
        let journal = Journal(root: root, home: home)
        let key = "loose/" + loosePath
        XCTAssertThrowsError(
            try journal.locked {
                try journal.commit(title: "缺少对应文件", before: [:], after: [:], times: [key: original])
            })
        XCTAssertThrowsError(
            try journal.locked {
                try journal.commit(
                    title: "过期写入", before: [key: contents], after: [key: contents],
                    times: [key: original], originalTimes: [key: later])
            })
        XCTAssertEqual(try Stamp.inspect(file).moment, newer)
        XCTAssertEqual(try Data(contentsOf: file), contents)
    }
}
