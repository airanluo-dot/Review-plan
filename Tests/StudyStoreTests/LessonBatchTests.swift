import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class LessonBatchTests: LibraryCase {
    func testBookmarkAndMasteryAreAtomicAndKeepUnrelatedNotes() async throws {
        let initial = try await seed()
        let lessons = initial.catalog.lessons
        let scope = Set(lessons.map(\.id))
        var note = ProgressEntry()
        note.note = "SYNTHETIC NOTE"
        _ = try await library.record(lessons[0].id, expected: .init(), value: note)
        let marked = try await library.updateLessons(scope, from: initial, action: .favorite(true))
        XCTAssertEqual(marked.personal.entry(lessons[0].id).note, note.note)
        XCTAssertTrue(scope.allSatisfy { marked.personal.entry($0).favorite })
        let mastered = try await library.updateLessons(scope, from: marked, action: .mastery(.mastered))
        XCTAssertTrue(lessons.flatMap(\.blocks).allSatisfy { mastered.personal.entry($0.id).mastery == .mastered })
        let reverted = try await library.undo(XCTUnwrap(mastered.point))
        XCTAssertEqual(reverted.personal, marked.personal)
        let module = try XCTUnwrap(lessons.first?.modules.first)
        _ = try await library.create(.block(module: module.id), title: "New")
        await expectFailure {
            _ = try await self.library.updateLessons(scope, from: marked, action: .mastery(.learning))
        }
        let final = try await library.scan()
        XCTAssertTrue(
            final.catalog.lessons.flatMap(\.blocks).allSatisfy { final.personal.entry($0.id).mastery == .fresh })
    }

    func testAttachmentIntakeVerifiesPriorBytesAndRejectsArbitraryPaths() async throws {
        let snapshot = try await seed()
        let path = try XCTUnwrap(
            snapshot.catalog.lessons.flatMap(\.attachments).first(where: { $0.hasSuffix(".txt") }))
        let original = try await library.classroomOriginal(path, from: snapshot)
        XCTAssertEqual(original.media.sha256, snapshot.assetRevisions[path])
        await expectFailure {
            _ = try await self.library.classroomOriginal("../private/personal.json", from: snapshot)
        }
        try Data("changed".utf8).write(to: root.appendingPathComponent(path))
        await expectFailure { _ = try await self.library.classroomOriginal(path, from: snapshot) }
        XCTAssertThrowsError(try original.verifySource())
    }
}
