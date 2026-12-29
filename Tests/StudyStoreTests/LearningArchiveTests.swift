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
        try records.addCard(
            prompt: "What shall we read?", answer: "The first chapter.",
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
            try await library.exportBackup(
                to: source, protection: password.map(BackupProtection.password) ?? .unencrypted)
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
        var cards = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(entries[cardsPath])) as? [[String: Any]])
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

extension LearningArchiveTests {
    func testRecordUUIDsCannotReplaceBlocksOrEventsAndViceVersa() async throws {
        let initial = try await seed()
        let blockID = try XCTUnwrap(initial.catalog.lessons.first?.blocks.first?.id)
        let event = VaultReviewEvent(subjectID: blockID, role: "block", date: .now, result: .good)
        try await library.recordReview(event)
        for id in [blockID, event.id] {
            var records = initial.learning
            records.academics.schools = [.init(id: id, title: "Synthetic")]
            await expectFailure { _ = try await self.library.saveLearning(records, from: initial, title: "冲突") }
        }
        var value = initial.learning
        let card = try value.addCard(prompt: "Question", answer: "Answer", sourceBlockID: blockID)
        let saved = try await library.saveLearning(value, from: initial, title: "新增卡片")
        await expectFailure { try await self.library.create(.course, title: "冲突", id: card) }
        await expectFailure {
            try await self.library.recordReview(
                .init(id: card, subjectID: blockID, role: "block", date: .now, result: .again))
        }
        let reopened = try await library.scan()
        XCTAssertEqual(reopened.learning, saved.learning)
        XCTAssertNil(reopened.learningIssue)
        XCTAssertEqual(reopened.personal.reviewEvents.count, 1)
    }

    func testExportOriginalCopyRejectsReplacementAndPreservesEveryByte() async throws {
        let empty = try await library.scan()
        let record = try await withMedia(empty)
        let media = try XCTUnwrap(record.learning.media.first)
        let folder = sandbox.appendingPathComponent("private-export")
        try FileTree.ensure(folder)
        let destination = try PrivateStudyExport(folder: folder, excluding: [home, root])
        let file = try await library.exportLearningMedia(media.id, from: record, to: destination)
        XCTAssertEqual(Digest.of(try Data(contentsOf: file)), media.sha256)
        try Data("new".utf8).write(to: file)
        await expectFailure {
            _ = try await self.library.exportLearningMedia(media.id, from: record, to: destination)
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
        let source = try await library.learningMediaURL(media.id, from: record)
        try Data("tampered".utf8).write(to: source)
        await expectFailure { _ = try await self.library.learningMediaURL(media.id, from: record) }
        await expectFailure {
            try await self.library.export(
                to: self.sandbox.appendingPathComponent("must-not-backup"), includePersonal: true)
        }
    }

    func testCourseEditWhileInspectingProposalRejectsTheWholeBatch() async throws {
        let base = try await seed()
        let word = try XCTUnwrap(base.index.search("通勤").first)
        let module = try XCTUnwrap(word.moduleID)
        let block = try XCTUnwrap(word.blockID)
        let context = try StudyCorpus(catalog: base.catalog, classroom: base.learning.classroom)
            .excerpts(scope: .block(block))
        let result = try LocalStudyAssistant.generate(task: .summary, context: context)
        var proposal = base.learning
        try proposal.accept(result, into: .init(), catalog: base.catalog)
        let other = Library(root: root, home: home)
        let previous = try XCTUnwrap(context.sources.first)
        let original = try XCTUnwrap(previous.resolve(in: base.catalog, classroom: base.learning.classroom))
        _ = try await other.edit(
            module: module, block: block, expected: original, text: "Changed from another window")
        await expectFailure { _ = try await self.library.saveLearning(proposal, from: base, title: "保留结果") }
        let current = try await library.scan()
        XCTAssertTrue(current.learning.classroom.results.isEmpty)
        XCTAssertEqual(current.index.search("Changed from another window").first?.id, block)
    }
}

extension LearningArchiveTests {
    func testSearchCachePrioritizesExactTitlesRefreshesAnswersAndKeepsPrivateNotesOutOfModelSources() async throws {
        let base = try await seed()
        let id = try XCTUnwrap(base.index.search("通勤").first?.blockID)
        var note = ProgressEntry()
        note.note = "One local remark NEVER IN MODEL"
        let profile = try await library.record(id, expected: .init(), value: note)
        var records = base.learning
        try records.english.addWord("overlap", meaning: "café")
        let answerID = try records.addCard(prompt: "CAFÉ", answer: "城市里的咖啡馆")
        let snapshot = try await library.saveLearning(records, from: base, title: "添加搜索示例")
        let cache = LearningSearchCache()
        let hits = try await cache.search("Ｃａｆｅ", in: snapshot, personal: profile)
        XCTAssertEqual(hits.first?.id, answerID)
        XCTAssertEqual(hits.first?.target, .card)
        XCTAssertEqual(hits.count, 2)
        let notes = try await cache.search("never in model", in: snapshot, personal: profile)
        XCTAssertEqual(notes.map(\.id), [id])
        XCTAssertEqual(notes.first?.target, .note)
        let corpus = StudyCorpus(catalog: snapshot.catalog, classroom: snapshot.learning.classroom)
        let context = try corpus.excerpts(scope: .block(id))
        XCTAssertFalse(context.sources.contains { $0.excerpt.contains("NEVER IN MODEL") })
        records.cards[0].answer = "A newly edited answer"
        let updated = try await library.saveLearning(records, from: snapshot, title: "修订答案")
        let latest = try await cache.search("newly edited", in: updated, personal: profile)
        XCTAssertEqual(latest.first?.id, answerID)
        let removed = try await cache.search("城市里的", in: updated, personal: profile)
        XCTAssertTrue(removed.isEmpty)
        let otherRoot = sandbox.appendingPathComponent("different")
        try FileTree.ensure(otherRoot)
        let empty = try await Library(root: otherRoot, home: sandbox.appendingPathComponent("other")).scan()
        let other = try await cache.search("newly edited", in: empty, personal: empty.personal)
        XCTAssertTrue(other.isEmpty)
    }

    func testInvalidNumbersDoNotOverwriteAGradeOrExposeEncodingInternals() async throws {
        let base = try await seed()
        var records = base.learning
        var school = AcademicSchool(title: "Synthetic")
        school.bands[0].points = .nan
        records.academics.schools = [school]
        do {
            _ = try await library.saveLearning(records, from: base, title: "保存学校")
            XCTFail("Invalid grade persisted")
        } catch let issue as ContentError {
            XCTAssertTrue(issue.reason.contains("数值"))
        }
        let unchanged = try await library.scan()
        XCTAssertNil(unchanged.learningRevision)
    }
}

extension LearningArchiveTests {
    func testSecondWriterCannotIntroduceOverlappingPrivateAndPublicIDsBetweenScans() async throws {
        let before = try await library.scan()
        let shared = UUID()
        let other = Library(root: root, home: home)
        _ = try await other.create(.course, title: "Shared", id: shared)
        var workspace = before.learning
        workspace.academics.schools = [.init(id: shared, title: "Private")]
        await expectFailure {
            _ = try await self.library.saveLearning(workspace, from: before, title: "创建学校")
        }
        let reopened = try await Library(root: root, home: home).scan()
        XCTAssertNil(reopened.learningIssue)
        XCTAssertTrue(reopened.learning.academics.schools.isEmpty)
        XCTAssertEqual(reopened.catalog.courses.map(\.id), [shared])
    }

    func testRecoveringPrivateIDAfterNewCourseReusesItFailsAtBothPreviewAndCommit() async throws {
        let empty = try await library.scan()
        let id = UUID()
        var data = empty.learning
        data.academics.schools = [.init(id: id, title: "Private")]
        let saved = try await library.saveLearning(data, from: empty, title: "保存学校")
        let deleted = try await library.saveLearning(empty.learning, from: saved, title: "移除学校")
        let point = try XCTUnwrap(deleted.point)
        let preview = try await library.previewUndo(point)
        _ = try await library.create(.course, title: "Shared", id: id)
        await expectFailure { _ = try await self.library.previewUndo(point) }
        await expectFailure { _ = try await self.library.undo(preview) }
        await expectFailure { _ = try await self.library.undo(point) }
        let safe = try await library.scan()
        XCTAssertNil(safe.learningIssue)
        XCTAssertTrue(safe.learning.academics.schools.isEmpty)
        XCTAssertEqual(safe.catalog.courses.map(\.id), [id])
    }
}

extension LearningArchiveTests {
    func testEditingTextCannotEraseFeedbackCapturedInAnotherWindowOrReassignPrivateIDs() async throws {
        let empty = try await library.scan()
        var records = empty.learning
        let id = try records.addCard(prompt: "Question", answer: "First")
        let first = try await library.saveLearning(records, from: empty, title: "保存问题")
        var stale = records
        stale.cards[0].answer = "Second"
        try records.cards[0].review(.good)
        let reviewed = try await library.saveLearning(records, from: first, title: "保存反馈")
        await expectFailure {
            _ = try await self.library.saveLearning(stale, from: reviewed, title: "过期编辑")
        }
        var note = ProgressEntry()
        note.note = "Unrelated"
        let other = Library(root: root, home: home)
        await expectFailure { _ = try await other.record(id, expected: .init(), value: note) }
        let after = try await library.scan()
        XCTAssertEqual(after.learning, reviewed.learning)
        XCTAssertNil(after.learningIssue)
        XCTAssertTrue(after.personal.entry(id).note.isEmpty)
        XCTAssertEqual(after.learning.cards.first?.reviews.count, 1)
    }
}

extension LearningArchiveTests {
    func testFoldedSearchUsesTheSameSpellingRulesBeforeAndAfterItsSizeLimit() throws {
        var records = LearningRecords()
        let short = try records.addCard(prompt: "Brief", answer: "Cafe\u{301} XL")
        let long = try records.addCard(prompt: "Long", answer: String(repeating: "甲", count: 4200) + "ＣＡＦÉ XL")
        let index = try LearningIndex(records: records)
        XCTAssertEqual(try index.search("cafe xl", limit: 10).map(\.id), [short, long])
        XCTAssertTrue(try index.search("Cafe\0", limit: 10).isEmpty)
        XCTAssertEqual(try index.search("ＣＡＦＥ", limit: 1).count, 1)
        XCTAssertTrue(try index.search("甲", limit: 0).isEmpty)
    }
}
