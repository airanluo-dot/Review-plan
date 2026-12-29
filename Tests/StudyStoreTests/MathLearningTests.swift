import Foundation
import StudyMath
import StudyStore
import XCTest

final class MathLearningTests: XCTestCase {
    func testGeneratedQuestionsHaveValidMathAndCompleteVariants() throws {
        struct Seeded: RandomNumberGenerator {
            var seed: UInt64 = 0x5A0C
            mutating func next() -> UInt64 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return seed
            }
        }
        var rng = Seeded()
        let source = UUID()
        for family in MathFamily.allCases {
            var prompts = Set<String>()
            for _ in 0..<25 {
                let item = MathPractice.generate(family, sourceBlockID: source, using: &rng)
                XCTAssertEqual(item.sourceBlockID, source)
                XCTAssertEqual(item.family, family)
                XCTAssertNoThrow(try item.validate())
                XCTAssertTrue(MathSyntax.diagnostics(in: item.prompt).isEmpty, item.prompt)
                XCTAssertTrue(MathSyntax.diagnostics(in: item.explanation).isEmpty, item.explanation)
                XCTAssertGreaterThanOrEqual(item.explanation.split(separator: "\n").count, 2)
                prompts.insert(item.prompt)
            }
            XCTAssertGreaterThan(prompts.count, 10)
        }
        let sample = try MathPractice.paper(count: 25, bank: [], families: MathFamily.allCases)
        XCTAssertEqual(Set(sample.map(\.prompt)).count, 25)
        XCTAssertThrowsError(try MathPractice.paper(count: 2, bank: [sample[0], sample[0]], families: []))
        XCTAssertThrowsError(try MathPractice.paper(count: 0, bank: [], families: []))
        XCTAssertThrowsError(try MathPractice.paper(count: 101, bank: sample, families: [.vertex]))
    }

    func testTimedPaperRejectsLateEditsAndRetainsSnapshotsAndPendingGrades() throws {
        var record = MathRecord()
        let id = try record.addProblem(prompt: "求证", answer: "原答案", explanation: "第一版")
        let start = Date(timeIntervalSinceReferenceDate: 100_000)
        let item = MathPractice.generate(.quadratic)
        let blank = MathPractice.generate(.logarithm)
        var exam = try MathPaper(title: "模拟考", problems: record.problems + [item, blank], start: start, minutes: 2)
        try record.savePaper(exam, replacing: nil)
        let initial = exam
        try exam.answer(id, text: "需要核对的步骤", at: start)
        try exam.answer(item.id, text: item.answer, at: start + 119.9)
        XCTAssertThrowsError(try exam.answer(item.id, text: "不能改写", at: start + 120))
        try exam.submit(at: start + 400) { p, text in p.id == id ? nil : p.answer == text }
        XCTAssertEqual(exam.submitted, start + 120)
        XCTAssertEqual(exam.pendingCount, 1)
        XCTAssertNil(exam.score)
        try record.savePaper(exam, replacing: initial)
        XCTAssertEqual(record.mistakes.map(\.problem.id), [blank.id])
        XCTAssertThrowsError(try record.savePaper(initial, replacing: initial))
        XCTAssertThrowsError(try exam.submit { _, _ in true })
        XCTAssertThrowsError(try exam.mark(item.id, correct: false))
        let prior = exam
        try exam.mark(id, correct: false)
        try record.savePaper(exam, replacing: prior)
        XCTAssertEqual(try XCTUnwrap(exam.score), 100.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(record.mistakes.map(\.problem.id), [blank.id, id])
        record.problems[0].answer = "订正"
        XCTAssertEqual(record.papers.first?.responses.first?.problem.answer, "原答案")
        record.mistakes[0].steps.append(MathWorkStep(markdown: "先检查真数。"))
        try record.validate()
        XCTAssertEqual(try JSONDecoder().decode(MathRecord.self, from: JSONEncoder().encode(record)), record)
        XCTAssertEqual(
            record.searchItems.first { $0.matches("真数") && $0.title.contains("错题") }?.id, record.mistakes[0].id)
    }

    func testInvalidRecordsAndAliasesFailBeforePersistence() throws {
        var record = MathRecord()
        XCTAssertThrowsError(try record.addProblem(prompt: "", answer: "2", explanation: ""))
        let id = try record.addProblem(prompt: "1+1", answer: "2", explanation: "")
        let problem = record.problems[0]
        XCTAssertThrowsError(try MathPaper(title: "测试", problems: [problem, problem]))
        XCTAssertThrowsError(try MathPaper(title: "测试", problems: [problem], minutes: 0))
        record.sheets.append(MathSheet(id: id, title: "重复", source: "1+1"))
        XCTAssertThrowsError(try record.validate())
        record.sheets = []
        var note = MathMistake(problem: problem)
        let step = MathWorkStep(markdown: "先化简")
        note.steps = [step, step]
        record.mistakes.append(note)
        XCTAssertThrowsError(try record.validate())
        note.steps = [step]
        record.mistakes = [note]
        try record.validate()
        XCTAssertEqual(record.recordIDs.count, 3)
        XCTAssertThrowsError(try record.store(note, replacing: nil, in: \.mistakes))
    }
}
