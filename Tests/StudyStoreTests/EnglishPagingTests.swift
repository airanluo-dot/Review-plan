import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class EnglishPagingTests: LibraryCase {
    private let paths = LearningArchive.directory

    private func fixture(_ count: Int) throws -> LearningRecords {
        var value = LearningRecords()
        let wordID = try value.english.addWord("run", meaning: "跑")
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        for i in 0..<count {
            let date = start.addingTimeInterval(Double(i) * 75)
            value.english.attempts.append(
                .init(
                    wordID: wordID, date: date, mode: .dictation, correct: true, duration: 6, feedback: .good))
            value.academics.focus.append(
                .init(
                    courseID: nil, title: "专注", startedAt: date, endedAt: date.addingTimeInterval(6)))
            try value.addCard(prompt: "Question \(i)", answer: "Answer \(i)")
        }
        return value
    }

    func testAppendingAcrossBoundariesOnlyChangesTheAffectedPagesAndDetectsStaleMetadata() async throws {
        let base = try await seed()
        let data = try fixture(256)
        let first = try await library.saveLearning(data, from: base, title: "建立词库")
        let paths = LearningArchive.directory
        let old = first.learningArchive.files
        XCTAssertNotNil(old[paths + "english-attempts/0.json"])
        XCTAssertNil(old[paths + "english-attempts/1.json"])
        XCTAssertNotNil(old[paths + "academic-focus/0.json"])
        XCTAssertNil(old[paths + "private-cards/0.json"])
        var more = data
        let word = try XCTUnwrap(data.english.words.first)
        let practice = EnglishAttempt(
            wordID: word.id, mode: .spelling, correct: false, duration: 7, feedback: .again)
        try more.english.record(practice, for: word)
        more.academics.recordActivity(
            id: practice.id, title: "拼写", startedAt: practice.date.addingTimeInterval(-7),
            endedAt: practice.date, origin: .english)
        try more.addCard(prompt: "Extra", answer: "练习")
        let second = try await library.saveLearning(more, from: first, title: "跨页")
        let new = second.learningArchive.files
        let changed = Set(new.keys.filter { new[$0] != old[$0] })
        XCTAssertEqual(
            changed,
            [
                LearningArchive.manifest, paths + "english-attempts/1.json", paths + "academic-focus/1.json",
                paths + "private-cards/0.json",
            ])
        XCTAssertEqual(try LearningArchive.decode(new).records, more)
        XCTAssertEqual(try LearningArchive.decode(new, caching: first.learningArchive).records, more)
        let independent = try await Library(root: root, home: home).scan()
        XCTAssertEqual(independent.learning, more)

        var stale = data
        stale.english.words[0].meaning = "不要覆盖其他窗口的练习"
        await expectFailure { _ = try await self.library.saveLearning(stale, from: first, title: "旧释义") }
        var unrelated = data
        try unrelated.math.addProblem(prompt: "1+1", answer: "2", explanation: "加法")
        let merged = try await library.saveLearning(unrelated, from: first, title: "独立数学编辑")
        XCTAssertEqual(merged.learning.english, more.english)
        XCTAssertEqual(merged.learning.academics, more.academics)
        XCTAssertEqual(merged.learning.cards, more.cards)
        var change = merged.learning
        try change.cards[256].review(.hard)
        let graded = try await library.saveLearning(change, from: merged, title: "复习尾页")
        XCTAssertEqual(graded.learningArchive.files[paths + "cards.json"], new[paths + "cards.json"])
        let undone = try await library.undo(XCTUnwrap(graded.point))
        XCTAssertEqual(undone.learning, merged.learning)
        let removed = try await library.saveLearning(.init(), from: undone, title: "清空私人学习记录")
        XCTAssertEqual(removed.learning, LearningRecords())
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertNil(reopened.learningIssue)
        XCTAssertNotNil(reopened.learningRevision)
        XCTAssertFalse(reopened.learningArchive.files.keys.contains { $0.contains("-attempts/") })
        let restored = try await library.undo(XCTUnwrap(removed.point))
        XCTAssertEqual(restored.learning, merged.learning)
    }

    func testLegacyInlineHistoryMigratesOnlyOnAnActualEditAndKeepsIdentity() throws {
        let old = try fixture(257)
        var files: Files = [
            paths + "english.json": try VaultWire.encode(old.english),
            paths + "academics.json": try VaultWire.encode(old.academics),
            paths + "cards.json": try VaultWire.encode(old.cards),
        ]
        files[LearningArchive.manifest] = try JSONSerialization.data(withJSONObject: [
            "version": 1, "revision": UUID().uuidString, "files": files.mapValues(Digest.of),
        ])
        let archive = try LearningArchive.decode(files)
        XCTAssertEqual(archive.records, old)
        XCTAssertEqual(try archive.applying(old, comparedTo: archive).files, files)
        var other = old
        try other.math.addProblem(prompt: "2+3", answer: "5", explanation: "加法")
        let unchanged = try archive.applying(other, comparedTo: archive)
        XCTAssertEqual(unchanged.files[paths + "english.json"], files[paths + "english.json"])
        XCTAssertNil(unchanged.files[paths + "academic-focus/0.json"])
        var revised = other
        revised.english.words[0].meaning = "跑步"
        revised.academics.focus[2].title = "已修改"
        revised.cards[2].prompt = "Edited"
        let migrated = try unchanged.applying(revised, comparedTo: unchanged)
        XCTAssertEqual(try LearningArchive.decode(migrated.files).records, revised)
        XCTAssertNotNil(migrated.files[paths + "english-attempts/1.json"])
        XCTAssertNotNil(migrated.files[paths + "academic-focus/1.json"])
        XCTAssertNotNil(migrated.files[paths + "private-cards/0.json"])
        let primary = try XCTUnwrap(migrated.files[paths + "english.json"])
        XCTAssertTrue(try JSONDecoder().decode(EnglishRecord.self, from: primary).attempts.isEmpty)
    }

    func testMissingOversizedDuplicatedOrUnknownPagesCannotReplaceAValidSnapshot() throws {
        let empty = LearningArchive()
        let old = try fixture(257)
        let archive = try empty.applying(old, comparedTo: empty)
        let key = paths + "english-attempts/0.json"
        let tail = paths + "english-attempts/1.json"
        for path in [
            paths + "english-attempts/00.json", paths + "english-attempts/-1.json",
            paths + "english-attempts/4096.json", paths + "english-attempts/../cards.json",
            paths + "academic-focus/999999999999999999999999999999.json", paths + "private-cards/0.JSON",
        ] {
            XCTAssertFalse(LearningArchive.validPath(path))
        }
        let raw = try XCTUnwrap(archive.files[LearningArchive.manifest])
        func modified(_ edit: (inout Files, inout [String: Int]) throws -> Void) throws -> Files {
            var files = archive.files
            files[LearningArchive.manifest] = nil
            var index = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            var counts = try XCTUnwrap(index["historyCounts"] as? [String: Int])
            try edit(&files, &counts)
            index["historyCounts"] = counts
            index["files"] = files.mapValues(Digest.of)
            files[LearningArchive.manifest] = try JSONSerialization.data(withJSONObject: index)
            return files
        }
        for files in [
            try modified { values, _ in values[key] = nil },
            try modified { values, _ in values[tail] = values[key] },
            try modified { values, _ in values[tail] = Data("[]".utf8) },
            try modified { _, counts in counts["english-attempts"] = Int.max },
            try modified { _, counts in counts["academic-focus"] = -1 },
            try modified { _, counts in counts["private-cards"] = 256 },
            try modified { _, counts in counts["unrecognized"] = 257 },
            try modified { values, _ in values[self.paths + "english.json"] = try VaultWire.encode(old.english) },
            try modified { values, _ in values[tail] = try VaultWire.encode([old.english.attempts[0]]) },
        ] {
            XCTAssertThrowsError(try LearningArchive.decode(files, caching: archive))
        }
        var malformed = archive.files
        malformed[tail] = Data("[]".utf8)
        XCTAssertThrowsError(try LearningArchive.decode(malformed, caching: archive))
    }

    func testHistorySurvivesBackupRestoreAndInterruptedRemovalButOrphansFailClosed() async throws {
        let initial = try await seed()
        let expected = try fixture(257)
        let made = try await library.saveLearning(expected, from: initial, title: "私人历史")
        let backup = sandbox.appendingPathComponent("history.reviewbackup")
        try await library.exportBackup(to: backup, protection: .password("synthetic-test"))
        let otherRoot = sandbox.appendingPathComponent("clean")
        try FileTree.ensure(otherRoot)
        let clean = Library(root: otherRoot, home: sandbox.appendingPathComponent("other-home"))
        let plan = try await clean.previewRestore(from: backup, password: "synthetic-test")
        let restored = try await clean.restore(plan)
        XCTAssertEqual(restored.learning, expected)
        await library.interrupt(after: 3)
        await expectFailure { _ = try await self.library.saveLearning(.init(), from: made, title: "中断测试") }
        let reopened = Library(root: root, home: home)
        let recovered = try await reopened.scan()
        XCTAssertNil(recovered.learningIssue)
        XCTAssertEqual(recovered.learning, expected)
        let path = "learning/academic-focus/2.json"
        try FileTree.write(Data("[]".utf8), path: path, root: home)
        let broken = try await reopened.scan()
        XCTAssertNotNil(broken.learningIssue)
        XCTAssertFalse(broken.catalog.lessons.isEmpty)
        await expectFailure { _ = try await reopened.saveLearning(.init(), from: recovered, title: "不可覆盖") }
        XCTAssertEqual(try FileTree.value(path, root: home), Data("[]".utf8))
    }
}
