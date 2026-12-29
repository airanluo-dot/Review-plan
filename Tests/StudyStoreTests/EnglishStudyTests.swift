import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class EnglishStudyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private let day: TimeInterval = 86_400

    func testAdaptiveProjectionKeepsWireFormatAndValidatesDuplicates() throws {
        let id = UUID()
        func event(_ day: Double, _ grade: VaultReviewEvent.Result) -> VaultReviewEvent {
            .init(subjectID: id, role: "block", date: start.addingTimeInterval(self.day * day), result: grade)
        }
        let first = event(0, .good), second = event(2, .easy), early = event(2.01, .easy)
        let late = event(12, .easy)
        let practice = [first, second, late]
        let adaptive = try XCTUnwrap(ReviewMemory.project(practice)[id])
        let repeated = try XCTUnwrap(ReviewMemory.project([early, second, first, early])[id])
        XCTAssertEqual(try ReviewMemory.project([late, first, late, second])[id], adaptive)
        XCTAssertEqual(adaptive.attempts, 3)
        XCTAssertGreaterThan(adaptive.intervalDays, repeated.intervalDays)
        XCTAssertEqual(repeated.streak, 2)
        XCTAssertLessThan(adaptive.recallEstimate(at: adaptive.due), adaptive.recallEstimate(at: late.date))
        let forgotten = try XCTUnwrap(ReviewMemory.project(practice + [event(30, .again)])[id])
        XCTAssertEqual(forgotten.intervalDays, 1)
        XCTAssertEqual(forgotten.lapses, 1)
        XCTAssertEqual(forgotten.streak, 0)
        let hard = try XCTUnwrap(ReviewMemory.project(practice + [event(30, .hard)])[id])
        XCTAssertLessThan(hard.intervalDays, adaptive.intervalDays)
        let old = try JSONEncoder().encode(first)
        XCTAssertEqual(try JSONDecoder().decode(VaultReviewEvent.self, from: old), first)
        XCTAssertEqual(VaultReviewEvent.scheduleVersion, 1)
        XCTAssertEqual(try VaultReviewEvent.schedules(practice)[id], late.date.addingTimeInterval(18 * day))
        let duplicate = VaultReviewEvent(id: first.id, subjectID: id, role: "block", date: start, result: .hard)
        XCTAssertThrowsError(try ReviewMemory.project([duplicate, first]))
        XCTAssertThrowsError(
            try ReviewMemory.project([
                .init(id: id, subjectID: id, role: "block", date: start, result: .easy)
            ]))
        XCTAssertThrowsError(try ReviewMemory.project([event(.infinity, .good)]))
        let oldHistory = (0..<100).map { event(Double($0) * 400, .easy) }
        XCTAssertEqual(try ReviewMemory.project(oldHistory)[id]?.intervalDays, 365)
    }

    func testExtractionGroupsInflectionsPhrasesAndRealContexts() throws {
        let block = UUID()
        let input = """
            I studied research methods. I study in the library.
            We look forward to the next lesson. A student ran home.
            Public transport is important during rush hour.
            Green bridges help. Green bridges last.
            """
        let result = try EnglishExtractor.extract(
            from: input, source: .init(blockID: block, date: start))
        let groups = Dictionary(grouping: result, by: \.word.term)
        XCTAssertTrue(groups.values.allSatisfy { $0.count == 1 })
        let word = try XCTUnwrap(groups["study"]?.first)
        XCTAssertEqual(word.frequency, 2)
        XCTAssertEqual(word.word.sources.first?.blockID, block)
        XCTAssertEqual(word.word.date, start)
        XCTAssertTrue(word.word.forms.contains("studied"))
        XCTAssertTrue(word.word.example.contains("studied"))
        XCTAssertEqual(groups["look forward to"]?.first?.word.part, .phrase)
        XCTAssertEqual(groups["rush hour"]?.first?.word.meaning, "交通高峰期")
        XCTAssertTrue(groups["public transport"]?.first?.isPhrase == true)
        XCTAssertNotNil(groups["green bridges"])
        XCTAssertNil(groups["i"])
        XCTAssertNil(groups["to"])
        XCTAssertEqual(groups["run"]?.first?.word.forms, ["ran"])
        XCTAssertEqual(EnglishExtractor.lemma("running"), "run")
        XCTAssertEqual(EnglishExtractor.lemma("children"), "child")
        XCTAssertEqual(EnglishExtractor.lemma("analysis"), "analysis")
        XCTAssertEqual(EnglishExtractor.lemma("studies"), "study")
        XCTAssertEqual(try EnglishExtractor.extract(from: "英语，2024。").count, 0)
        XCTAssertTrue(try EnglishExtractor.extract(from: input, limit: 0).isEmpty)
        XCTAssertThrowsError(try EnglishExtractor.extract(from: "\u{0}"))
        let rich = EnglishLexicon.enrich(.init(term: "prediction"))
        XCTAssertEqual([rich.prefix, rich.stem, rich.suffix], ["pre", "dict", "ion"])
        XCTAssertTrue(EnglishLexicon.enrich(.init(term: "syllabify")).meaning.isEmpty)
    }

    func testMergingNeverReassignsHistoryOrDiscardsExistingDefinition() throws {
        var record = EnglishRecord()
        let block = UUID()
        let id = try record.addWord(
            "   Rush hour ", meaning: "高峰时段", example: "It is rush hour.",
            sourceBlockID: block, topics: ["旅行"], date: start)
        let other = try record.addWord(
            "RUSH  HOUR", meaning: "另一份说明", example: "We missed rush hour.",
            sourceBlockID: UUID(), topics: ["旅行", "交通"])
        XCTAssertEqual(other, id)
        XCTAssertEqual(record.words.count, 1)
        XCTAssertEqual(record.words[0].meaning, "高峰时段")
        XCTAssertEqual(record.words[0].sources.count, 2)
        XCTAssertEqual(record.words[0].topics, ["旅行", "交通"])
        let original = record.words[0]
        let drill = try XCTUnwrap(EnglishDrill.make(.spelling, words: [original]).first)
        let answer = try drill.score(response: "Rush     Hour", elapsed: 4, at: start)
        try record.record(answer, for: original)
        try record.record(answer, for: original)
        XCTAssertEqual(record.attempts, [answer])
        XCTAssertTrue(record.blockPractice().isEmpty)
        XCTAssertEqual(try record.firstDue(personal: .init()), start.addingTimeInterval(2 * day))
        var changed = original
        changed.meaning = "新释义"
        try record.store(changed, replacing: original, in: \.words)
        XCTAssertThrowsError(try record.store(original, replacing: original, in: \.words))
        XCTAssertThrowsError(try record.record(drill.score(response: "wrong", elapsed: 3), for: original))
        let before = record
        XCTAssertThrowsError(try record.importWords([.init(term: "next"), .init(term: "  ")]))
        XCTAssertEqual(record, before)
        XCTAssertThrowsError(try record.addWord("纯中文"))
        try record.validate()
        XCTAssertEqual(try JSONDecoder().decode(EnglishRecord.self, from: JSONEncoder().encode(record)), record)
        record.words.append(.init(term: "rush hour"))
        XCTAssertThrowsError(try record.validate())
        record.words.removeAll()
        XCTAssertThrowsError(try record.validate())
    }

    func testDedicatedVocabularyAndPrivateTrainingShareOneScheduleWithoutPublishing() throws {
        let original = UUID()
        let incoming = try XCTUnwrap(
            EnglishExtractor.vocabularyBlock(
                "**rush hour** /ˈrʌʃ aʊə/ · 名词，交通高峰期\n\nWe avoid the rush hour.",
                source: .init(blockID: original, date: start)))
        XCTAssertEqual(incoming.part, .noun)
        XCTAssertEqual(incoming.phonetic, "/ˈrʌʃ aʊə/")
        XCTAssertEqual(incoming.example, "We avoid the rush hour.")
        XCTAssertEqual(incoming.meaning, "交通高峰期")
        XCTAssertEqual(incoming.reviewBlockID, original)
        var personal = Personal()
        try personal.mergeReviewEvents([.init(subjectID: original, role: "block", date: start, result: .good)])
        var book = EnglishRecord()
        try book.importWords([incoming])
        let word = try XCTUnwrap(book.words.first)
        let quiz = try XCTUnwrap(EnglishDrill.make(.meaning, words: [word]).first)
        let attempt = try quiz.score(feedback: .again, elapsed: 6, at: start.addingTimeInterval(2 * day))
        try book.record(attempt, for: word)
        let state = try XCTUnwrap(book.memory(personal: personal)[word.id])
        XCTAssertEqual(state.attempts, 2)
        XCTAssertEqual(state.lapses, 1)
        XCTAssertEqual(state.due, start.addingTimeInterval(3 * day))
        let combined = personal.reviews(for: original) + book.blockPractice(original)
        XCTAssertEqual(state, try ReviewMemory.project(combined)[original])
        XCTAssertEqual(personal.reviewEvents.count, 1)
        XCTAssertEqual(book.blockPractice(UUID()), [])
        book.words[0].archived = true
        XCTAssertEqual(book.blockPractice(original), [])
        XCTAssertNil(try book.firstDue(personal: personal))
        XCTAssertEqual(book.attempts, [attempt])
        XCTAssertFalse(try personal.encoded().contains(Data(attempt.id.uuidString.lowercased().utf8)))
        try book.validate()
    }

    func testNetworkFindsReverseLinksAndAvoidsDuplicatingSynonyms() throws {
        var first = EnglishLexicon.enrich(.init(term: "easy"))
        var second = EnglishLexicon.enrich(.init(term: "difficult"))
        let third = EnglishWord(term: "sample")
        first.related = [third.id]
        second.antonyms = ["easy"]
        let graph = try EnglishNetwork(words: [first, second, third])
        XCTAssertEqual(graph.neighbors(of: first.id).map(\.relation), [.related, .antonym])
        XCTAssertEqual(graph.neighbors(of: second.id).map(\.id), [first.id])
        XCTAssertEqual(graph.neighbors(of: third.id).map(\.id), [first.id])
        let root = EnglishLexicon.enrich(.init(term: "predict"))
        let derivative = EnglishLexicon.enrich(.init(term: "predictable"))
        let family = try EnglishNetwork(words: [root, derivative])
        XCTAssertEqual(family.neighbors(of: root.id).first?.id, derivative.id)
        XCTAssertEqual(family.neighbors(of: derivative.id).first?.id, root.id)
    }
}

extension EnglishStudyTests {
    func testClassroomWordsBatchDeduplicatesAtSourceWithoutPartialSaves() throws {
        var records = LearningRecords()
        let passage = StudyPassage(text: "Study and review.")
        let document = ClassroomDocument(title: "合成课堂", kind: .notes, passages: [passage])
        records.classroom.documents = [document]
        let source = StudyCitation(
            source: .passage(document: document.id, id: passage.id), title: "课堂", excerpt: passage.text)
        let first = try records.english.addWord("study", meaning: "学习")
        let items: [StudySuggestion] = [
            .init(kind: .word, prompt: "Study", answer: "研究", explanation: passage.text, citations: [source]),
            .init(kind: .word, prompt: "review", answer: "复习", explanation: "Review.", citations: [source]),
            .init(kind: .word, prompt: " REVIEW ", answer: "", explanation: passage.text, citations: [source]),
        ]
        let catalog = try Catalog(files: [:])
        try records.accept(.init(task: .vocabulary, suggestions: items), into: .init(), catalog: catalog)
        XCTAssertEqual(records.english.words.count, 2)
        XCTAssertEqual(records.english.words[0].id, first)
        XCTAssertEqual(records.english.words[0].meaning, "学习")
        XCTAssertEqual(records.english.words[0].sources.first?.documentID, document.id)
        XCTAssertEqual(records.english.words[0].sources.first?.documentPassageID, passage.id)
        XCTAssertEqual(records.english.words[1].sources.count, 2)
        let prior = records
        let invalid: [StudySuggestion] = [
            .init(kind: .word, prompt: "new", citations: [source]),
            .init(kind: .word, prompt: "123", citations: [source]),
        ]
        XCTAssertThrowsError(
            try records.accept(
                .init(task: .vocabulary, suggestions: invalid),
                into: .init(), catalog: catalog))
        XCTAssertEqual(prior, records)
    }
}

extension EnglishStudyTests {
    func testDocumentAndRecordingExtractionKeepPerOccurrenceOrigins() throws {
        let chunks = [
            StudyPassage(text: "We commute by tram.", page: 2),
            StudyPassage(text: "We commute by bicycle.", page: 3),
        ]
        let document = ClassroomDocument(title: "合成讲义", kind: .pdf, passages: chunks)
        let entries = try EnglishExtractor.extract(from: document)
        let word = try XCTUnwrap(entries.first { $0.word.term == "commute" })
        XCTAssertEqual(word.frequency, 2)
        XCTAssertEqual(word.word.sources.map(\.documentPassageID), chunks.map { Optional($0.id) })
        XCTAssertTrue(word.word.sources.allSatisfy { $0.documentID == document.id })
        var track = EnglishTrack(mediaID: UUID(), title: "合成精听", duration: 9.5)
        track.cues = [
            .init(start: 0, end: 5, text: chunks[0].text),
            .init(start: 5, end: 9.5, text: chunks[1].text),
        ]
        let audio = try EnglishExtractor.extract(from: track)
        let repeated = try XCTUnwrap(audio.first { $0.word.term == "commute" })
        XCTAssertEqual(repeated.word.sources.map(\.cueID), track.cues.map { Optional($0.id) })
        var record = EnglishRecord()
        _ = try record.importWords([word.word, repeated.word])
        XCTAssertEqual(record.words.count, 1)
        XCTAssertEqual(record.words[0].sources.count, 4)
        try record.validate()
        record.words[0].sources[0].documentID = nil
        XCTAssertThrowsError(try record.validate())
    }
}

extension EnglishStudyTests {
    func testAuthoredHeadwordTakesPriorityAndSimultaneousEventsHaveAStableOrder() throws {
        let subject = UUID()
        let authored = try XCTUnwrap(
            EnglishExtractor.vocabularyBlock(
                "**review** /rɪˈvjuː/ · 动词，复习本课\nReview our lesson.",
                source: .init(blockID: subject, date: start)))
        let incidental = try XCTUnwrap(
            EnglishExtractor.extract(
                from: "Review the notes.", source: .init(blockID: UUID())
            ).first { $0.word.key == "review" })
        var mixed = incidental
        mixed.merge(.init(word: authored))
        XCTAssertEqual(mixed.word.reviewBlockID, subject)
        XCTAssertEqual(mixed.word.meaning, "复习本课")
        XCTAssertEqual(mixed.word.sources.count, 2)
        let first = VaultReviewEvent(
            id: try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001")),
            subjectID: subject, role: "block", date: start, result: .easy)
        let second = VaultReviewEvent(
            id: try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000002")),
            subjectID: subject, role: "block", date: start, result: .again)
        let sorted = try ReviewMemory.project([first, second])
        let reverse = try ReviewMemory.project([second, first, second])
        XCTAssertEqual(sorted, reverse)
        XCTAssertEqual(sorted[subject]?.lastResult, .again)
        XCTAssertEqual(sorted[subject]?.attempts, 2)
    }
}
