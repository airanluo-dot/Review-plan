import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class TimeSourcesTests: LibraryCase {
    private let folder = "课堂/单元/首课"
    private var doc: String { folder + "/讲义.md" }
    private var notes: String { folder + "/笔记.md" }
    private var original: String { folder + "/附件/原件/手稿.txt" }

    private func material(lesson: String? = nil, document: String? = nil) throws -> Files {
        [
            "课堂/review.json": try Header().encoded(),
            "课堂/单元/review.json": try Header().encoded(),
            folder + "/review.json": try Header(title: "首课", eventTime: lesson).encoded(),
            doc: Data(try Markdown.make(header: Header(eventTime: document), blocks: [(UUID(), "词条")]).utf8),
            notes: Data(try Markdown.make(header: Header(), blocks: [(UUID(), "手记")]).utf8),
            original: Data("原件".utf8),
        ]
    }

    func testClockIsStrictAndIndependentOfTheHostCalendar() throws {
        XCTAssertEqual(EventClock.parse("1970-01-01"), Date(timeIntervalSince1970: 0))
        XCTAssertEqual(EventClock.parse("2001-01-01T00:00:00Z"), Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(EventClock.parse("2026-05-07T13:00:00Z"), EventClock.parse("2026-05-07T21:00:00+08:00"))
        XCTAssertEqual(EventClock.parse("2026-05-07"), EventClock.parse("2026-05-06T18:30:00-05:30"))
        XCTAssertEqual(
            EventClock.parse("2001-01-01T00:00:00.123456789Z"), Date(timeIntervalSinceReferenceDate: 0.123456789))
        XCTAssertNotEqual(
            EventClock.parse("2026-01-01T00:00:00.000001Z"), EventClock.parse("2026-01-01T00:00:00.000002Z"))
        XCTAssertNotNil(EventClock.parse("0001-01-01"))
        XCTAssertNotNil(EventClock.parse("2000-02-29"))
        XCTAssertNotNil(EventClock.parse("9999-12-31T23:59:59Z"))
        for invalid in [
            "", "0000-01-01", "2026-00-01", "2025-02-29", "1900-02-29", "2026-04-31", "2026-05-00",
            "2026-04-01T00:00:00",
            "2026-04-01T24:00:00Z", "2026-04-01T12:60:00Z", "2026-04-01T13:59:60Z", "2026-04-01T12:00:00.Z",
            "2026-04-01T12:00:00.78", "2026-04-01T12:00:00.1234567890Z", "2026-04-01T12:00:00+24:01",
            "2026-04-01T12:00:00+09:69", "2026-05-07extra", "二〇二六-05-07", "2026-05-07T09:22:00+8:00",
        ] {
            XCTAssertNil(EventClock.parse(invalid), invalid)
        }
    }

    func testPhysicalAndDeclaredFractionsShareAnExactAnchor() async throws {
        let instant = "2026-05-07T13:00:00.123Z"
        let declared = try XCTUnwrap(EventClock.parse(instant))
        let bytes = Data(#"{"seconds":1778158800,"nanos":123000000}"#.utf8)
        let physical = try JSONDecoder().decode(FileMoment.self, from: bytes)
        XCTAssertEqual(physical.date, declared)
        XCTAssertEqual(FileMoment(date: declared).date, declared)
        try FileTree.writeNew(material(document: instant), to: root, times: [notes: physical])
        let current = try await library.scan()
        XCTAssertEqual(current.fileTimes[doc]?.source, .document)
        XCTAssertEqual(current.fileTimes[notes]?.source, .file)
        XCTAssertEqual(current.fileTimes[doc]?.date, current.fileTimes[notes]?.date)
    }

    func testSourcePrecedenceAndPrivacyIncludingLooseFiles() async throws {
        let files = try material(lesson: "2026-05-07", document: "2026-05-07T21:00:00+08:00")
        try FileTree.writeNew(files, to: root)
        let raw = root.appendingPathComponent("待整理.md")
        try Data("散件".utf8).write(to: raw)
        let initial = try await library.scan()
        XCTAssertEqual(Set(initial.fileTimes.keys), [doc, notes, original, "待整理.md"])
        XCTAssertEqual(
            initial.fileTimes[doc],
            FileTime(date: try XCTUnwrap(EventClock.parse("2026-05-07T13:00:00Z")), source: .document))
        XCTAssertEqual(initial.fileTimes[notes]?.source, .lesson)
        XCTAssertEqual(initial.fileTimes[original], initial.fileTimes[notes])
        let loose = try XCTUnwrap(initial.fileTimes["待整理.md"])
        XCTAssertEqual(loose.date, try Stamp.inspect(raw).moment.date)
        XCTAssertFalse(loose.canOverride)
        await expectFailure { _ = try await self.library.setEventTime(path: "待整理.md", expected: loose, to: Date()) }

        let before = try Stamp.inspect(root.appendingPathComponent(doc))
        let chosen = Date(timeIntervalSinceReferenceDate: 1234.56789)
        let time = try XCTUnwrap(initial.fileTimes[doc])
        XCTAssertTrue(time.canOverride)
        let adjusted = try await library.setEventTime(path: doc, expected: time, to: chosen)
        XCTAssertEqual(adjusted.fileTimes[doc], FileTime(date: chosen, source: .personal))
        XCTAssertNotEqual(adjusted.generation, initial.generation)
        XCTAssertEqual(before, try Stamp.inspect(root.appendingPathComponent(doc)))
        XCTAssertEqual(try FileTree.read(root).filter { $0.key != "待整理.md" }, files)
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertEqual(reopened.fileTimes, adjusted.fileTimes)
        let same = try await library.setEventTime(
            path: doc, expected: XCTUnwrap(adjusted.fileTimes[doc]), to: chosen)
        XCTAssertNil(same.point)
        let reset = try await library.setEventTime(path: doc, expected: XCTUnwrap(adjusted.fileTimes[doc]), to: nil)
        XCTAssertEqual(reset.fileTimes, initial.fileTimes)
    }

    func testMalformedTimeIsReportedAndPreserved() async throws {
        var files = try material(lesson: "2026-02-30", document: "invalid")
        let source = String(decoding: try XCTUnwrap(files[doc]), as: UTF8.self)
        let opaque = source.replacingOccurrences(
            of: #""eventTime":"invalid""#, with: #""eventTime":{"unknown":123}"#)
        files[doc] = Data(opaque.utf8)
        try FileTree.writeNew(files, to: root)
        let snapshot = try await library.scan()
        XCTAssertEqual(snapshot.warnings.filter { $0.contains("eventTime") }.count, 2)
        XCTAssertEqual(snapshot.fileTimes[doc]?.source, .file)
        let module = try XCTUnwrap(snapshot.catalog.lessons.first?.modules.first { $0.path == doc })
        let block = try XCTUnwrap(module.blocks.first)
        _ = try await library.edit(module: module.id, block: block.id, expected: block.text, text: "修改")
        let saved = try String(contentsOf: root.appendingPathComponent(doc), encoding: .utf8)
        XCTAssertEqual(saved, opaque.replacingOccurrences(of: "词条", with: "修改"))
        XCTAssertThrowsError(try module.header.encoded())
    }

    func testTimeTokensUseActualDirectoriesAcrossURLHintsAndRejectAnotherProfile() async throws {
        let reader = Library(
            root: URL(fileURLWithPath: root.path, isDirectory: false),
            home: URL(fileURLWithPath: home.path, isDirectory: false))
        let initial = try await reader.apply(reader.check(files: material()))
        let token = try XCTUnwrap(initial.fileTimes[doc])
        let writer = Library(
            root: URL(fileURLWithPath: root.path, isDirectory: true),
            home: URL(fileURLWithPath: home.path, isDirectory: true))
        let foreign = Library(root: root, home: sandbox.appendingPathComponent("other-private"))
        let date = Date(timeIntervalSince1970: 1530000000)
        await expectFailure { _ = try await foreign.setEventTime(path: self.doc, expected: token, to: date) }
        let changed = try await writer.setEventTime(path: doc, expected: token, to: date)
        XCTAssertEqual(changed.fileTimes[doc]?.date, date)
        XCTAssertEqual(changed.fileTimes[doc]?.source, .personal)
        let latest = try await reader.scan()
        XCTAssertEqual(latest.fileTimes[doc], changed.fileTimes[doc])
        await expectFailure { _ = try await reader.setEventTime(path: self.doc, expected: token, to: nil) }
    }

    func testReplacedPrivateDirectoryInvalidatesCachedFileTimeToken() async throws {
        let initial = try await library.apply(library.check(files: material()))
        let token = try XCTUnwrap(initial.fileTimes[doc])
        let previous = sandbox.appendingPathComponent("previous")
        try FileManager.default.moveItem(at: home, to: previous)
        try FileTree.ensure(home)
        await expectFailure { _ = try await self.library.setEventTime(path: self.doc, expected: token, to: Date()) }
        let next = try await library.scan()
        XCTAssertNotEqual(initial.generation, next.generation)
        XCTAssertEqual(next.fileTimes[doc]?.source, .file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: previous.appendingPathComponent("personal.json").path))
    }

    func testStaleEditorAndStaleUpdateCannotOverrideAnotherDate() async throws {
        let files = try material()
        let first = try await library.apply(library.check(files: files))
        let initial = try XCTUnwrap(first.fileTimes[doc])
        let stale = try await library.check(
            files: files.merging([doc: files[doc]! + Data("\n修订".utf8)]) { _, b in b })
        let other = Library(root: root, home: home)
        let changed = try await other.setEventTime(path: doc, expected: initial, to: Date(timeIntervalSince1970: 0))
        let new = try XCTUnwrap(changed.fileTimes[doc])
        await expectFailure { _ = try await self.library.setEventTime(path: self.doc, expected: initial, to: nil) }
        await expectFailure {
            _ = try await self.library.setEventTime(
                path: self.doc, expected: new, to: Date(timeIntervalSince1970: .infinity))
        }
        await expectFailure { _ = try await self.library.setEventTime(path: self.notes, expected: new, to: Date()) }
        await expectFailure { _ = try await self.library.apply(stale) }
        try Data((String(decoding: files[doc]!, as: UTF8.self) + "\n外部").utf8).write(
            to: root.appendingPathComponent(doc), options: .atomic)
        await expectFailure { _ = try await self.library.setEventTime(path: self.doc, expected: new, to: nil) }
        let latest = try await other.scan()
        XCTAssertEqual(latest.fileTimes[doc], new)
    }

    func testOverrideFollowsModuleAndAttachmentThroughMoveCopyTrashAndBackup() async throws {
        let files = try material()
        let initial = try await library.apply(library.check(files: files))
        let selected = Date(timeIntervalSince1970: 1_234_567_890)
        let changed = try await library.setEventTime(
            path: doc, expected: XCTUnwrap(initial.fileTimes[doc]), to: selected)
        let prior = try XCTUnwrap(changed.fileTimes[original])
        _ = try await library.setEventTime(path: original, expected: prior, to: selected)
        let lesson = try XCTUnwrap(changed.catalog.lessons.first)
        let module = try XCTUnwrap(lesson.modules.first { $0.path == doc })
        _ = try await library.rename([module.id], to: "新讲义")
        let renamed = try await library.rename([lesson.id], to: "新名字")
        let moved = try XCTUnwrap(renamed.catalog.lessons.first)
        let path = try XCTUnwrap(renamed.catalog.identities[module.id])
        let asset = try XCTUnwrap(moved.attachments.first)
        XCTAssertEqual(renamed.fileTimes[path]?.date, selected)
        XCTAssertEqual(renamed.fileTimes[asset]?.date, selected)
        let duplicated = try await library.duplicate(lesson.id)
        let clone = try XCTUnwrap(duplicated.catalog.lessons.first { $0.id != lesson.id })
        for item in clone.modules.map(\.path) + clone.attachments {
            XCTAssertEqual(duplicated.fileTimes[item]?.source, .file)
        }
        let trashed = try await library.trash([lesson.id])
        XCTAssertNil(trashed.fileTimes[path])
        let token = try XCTUnwrap(trashed.personal.trash.first?.id)
        let backup = sandbox.appendingPathComponent("Backup")
        try await library.export(to: backup, includePersonal: true)
        let another = sandbox.appendingPathComponent("fresh")
        try FileTree.ensure(another)
        let fresh = Library(root: another, home: sandbox.appendingPathComponent("fresh-home"))
        _ = try await fresh.restore(fresh.previewRestore(from: backup))
        let recovered = try await fresh.recoverTrash(token)
        XCTAssertEqual(recovered.fileTimes, duplicated.fileTimes)
        let share = sandbox.appendingPathComponent("Share")
        try await fresh.export(to: share, includePersonal: false)
        let publicLibrary = Library(root: share, home: sandbox.appendingPathComponent("share-home"))
        let shared = try await publicLibrary.scan()
        XCTAssertTrue(shared.fileTimes.values.allSatisfy { $0.source == .file })
        XCTAssertEqual(shared.fileTimes[asset], prior)
    }
}

extension TimeSourcesTests {
    func testPhysicalMTimeSurvivesImportMoveTrashUndoAndCrash() async throws {
        let source = sandbox.appendingPathComponent("incoming")
        try FileTree.ensure(source)
        let markers = try material()
        let baseline = FileMoment(date: Date(timeIntervalSince1970: 1_400_000_000.1234567))
        try FileTree.writeNew(markers, to: source, times: markers.mapValues { _ in baseline })
        let initial = try await library.apply(library.check(folder: source))
        XCTAssertTrue(initial.fileTimes.values.allSatisfy { $0.date == baseline.date && $0.source == .file })
        let module = try XCTUnwrap(initial.catalog.lessons.first?.modules.first { $0.path == doc })
        let lesson = try XCTUnwrap(initial.catalog.lessons.first)
        let renamed = try await library.rename([module.id], to: "讲义更新")
        let newPath = try XCTUnwrap(renamed.catalog.identities[module.id])
        XCTAssertEqual(try Stamp.inspect(root.appendingPathComponent(newPath)).moment, baseline)
        let ordered = try await library.order(lesson.modules.map(\.id).reversed())
        XCTAssertEqual(ordered.fileTimes, renamed.fileTimes)
        let target = UUID()
        try await library.create(.unit(course: lesson.course.id), title: "新单元", id: target)
        let moved = try await library.move([lesson.id], to: target)
        let movedPath = try XCTUnwrap(moved.catalog.identities[module.id])
        XCTAssertEqual(moved.fileTimes[movedPath], renamed.fileTimes[newPath])
        let trashed = try await library.trash([lesson.id])
        let restored = try await library.recoverTrash(XCTUnwrap(trashed.personal.trash.first?.id))
        XCTAssertEqual(restored.fileTimes, moved.fileTimes)
        let block = try XCTUnwrap(module.blocks.first)
        let edited = try await library.edit(module: module.id, block: block.id, expected: block.text, text: "新正文")
        XCTAssertNotEqual(edited.fileTimes[movedPath], restored.fileTimes[movedPath])
        let undone = try await library.undo(XCTUnwrap(edited.point))
        XCTAssertEqual(undone.fileTimes, restored.fileTimes)
        await library.interrupt(after: 1)
        do {
            _ = try await library.rename([lesson.id], to: "再次改名")
            XCTFail("应在写盘中断")
        } catch TestInterruption.crash {}
        let recovered = try await Library(root: root, home: home).scan()
        XCTAssertEqual(recovered.fileTimes, restored.fileTimes)
        XCTAssertEqual(try FileTree.read(source), markers)
    }

    func testAttachmentAndLooseImportKeepSourceInstant() async throws {
        let originalTimes = FileMoment(date: Date(timeIntervalSince1970: 1_500_000_000.5))
        let incoming = sandbox.appendingPathComponent("incoming")
        try FileTree.ensure(incoming)
        let sheet = "讲义.txt"
        let outline = "课堂笔记.md"
        let bytes = [sheet: Data("练习".utf8), outline: Data("[原稿](讲义.txt)".utf8)]
        try FileTree.writeNew(bytes, to: incoming, times: bytes.mapValues { _ in originalTimes })
        let selected = incoming.appendingPathComponent(sheet)
        let initial = try await library.apply(library.check(urls: [incoming]))
        XCTAssertEqual(initial.fileTimes.count, 3)
        XCTAssertTrue(initial.fileTimes.values.allSatisfy { $0.source == .file && $0.date == originalTimes.date })
        let known = try await library.apply(library.check(files: material()))
        let real = try XCTUnwrap(known.catalog.lessons.first { !$0.isInbox })
        let attached = try await library.attach([selected], lesson: real.id)
        XCTAssertEqual(attached.fileTimes[folder + "/附件/" + sheet]?.date, originalTimes.date)
        let generated = try XCTUnwrap(
            attached.catalog.lessons.first { $0.id == real.id }?.modules.first {
                $0.header.kind == "attachment"
            })
        XCTAssertEqual(attached.fileTimes[generated.path]?.date, originalTimes.date)
        let unchanged = try await library.check(urls: [incoming])
        XCTAssertTrue(unchanged.isCurrent)
        XCTAssertEqual(try FileTree.read(incoming), bytes)
    }

    func testManifestIsAuthoritativeOnRestoreAndDetectsTampering() async throws {
        let files = try material()
        try FileTree.writeNew(files, to: root)
        let source = root.appendingPathComponent(doc)
        let baseline = FileMoment(date: Date(timeIntervalSince1970: 1_480_000_000.0625))
        try baseline.install(on: source)
        let backup = sandbox.appendingPathComponent("backup")
        try await library.export(to: backup, includePersonal: true)
        let live = FileMoment(date: Date(timeIntervalSince1970: 1_700_000_000.125))
        let archived = backup.appendingPathComponent("content/" + doc)
        // Simulate a copy that loses file metadata on another volume.
        try live.install(on: archived)
        let stale = try await library.previewRestore(from: backup)
        try live.install(on: source)
        await expectFailure { _ = try await self.library.restore(stale) }
        let restored = try await library.restore(library.previewRestore(from: backup))
        XCTAssertEqual(restored.fileTimes[doc]?.date, baseline.date)
        let reversed = try await library.undo(XCTUnwrap(restored.point))
        XCTAssertEqual(reversed.fileTimes[doc]?.date, live.date)
        XCTAssertEqual(try FileTree.read(root), files)
        try Data("{}".utf8).write(to: backup.appendingPathComponent("private/file-times.json"))
        await expectFailure { _ = try await self.library.previewRestore(from: backup) }
        XCTAssertEqual(try Stamp.inspect(source).moment, live)
    }

    func testReopenOriginalVersionOnePersonalDataAndRestoreWithoutTimestampSidecar() async throws {
        let files = try material()
        let initial = try await library.apply(library.check(files: files))
        let oldState = try XCTUnwrap(FileTree.value("personal.json", root: home))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: oldState) as? [String: Any])
        XCTAssertNil(json["eventTimes"])
        let backup = sandbox.appendingPathComponent("legacy")
        try await library.export(to: backup, includePersonal: true)
        let descriptor = backup.appendingPathComponent("backup.json")
        var archived = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: descriptor)) as? [String: Any])
        var hashes = try XCTUnwrap(archived["checksums"] as? [String: String])
        hashes["private/file-times.json"] = nil
        archived["checksums"] = hashes
        try JSONSerialization.data(withJSONObject: archived).write(to: descriptor)
        try FileManager.default.removeItem(at: backup.appendingPathComponent("private/file-times.json"))
        let freshRoot = sandbox.appendingPathComponent("new")
        try FileTree.ensure(freshRoot)
        let new = Library(root: freshRoot, home: sandbox.appendingPathComponent("fresh-user"))
        let value = try await new.restore(new.previewRestore(from: backup))
        XCTAssertEqual(value.fileTimes, initial.fileTimes)
        XCTAssertEqual(value.personal, initial.personal)
    }

    func testPersonalUndoPreservesIndependentProgressAndNewerDates() async throws {
        let first = try await library.apply(library.check(files: material()))
        XCTAssertEqual(Set(first.fileTimes.values.map(\.date)).count, 1)
        let time = try XCTUnwrap(first.fileTimes[doc])
        let changed = try await library.setEventTime(path: doc, expected: time, to: Date(timeIntervalSince1970: 0))
        let unrelated = try await library.setEventTime(
            path: notes, expected: XCTUnwrap(first.fileTimes[notes]), to: Date(timeIntervalSince1970: 20))
        let position = ReadingPosition(lesson: try XCTUnwrap(first.catalog.lessons.first?.id))
        _ = try await library.remember(position)
        let restored = try await library.undo(XCTUnwrap(changed.point))
        XCTAssertEqual(restored.fileTimes[doc], time)
        XCTAssertEqual(restored.fileTimes[notes], unrelated.fileTimes[notes])
        XCTAssertEqual(restored.personal.last, position)
        _ = try await library.setEventTime(path: doc, expected: time, to: Date(timeIntervalSince1970: 45))
        await expectFailure { _ = try await self.library.undo(XCTUnwrap(changed.point)) }
    }

    func testPrivateOverrideWritableOnReadOnlyRootAndResettable() async throws {
        try FileTree.writeNew(material(), to: root)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        guard !fm.isWritableFile(atPath: root.path) else { throw XCTSkip("Host bypasses POSIX permissions") }
        let first = try await library.scan()
        XCTAssertTrue(first.readOnly)
        let changed = try await library.setEventTime(
            path: doc, expected: XCTUnwrap(first.fileTimes[doc]), to: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(changed.fileTimes[doc]?.source, .personal)
        let restored = try await library.undo(XCTUnwrap(changed.point))
        XCTAssertEqual(restored.fileTimes, first.fileTimes)
    }
}
