import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class PermissionsTests: LibraryCase {
    func testReadOnlyContentStillAllowsPrivateStudy() async throws {
        let first = try await seed()
        let bytes = try FileTree.read(root)
        let id = try XCTUnwrap(first.index.search("通勤").first?.id)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        guard !fm.isWritableFile(atPath: root.path) else {
            throw XCTSkip("Runner overrides POSIX permissions")
        }
        let opened = try await library.scan()
        XCTAssertTrue(opened.readOnly)
        var note = ProgressEntry()
        note.note = "仅保存在本机"
        _ = try await library.record(id, expected: .init(), value: note)
        await expectFailure { try await self.library.create(.course, title: "禁止修改") }
        XCTAssertEqual(try FileTree.read(root), bytes)
        let latest = try await Library(root: root, home: home).scan()
        XCTAssertEqual(latest.personal.entry(id), note)
    }

    func testLostFileAccessDoesNotAdvanceBaseline() async throws {
        let first = try await seed()
        let plan = try await library.check(folder: v2)
        let file = root.appendingPathComponent("雅思/日常生活/日常作息/词汇.md")
        let fm = FileManager.default
        let before = try FileTree.read(root)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        guard !fm.isReadableFile(atPath: file.path) else { throw XCTSkip("Runner overrides POSIX permissions") }
        await expectFailure { _ = try await self.library.apply(plan) }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertEqual(reopened.personal, first.personal)
        XCTAssertEqual(try FileTree.read(root), before)
    }
}
