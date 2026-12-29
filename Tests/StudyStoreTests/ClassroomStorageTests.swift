import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class ClassroomStorageTests: LibraryCase {
    private func input() -> LearningRecords {
        var input = LearningRecords()
        for id in 0..<5 {
            let text = "Lecture \(id). " + String(repeating: "重点与 definitions.\n", count: 512)
            input.classroom.documents.append(
                .init(title: "Course \(id)", kind: .notes, passages: [.init(text: text)]))
        }
        return input
    }

    func testOneEditedParagraphDoesNotJournalUnrelatedLectureText() async throws {
        let base = try await library.scan()
        let records = input()
        let original = try await library.saveLearning(records, from: base, title: "导入讲义")
        let item = records.classroom.documents[1]
        var revised = records
        revised.classroom.documents[1].passages[0].text = "Updated"
        let updated = try await library.saveLearning(revised, from: original, title: "编辑段落")
        let journal = Journal(root: root, home: home)
        let point = try XCTUnwrap(updated.point)
        let transaction = try journal.load(point.id)
        XCTAssertEqual(
            Set(transaction.changes.map(\.path)),
            [LearningArchive.manifest, "private/learning/classroom.json", ClassroomIndex.path(item.id)])
        let after = try await Library(root: root, home: home).scan()
        XCTAssertEqual(after.learning, revised)
        await expectFailure { _ = try await self.library.saveLearning(revised, from: original, title: "过期窗口") }
        let undone = try await library.undo(point)
        XCTAssertEqual(undone.learning, original.learning)
        let redone = try await library.undo(XCTUnwrap(undone.point))
        XCTAssertEqual(redone.learning, revised)
        let removed = try await library.saveLearning(.init(), from: redone, title: "删除")
        XCTAssertTrue(removed.learning.classroom.documents.isEmpty)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: home.appendingPathComponent(
                    String(ClassroomIndex.path(item.id).dropFirst(8))
                ).path))
        let restored = try await library.undo(XCTUnwrap(removed.point))
        XCTAssertEqual(restored.learning, revised)
    }

    func testInlineArchiveMigratesOnlyOnClassroomEditAndRejectsBadRosters() throws {
        let old = input()
        let path = "private/learning/classroom.json"
        let legacy = try VaultWire.encode(old.classroom)
        let index = try JSONSerialization.data(withJSONObject: [
            "version": 1, "revision": UUID().uuidString, "files": [path: Digest.of(legacy)],
        ])
        let existing = try LearningArchive.decode([path: legacy, LearningArchive.manifest: index])
        XCTAssertEqual(existing.records, old)
        var newer = old
        try newer.addCard(prompt: "A", answer: "B")
        let second = try existing.applying(newer, comparedTo: existing)
        XCTAssertEqual(second.files[path], legacy)
        newer.classroom.documents[0].title = "New"
        let stored = try second.applying(newer, comparedTo: second)
        XCTAssertEqual(try LearningArchive.decode(stored.files).records, newer)
        let first = ClassroomIndex.path(newer.classroom.documents[0].id)
        let other = ClassroomIndex.path(newer.classroom.documents[1].id)
        let header = try XCTUnwrap(stored.files[LearningArchive.manifest])
        func changing(_ edit: (inout Files) throws -> Void) throws -> Files {
            var changed = stored.files
            var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: header) as? [String: Any])
            changed[LearningArchive.manifest] = nil
            try edit(&changed)
            manifest["files"] = changed.mapValues(Digest.of)
            changed[LearningArchive.manifest] = try JSONSerialization.data(withJSONObject: manifest)
            return changed
        }
        for bad in [
            try changing { $0[first] = nil },
            try changing { $0[first] = $0[other] },
            try changing { $0[ClassroomIndex.path(UUID())] = $0[first] },
            try changing { $0[path] = legacy },
        ] {
            XCTAssertThrowsError(try LearningArchive.decode(bad, caching: stored))
        }
        XCTAssertFalse(ClassroomIndex.accepts("private/learning/classroom-items/../math.json"))
        var invalid = newer
        invalid.classroom.documents.append(invalid.classroom.documents[0])
        XCTAssertThrowsError(try stored.applying(invalid, comparedTo: stored))
    }

    func testPartialDocumentWriteRecoversAndUnknownItemIsNeverAdopted() async throws {
        let empty = try await library.scan()
        let before = try await library.saveLearning(input(), from: empty, title: "导入")
        var changed = before.learning
        changed.classroom.documents.reverse()
        changed.classroom.documents.removeLast()
        changed.classroom.documents[0].title = "Changed"
        await library.interrupt(after: 2)
        await expectFailure { _ = try await self.library.saveLearning(changed, from: before, title: "中止") }
        let peer = Library(root: root, home: home)
        let prior = try await peer.scan()
        XCTAssertEqual(prior.learning, before.learning)
        XCTAssertNil(prior.learningIssue)
        let orphan = String(ClassroomIndex.path(UUID()).dropFirst(8))
        try FileTree.write(Data("{}".utf8), path: orphan, root: home)
        let failed = try await peer.scan()
        XCTAssertNotNil(failed.learningIssue)
        await expectFailure { _ = try await peer.saveLearning(changed, from: before, title: "不可覆盖") }
        XCTAssertEqual(try FileTree.value(orphan, root: home), Data("{}".utf8))
    }
}
