import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class VocabularyPageTests: LibraryCase {
    private let rootPath = LearningArchive.directory

    private func fixture(_ count: Int) -> LearningRecords {
        var example = LearningRecords()
        example.english.words = (0..<count).map {
            EnglishWord(term: "term\($0)", meaning: "释义 \($0)", example: "Read term\($0).")
        }
        return example
    }

    func testRevisingOneWordChangesOnlyItsPageAndDoesNotDropNewFeedbackOnAnotherPage() async throws {
        let initial = try await seed()
        var words = fixture(513)
        let last = try XCTUnwrap(words.english.words.last)
        let saved = try await library.saveLearning(words, from: initial, title: "建立三页词表")
        let prior = saved.learningArchive.files
        let first = try XCTUnwrap(prior[rootPath + "english.json"])
        XCTAssertEqual(try LearningArchive.read(first, as: EnglishRecord.self).words.count, 256)
        let page = rootPath + "english-words/0.json"
        let end = rootPath + "english-words/1.json"
        let index = LearningArchive.manifest
        XCTAssertEqual(try LearningArchive.read(XCTUnwrap(prior[end]), as: [EnglishWord].self), [last])
        words.english.words[256].meaning = "修订"
        let edit = try await library.saveLearning(words, from: saved, title: "只改一个释义")
        let changed = edit.learningArchive.files
        XCTAssertEqual(Set(changed.keys.filter { prior[$0] != changed[$0] }), [page, index])
        XCTAssertEqual(try LearningArchive.decode(changed).records, words)
        let other = Library(root: root, home: home)
        let opened = try await other.scan()
        XCTAssertEqual(opened.learning, words)
        var feedback = opened.learning
        try feedback.english.record(
            .init(wordID: last.id, mode: .dictation, correct: true, duration: 4, feedback: .good), for: last)
        let graded = try await other.saveLearning(feedback, from: opened, title: "听写")
        let latest = graded.learningArchive.files
        XCTAssertEqual(
            Set(latest.keys.filter { changed[$0] != latest[$0] }), [rootPath + "english-attempts/0.json", index])
        var stale = words
        stale.english.words[0].meaning = "过期"
        await expectFailure { _ = try await self.library.saveLearning(stale, from: edit, title: "旧窗口") }
        let backup = sandbox.appendingPathComponent("words.reviewbackup")
        try await other.exportBackup(to: backup, protection: .unencrypted)
        let cleared = try await other.saveLearning(.init(), from: graded, title: "清空")
        XCTAssertNil(cleared.learningArchive.files[end])
        let plan = try await other.previewRestore(from: backup)
        let restored = try await other.restore(plan)
        XCTAssertEqual(restored.learning, feedback)
        let undone = try await other.undo(XCTUnwrap(restored.point))
        XCTAssertTrue(undone.learning.english.words.isEmpty)
        XCTAssertNil(undone.learningArchive.files[end])
        let reloaded = try await Library(root: root, home: home).scan()
        XCTAssertNil(reloaded.learningIssue)
        XCTAssertEqual(reloaded.learning, cleared.learning)
    }

    func testInlineWordsSplitOnceOnAnEnglishEditAndRemovingTheTailPreservesThePrefix() throws {
        var words = fixture(257)
        let base = rootPath + "english.json"
        let leaf = rootPath + "english-words/0.json"
        var files: Files = [base: try VaultWire.encode(words.english)]
        files[LearningArchive.manifest] = try JSONSerialization.data(withJSONObject: [
            "version": 1, "revision": UUID().uuidString, "files": files.mapValues(Digest.of),
        ])
        let old = try LearningArchive.decode(files)
        XCTAssertEqual(old.records, words)
        try words.addCard(prompt: "Read", answer: "阅读")
        let other = try old.applying(words, comparedTo: old)
        XCTAssertNil(other.files[leaf])
        XCTAssertEqual(other.files[base], files[base])
        words.english.words[256].meaning = "已更正"
        let paged = try other.applying(words, comparedTo: other)
        XCTAssertNotNil(paged.files[leaf])
        XCTAssertEqual(try LearningArchive.decode(paged.files).records, words)
        words.english.words.removeLast()
        let removed = try paged.applying(words, comparedTo: paged)
        XCTAssertNil(removed.files[leaf])
        XCTAssertEqual(removed.files[base], paged.files[base])
        XCTAssertEqual(try LearningArchive.decode(removed.files, caching: paged).records, words)
    }

    func testRejectsTruncatedAndDuplicatedWordsEvenWhenChecksumsWereRecomputed() throws {
        let words = fixture(257)
        let empty = LearningArchive()
        let archive = try empty.applying(words, comparedTo: empty)
        let leaf = rootPath + "english-words/0.json"
        let manifest = LearningArchive.manifest
        let original = try XCTUnwrap(archive.files[manifest])
        for invalid in [[], [words.english.words[0]], Array(words.english.words.prefix(2))] {
            var files = archive.files
            files[leaf] = try VaultWire.encode(invalid)
            files[manifest] = nil
            var index = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            index["files"] = files.mapValues(Digest.of)
            files[manifest] = try JSONSerialization.data(withJSONObject: index)
            XCTAssertThrowsError(try LearningArchive.decode(files, caching: archive))
            XCTAssertThrowsError(try LearningArchive.decode(files))
        }
    }
}
