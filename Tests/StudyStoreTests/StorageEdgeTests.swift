import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class StorageEdgeTests: LibraryCase {
    func testPreserveEvenUndecodableLooseOriginalWithoutMakingItRenderable() async throws {
        let broken = Data([1, 9, 15])
        try broken.write(to: root.appendingPathComponent("unreadable.pdf"))
        let backup = sandbox.appendingPathComponent("Archive")
        try await library.export(to: backup, includePersonal: true)
        await expectFailure { try await self.library.export(to: backup, includePersonal: true) }
        await expectFailure { _ = try await self.library.check(files: ["unreadable.pdf": broken]) }

        let destination = sandbox.appendingPathComponent("Fresh")
        try FileTree.ensure(destination)
        let other = Library(root: destination, home: sandbox.appendingPathComponent("other-private"))
        let plan = try await other.previewRestore(from: backup)
        XCTAssertEqual(plan.rootDescription, destination.path)
        XCTAssertEqual(plan.looseCount, 1)
        let original = destination.appendingPathComponent("unreadable.pdf")
        let recovered = try await other.restore(plan)
        XCTAssertEqual(recovered.loose, ["unreadable.pdf"])
        XCTAssertEqual(try Data(contentsOf: original), broken)
        let same = try await other.restore(other.previewRestore(from: backup))
        XCTAssertNil(same.point)

        let newer = Data("independent".utf8)
        try newer.write(to: original)
        let conflict = try await other.previewRestore(from: backup)
        await expectFailure { _ = try await other.restore(conflict) }
        XCTAssertEqual(try Data(contentsOf: original), newer)
    }

    func testModuleRenameAndOrderingRetainReferences() async throws {
        let start = try await seed()
        let word = try XCTUnwrap(start.index.search("通勤").first)
        let lesson = try XCTUnwrap(start.catalog.lessons.first { $0.id == word.lessonID })
        let module = try XCTUnwrap(word.moduleID)
        let renamed = try await library.rename([module], to: "出行词汇")
        XCTAssertEqual(renamed.index.search("通勤").first?.id, word.id)
        XCTAssertTrue(renamed.catalog.identities[word.id]?.hasSuffix("/出行词汇.md") == true)
        let ordered = try await library.order(lesson.modules.map(\.id).reversed())
        XCTAssertEqual(ordered.catalog.lessons.first { $0.id == lesson.id }?.modules.first?.id, module)
        let courses = try await library.order(start.catalog.courses.map(\.id).reversed())
        XCTAssertEqual(courses.catalog.courses.first?.id, start.catalog.courses.last?.id)
        let before = try FileTree.read(root)
        await expectFailure { _ = try await self.library.rename([module], to: "AGENTS") }
        await expectFailure { _ = try await self.library.rename([module], to: "课堂笔记") }
        await expectFailure { _ = try await self.library.order([module, module]) }
        await expectFailure { _ = try await self.library.order([word.id]) }
        await expectFailure { _ = try await self.library.order([UUID()]) }
        await expectFailure { _ = try await self.library.move([lesson.id], to: UUID()) }
        await expectFailure { _ = try await self.library.duplicate(UUID()) }
        XCTAssertEqual(try FileTree.read(root), before)
    }
}
