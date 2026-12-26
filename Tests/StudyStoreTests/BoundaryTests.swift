import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class BoundaryTests: LibraryCase {
    func testPathPrefixCollisionDoesNotPoisonJournal() async throws {
        var files = try FileTree.read(v1)
        files["数学/复数/复数根/附件/x.txt"] = Data("A".utf8)
        files["数学/复数/复数根/附件/x.txt/B.txt"] = Data("B".utf8)
        await expectFailure { _ = try await self.library.apply(self.library.check(files: files)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("pending").path))
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertTrue(reopened.catalog.lessons.isEmpty)
    }

    func testCaseAliasDoesNotPoisonScan() async throws {
        var files = try FileTree.read(v1)
        files["数学/复数/复数根/附件/Assets/A.txt"] = Data("A".utf8)
        files["数学/复数/复数根/附件/assets/B.txt"] = Data("B".utf8)
        await expectFailure { _ = try await self.library.apply(self.library.check(files: files)) }
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertTrue(reopened.catalog.lessons.isEmpty)
    }

    func testInPlaceLooseCopyCanBeBackedUp() async throws {
        let loose = root.appendingPathComponent("随堂笔记.md")
        try Data("class note".utf8).write(to: loose)
        let current = try await library.scan()
        XCTAssertEqual(current.loose.count, 1)
        let copied = try await library.apply(library.check(urls: [loose]))
        XCTAssertEqual(copied.catalog.lessons.count, 1)
        XCTAssertTrue(copied.loose.isEmpty)
        XCTAssertEqual(try String(contentsOf: loose, encoding: .utf8), "class note")
        try await library.export(to: sandbox.appendingPathComponent("private-export"), includePersonal: true)
    }

    func testLocalAdditionAgainstDeletedLessonHasResolution() async throws {
        let first = try await seed()
        let lesson = try XCTUnwrap(first.catalog.lessons.first)
        _ = try await library.create(.module(lesson: lesson.id, kind: "text"), title: "自己写的")
        let incoming = try FileTree.read(v1).filter { !$0.key.hasPrefix(lesson.path + "/") }
        let plan = try await library.check(files: incoming)
        XCTAssertFalse(plan.conflicts.isEmpty)
        let choices = Dictionary(uniqueKeysWithValues: plan.conflicts.map { ($0.id, Resolution.local) })
        let kept = try await library.apply(plan, choices: choices)
        XCTAssertEqual(kept.index.search("自己写的").first?.lessonID, lesson.id)
    }

    func testOpaquePersonalFieldsArePreservedOrBlocked() async throws {
        let initial = try await seed()
        let file = home.appendingPathComponent("personal.json")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        old["supplemental"] = ["notes": ["legacy", "personal"]]
        try JSONSerialization.data(withJSONObject: old).write(to: file, options: .atomic)
        let lesson = try XCTUnwrap(initial.catalog.lessons.first)
        do { _ = try await library.remember(ReadingPosition(lesson: lesson.id)) } catch {}
        let next = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertNotNil(next["supplemental"])
    }

    func testFenceInOneBlockCannotHideTheNextIdentity() async throws {
        let initial = try await seed()
        let word = try XCTUnwrap(initial.index.search("通勤").first)
        let module = try XCTUnwrap(initial.catalog.identities[word.id])
        var incoming = try FileTree.read(v1)
        let source = String(decoding: try XCTUnwrap(incoming[module]), as: UTF8.self).replacingOccurrences(
            of: "I commute by tram.", with: "~~~\nI commute by tram.")
        incoming[module] = Data(source.utf8)
        do {
            let plan = try await library.check(files: incoming)
            if !plan.conflicts.isEmpty { return }
            let updated = try await library.apply(plan)
            let result = try XCTUnwrap(updated.index.search("rush hour").first)
            XCTAssertNotEqual(word.id, result.id)
        } catch { return }
    }
}

extension BoundaryTests {
    func testRegularFileIsPinnedAndBounded() throws {
        let url = sandbox.appendingPathComponent("Input.txt")
        let first = Data("first".utf8)
        try first.write(to: url)
        let stamp = try Stamp.inspect(url)
        XCTAssertEqual(try FileTree.readFile(url, limit: 5), first)
        XCTAssertThrowsError(try FileTree.readFile(url, limit: 4))
        try Data("other".utf8).write(to: url, options: .atomic)
        XCTAssertThrowsError(try FileTree.bytes(url, matching: stamp, limit: 5, cancellable: true))
        let link = sandbox.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertThrowsError(try FileTree.readFile(link))
        XCTAssertThrowsError(try FileTree.readFile(XCTUnwrap(URL(string: "https://example.invalid/no"))))
    }
}
