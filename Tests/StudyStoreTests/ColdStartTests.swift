import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class ColdStart: LibraryCase {
    func testChangedRoleAfterExit() async throws {
        let initial = try await seed()
        let word = try XCTUnwrap(initial.index.search("通勤").first)
        var note = ProgressEntry()
        note.note = "private"
        _ = try await library.record(word.id, expected: .init(), value: note)
        let module = try XCTUnwrap(initial.catalog.identities[word.id])
        let file = root.appendingPathComponent(module)
        let old = try String(contentsOf: file, encoding: .utf8)
        try old.replacingOccurrences(of: word.id.uuidString.lowercased(), with: UUID().uuidString).write(
            to: file, atomically: true, encoding: .utf8)
        try FileTree.write(try Header(id: word.id).encoded(), path: "数学/复数/另一个课次/review.json", root: root)
        let new = Library(root: root, home: home)
        do {
            let changed = try await new.scan()
            XCTAssertFalse(
                changed.catalog.lessons.contains {
                    $0.id == word.id && changed.personal.entry($0.id).note == "private"
                })
        } catch { return }
    }
}
