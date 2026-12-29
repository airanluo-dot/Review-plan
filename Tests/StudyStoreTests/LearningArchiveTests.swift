import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class LearningArchiveTests: LibraryCase {
    private func withMedia(_ base: Snapshot) async throws -> Snapshot {
        let file = sandbox.appendingPathComponent("Virtual lesson.txt")
        try Data("PRIVATE_SAMPLE\nRead the first chapter.".utf8).write(to: file)
        let prepared = try LearningMediaImport.prepare(file)
        var records = base.learning
        let document = ClassroomDocument(
            title: "虚构课堂", kind: .transcript,
            passages: [.init(text: "PRIVATE_SAMPLE 1", start: 0, end: 10, speaker: "Teacher")],
            mediaID: prepared.media.id)
        records.media.append(prepared.media)
        records.classroom.documents.append(document)
        try records.addCard(prompt: "What shall we read?", answer: "The first chapter.",
            relatedArea: .classroom, relatedID: document.id)
        try records.cards[0].review(.good)
        try records.english.addWord("Chapter", meaning: "章", documentID: document.id)
        try records.math.addProblem(prompt: "$1+1$", answer: "2", explanation: "相加")
        records.academics.schools.append(.init(title: "虚构学校"))
        return try await library.saveLearning(records, from: base, title: "整理课堂资料", adding: [prepared])
    }

    func testPrivateArchiveUsesTheJournalButNeverChangesCourseBytesOrTheOldProfile() async throws {
        let initial = try await seed()
        let courses = try FileTree.read(root)
        let profile = try FileTree.value("personal.json", root: home)
        let value = try await withMedia(initial)
        XCTAssertNotNil(value.learningRevision)
        XCTAssertEqual(try FileTree.read(root), courses)
        XCTAssertEqual(try FileTree.value("personal.json", root: home), profile)
        let url = try await library.learningMediaURL(value.learning.media[0].id, from: value)
        XCTAssertTrue(url.path.hasPrefix(home.path + "/learning/media/"))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("PRIVATE_SAMPLE"))
        let fresh = try await Library(root: root, home: home).scan()
        XCTAssertEqual(value.learning, fresh.learning)
        XCTAssertEqual(value.learningRevision, fresh.learningRevision)
        XCTAssertNotNil(try fresh.learning.firstCardDue())
        let share = sandbox.appendingPathComponent("Share")
        try await library.export(to: share, includePersonal: false)
        XCTAssertEqual(try FileTree.read(share), courses)
        let plan = try await library.previewUndo(XCTUnwrap(value.point))
        XCTAssertTrue(plan.updatesLearning)
        XCTAssertTrue(plan.files.isEmpty)
        XCTAssertFalse(plan.willQueue)
        let undone = try await library.undo(plan)
        XCTAssertEqual(undone.learning, LearningRecords())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let redo = try await library.undo(XCTUnwrap(undone.point))
        XCTAssertEqual(redo.learning, value.learning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let moved = try await library.apply(library.check(folder: v2))
        XCTAssertEqual(moved.learning, value.learning)
        let hits = try moved.learning.search("private_sample")
        XCTAssertEqual(hits.first?.id, moved.learning.classroom.documents.first?.passages.first?.id)
    }

    func testConcurrentDomainsMergeButStaleConflictingAndForeignSavesCannotOverwrite() async throws {
        let original = try await seed()
        let second = Library(root: root, home: home)
        let earlier = try await second.scan()
        var modified = original.learning
        try modified.addCard(prompt: "Question", answer: "Answer")
        let first = try await library.saveLearning(modified, from: original, title: "问题")
        var other = earlier.learning
        try other.english.addWord("curve")
        let combined = try await second.saveLearning(other, from: earlier, title: "词汇")
        XCTAssertEqual(combined.learning.english, other.english)
        XCTAssertEqual(combined.learning.cards, first.learning.cards)
        var stale = earlier.learning
        try stale.addCard(prompt: "Same window?", answer: "No")
        await expectFailure { _ = try await second.saveLearning(stale, from: earlier, title: "旧值") }
        let foreign = sandbox.appendingPathComponent("elsewhere")
        try FileTree.ensure(foreign)
        let unrelated = Library(root: foreign, home: sandbox.appendingPathComponent("another-home"))
        _ = try await unrelated.scan()
        await expectFailure { _ = try await unrelated.saveLearning(modified, from: original, title: "跨库") }
        let actual = try await library.scan()
        XCTAssertEqual(actual.learning, combined.learning)
        var duplicate = combined.learning
        duplicate.academics.schools = [.init(id: combined.learning.cards[0].id, title: "重复")]
        await expectFailure { _ = try await second.saveLearning(duplicate, from: combined, title: "重复编号") }
    }

    func testPlainAndEncryptedBackupsKeepMediaAndDetectStalePlans() async throws {
        let original = try await seed()
        let old = sandbox.appendingPathComponent("legacy.reviewbackup")
        try await library.export(to: old, includePersonal: true)
        let value = try await withMedia(original)
        let legacy = try await library.previewRestore(from: old)
        XCTAssertTrue(legacy.keepsCurrentLearning)
        let retained = try await library.restore(legacy)
        XCTAssertEqual(retained.learning, value.learning)
        for password in [nil, "sample-only"] as [String?] {
            let source = sandbox.appendingPathComponent(UUID().uuidString + ".reviewbackup")
            try await library.exportBackup(to: source, protection: password.map(BackupProtection.password) ?? .unencrypted)
            let freshRoot = sandbox.appendingPathComponent(UUID().uuidString)
            try FileTree.ensure(freshRoot)
            let clean = Library(root: freshRoot, home: sandbox.appendingPathComponent(UUID().uuidString))
            let preview = try await clean.previewRestore(from: source, password: password)
            XCTAssertTrue(preview.includesLearning)
            let restored = try await clean.restore(preview)
            XCTAssertEqual(restored.learning, value.learning)
            let saved = try await clean.learningMediaURL(value.learning.media[0].id, from: restored)
            XCTAssertTrue(try String(contentsOf: saved, encoding: .utf8).contains("PRIVATE_SAMPLE"))
            let again = try await clean.previewRestore(from: source, password: password)
            var later = restored.learning
            try later.addCard(prompt: "After preview", answer: "Keep this")
            let recent = try await clean.saveLearning(later, from: restored, title: "创建复习卡")
            await expectFailure { _ = try await clean.restore(again) }
            let result = try await clean.scan()
            XCTAssertEqual(result.learning, recent.learning)
            if password == nil {
                let originalURL = source.appendingPathComponent(value.learning.media[0].path)
                try Data("tampered".utf8).write(to: originalURL)
                await expectFailure { _ = try await clean.previewRestore(from: source) }
            }
        }
    }

    func testCrashDuringMultiDomainSaveAndAlteredImport() async throws {
        let base = try await seed()
        await library.interrupt(after: 3)
        await expectFailure { _ = try await self.withMedia(base) }
        let fresh = Library(root: root, home: home)
        let recovered = try await fresh.scan()
        XCTAssertEqual(recovered.learning, LearningRecords())
        XCTAssertNil(recovered.learningIssue)
        XCTAssertTrue(recovered.warnings.contains { $0.contains("被中断") })
        let file = sandbox.appendingPathComponent("test.txt")
        try Data("old".utf8).write(to: file)
        let prepared = try LearningMediaImport.prepare(file)
        try Data("changed".utf8).write(to: file)
        var next = recovered.learning
        next.media = [prepared.media]
        next.classroom.documents = [
            .init(title: "A", kind: .notes, passages: [.init(text: "old")], mediaID: prepared.media.id)
        ]
        await expectFailure {
            _ = try await fresh.saveLearning(next, from: recovered, title: "导入", adding: [prepared])
        }
        let final = try await fresh.scan()
        XCTAssertEqual(final.learning, recovered.learning)
    }

    func testUnknownNestedFieldsAndFutureVersionsBlockDestructiveChangesOnly() async throws {
        let initial = try await seed()
        let value = try await withMedia(initial)
        let index = String(LearningArchive.manifest.dropFirst(8))
        let original = try XCTUnwrap(FileTree.value(index, root: home))
        var metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        metadata["version"] = 2
        let altered = try JSONSerialization.data(withJSONObject: metadata)
        try FileTree.write(altered, path: index, root: home)
        let refused = try await library.scan()
        XCTAssertNotNil(refused.learningIssue)
        XCTAssertFalse(refused.catalog.lessons.isEmpty)
        await expectFailure { _ = try await self.library.saveLearning(.init(), from: value, title: "覆盖") }
        await expectFailure {
            try await self.library.export(to: self.sandbox.appendingPathComponent("broken"), includePersonal: true)
        }
        XCTAssertEqual(try FileTree.value(index, root: home), altered)
        var entries = value.learningArchive.files
        let cardsPath = LearningArchive.directory + "cards.json"
        var cards = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(entries[cardsPath])) as? [[String: Any]])
        cards[0]["unknown"] = "preserve"
        entries[cardsPath] = try JSONSerialization.data(withJSONObject: cards)
        metadata["version"] = 1
        metadata["files"] = entries.filter { $0.key != LearningArchive.manifest }.mapValues(Digest.of)
        entries[LearningArchive.manifest] = try JSONSerialization.data(withJSONObject: metadata)
        XCTAssertThrowsError(try LearningArchive.decode(entries))
        XCTAssertFalse(LearningMedia.validPath("private/learning/media/../../private.json"))
        XCTAssertFalse(LearningArchive.validPath("private/learning/media/bad.mp3"))
    }
}
