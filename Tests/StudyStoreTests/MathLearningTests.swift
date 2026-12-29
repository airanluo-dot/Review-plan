import Foundation
import StudyMath
import XCTest

@testable import StudyStore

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

extension MathLearningTests {
    /// Check the actual displayed formula, not just the metadata used to
    /// generate it. Signs, negative substitutions and domain guards matter.
    func testEachTemplateSolvesItsPrintedQuestion() throws {
        struct Seeded: RandomNumberGenerator {
            var value: UInt64 = 0x1405_0A42
            mutating func next() -> UInt64 {
                value = 2862933555777941757 &* value &+ 3037000493
                return value
            }
        }
        var generator = Seeded()
        for family in MathFamily.allCases {
            for _ in 0..<32 {
                let item = MathPractice.generate(family, using: &generator)
                let forms = MathSyntax.expressions(in: item.prompt)
                let expression = try XCTUnwrap(forms.first)
                let expected = item.answer.split(separator: ",").compactMap { Double($0) }
                let first = try XCTUnwrap(expected.first)
                switch family {
                case .linear, .quadratic, .radical, .exponential:
                    guard case .equation(let left, let right) = try FormulaCalculation(expression) else {
                        return XCTFail(expression)
                    }
                    for x in expected {
                        let lhs = try left.evaluate(at: x)
                        let rhs = try right.evaluate(at: x)
                        XCTAssertEqual(lhs.exact, rhs.exact, item.prompt)
                        XCTAssertNotNil(lhs.exact)
                    }
                    guard case .finite(let roots) = try left.bind().solve(right.bind()) else {
                        return XCTFail("Generated solution set missing: \(expression)")
                    }
                    XCTAssertEqual(roots.map(\.value), expected.sorted(), item.prompt)
                case .polynomial:
                    let components = expression.components(separatedBy: "=")
                    let polynomial = try XCTUnwrap(components.last)
                    guard case .expression(let input) = try FormulaCalculation(polynomial),
                        case .expression(let divisor) = try FormulaCalculation(forms[1]),
                        case .finite(let zeros) = try divisor.bind().solve()
                    else { return XCTFail(item.prompt) }
                    XCTAssertEqual(try input.evaluate(at: zeros[0].value).value, first, item.prompt)
                case .rational:
                    guard case .expression(let f) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    XCTAssertNil(try f.bind().sample(first))
                    let poles = try f.bind().profile(in: -40...40).breaks.filter { $0.kind == .pole }
                    XCTAssertEqual(poles.map(\.x), expected)
                case .trigonometric, .logarithm:
                    guard case .expression(let f) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    XCTAssertEqual(try f.evaluate().exactText, item.answer, item.prompt)
                case .piecewise:
                    guard case .expression(let f) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    let point = try XCTUnwrap(Double(forms[1].dropFirst(2).dropLast()))
                    XCTAssertEqual(try f.evaluate(at: point).value, first, item.prompt)
                case .determinant:
                    guard case .matrix(let matrix, true) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    XCTAssertEqual(try matrix.elimination().determinant.description, item.answer, item.prompt)
                case .realRootCount:
                    guard case .equation(let lhs, let rhs) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    switch try lhs.bind().solve(rhs.bind()) {
                    case .none: XCTAssertEqual(first, 0)
                    case .finite(let roots): XCTAssertEqual(Double(roots.count), first)
                    default: XCTFail(item.prompt)
                    }
                case .domainEndpoint, .rationalRange:
                    guard case .expression(let f) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    let profile = try f.bind().profile(in: -20...20)
                    if family == .domainEndpoint {
                        XCTAssertEqual(profile.domain, "[\(item.answer), +∞)")
                    } else {
                        XCTAssertEqual(profile.range, "ℝ ∖ {\(item.answer)}")
                    }
                case .composition:
                    guard case .expression(let outer) = try FormulaCalculation(expression),
                        case .expression(let inner) = try FormulaCalculation(String(forms[1].dropFirst(5)))
                    else { return XCTFail(item.prompt) }
                    let x = try XCTUnwrap(Double(forms[2].dropFirst(4).dropLast(2)))
                    XCTAssertEqual(try outer.evaluate(at: inner.evaluate(at: x).value).value, first)
                case .inverse:
                    guard case .expression(let f) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    let target = try XCTUnwrap(Double(forms[1].dropFirst(7).dropLast()))
                    XCTAssertEqual(try f.evaluate(at: first).value, target)
                case .complexRoots:
                    guard case .complex(.finite(let values)) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    XCTAssertEqual(values.map(\.imaginary).sorted(), [-first, first])
                    XCTAssertEqual(values.first?.real, values.last?.real)
                case .geometric:
                    let a = try XCTUnwrap(Double(forms[0].dropFirst(4)))
                    let q = try XCTUnwrap(Double(forms[1].dropFirst(2)))
                    let n = try XCTUnwrap(Double(forms[2].dropFirst(3).dropLast()))
                    XCTAssertEqual(a * pow(q, n - 1), first)
                case .vertex:
                    guard case .expression(let f) = try FormulaCalculation(expression) else {
                        return XCTFail(item.prompt)
                    }
                    XCTAssertEqual(try f.bind().profile(in: -15...15).range, "[\(item.answer), +∞)", item.prompt)
                }
            }
        }
    }

    func testFocusIntervalsExcludePausesOverlapAndLateTime() throws {
        let start = Date(timeIntervalSinceReferenceDate: 760_000_000)
        let problem = MathPractice.generate(.linear)
        var exam = try MathPaper(title: "分段作答", problems: [problem], start: start, minutes: 1)
        exam.recordStudy(from: start - 50, to: start + 10)
        exam.recordStudy(from: start + 8, to: start + 15)
        exam.recordStudy(from: start + 20, to: start + 75)
        exam.recordStudy(from: start + 75, to: start + 90)
        XCTAssertEqual(exam.activeTime, 55)
        try exam.submit(at: start + 110) { _, _ in false }
        exam.recordStudy(from: start, to: start + 1)
        XCTAssertEqual(exam.activeTime, 55)
        var record = MathRecord()
        try record.savePaper(exam, replacing: nil)
        try record.validate()
        let encoded = try JSONEncoder().encode(exam)
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        data["periods"] = [["start": 760_000_000, "end": 760_000_123]]
        let invalid = try JSONDecoder().decode(MathPaper.self, from: JSONSerialization.data(withJSONObject: data))
        XCTAssertThrowsError(try record.savePaper(invalid, replacing: exam))
        XCTAssertEqual(record.papers, [exam])
    }

    func testUnresolvedMistakeMayWaitForReferenceAnswerButResolutionMustNot() throws {
        let problem = MathProblem(prompt: "判断极值", answer: "", explanation: "")
        var record = MathRecord()
        record.mistakes = [MathMistake(problem: problem)]
        XCTAssertNoThrow(try record.validate())
        record.mistakes[0].resolved = true
        XCTAssertThrowsError(try record.validate())
        XCTAssertThrowsError(try MathPaper(title: "待补充", problems: [problem]))
    }
}

extension MathLearningTests {
    func testIncompleteGraphArchiveRejectsDamagedSettingsBeforeRestore() throws {
        let row = MathGraphSettings.Row(text: "ln(", color: "green", stroke: "dash", thickness: 2, visible: true)
        let settings = MathGraphSettings(rows: [row], window: [-4, 4, -3, 3], parameters: [:])
        var record = MathRecord()
        var note = MathSheet(title: "暂未输入完毕", source: settings.source)
        note.unfinishedGraph = settings
        record.sheets.append(note)
        XCTAssertNoThrow(try record.validate())
        let roundtrip = try JSONDecoder().decode(MathRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(roundtrip, record)
        for limits in [[Double](), [1, 0, 1, 2], [1, 2, 0, 0], [-1, 2, 3, Double.infinity]] {
            record.sheets[0].unfinishedGraph = MathGraphSettings(rows: [row], window: limits, parameters: [:])
            XCTAssertThrowsError(try record.validate())
        }
        record.sheets[0].unfinishedGraph = settings
        record.sheets[0].source = "ln(x)"
        XCTAssertThrowsError(try record.validate())
    }
}

extension MathLearningTests {
    func testIncrementalValidationStillDetectsCrossRecordStepCollision() throws {
        let problem = MathProblem(prompt: "求余数", answer: "0", explanation: "整除")
        let step = MathWorkStep(markdown: "先检查定义")
        var note = MathMistake(problem: problem)
        note.steps = [step]
        var original = MathRecord()
        original.mistakes = [note]
        original.papers = [try MathPaper(title: "练习", problems: [problem])]
        try original.validate()
        var next = original
        next.sheets = [MathSheet(id: step.id, title: "重复编号", source: "x")]
        XCTAssertThrowsError(try next.validate(comparedTo: original))
        next.sheets = [MathSheet(title: "合法编号", source: "x")]
        XCTAssertNoThrow(try next.validate(comparedTo: original))
        next.mistakes[0].steps[0].markdown = ""
        XCTAssertThrowsError(try next.validate(comparedTo: original))
    }

    func testPaperSearchHidesAnswersUntilSubmissionAndKeepsLongSearchableDetails() throws {
        let text = String(repeating: "解题演示 ", count: 1100) + "核对关键字"
        let problem = MathProblem(prompt: "求极值", answer: "保留答案", explanation: text)
        var paper = try MathPaper(title: "长题", problems: [problem])
        try paper.answer(problem.id, text: "我的作答")
        var record = MathRecord()
        try record.savePaper(paper, replacing: nil)
        XCTAssertTrue(record.searchItems.contains { $0.matches("求极值") })
        XCTAssertFalse(record.searchItems.contains { $0.matches("保留答案") || $0.matches("核对关键字") })
        let previous = paper
        try paper.submit { _, _ in nil }
        try record.savePaper(paper, replacing: previous)
        for term in ["我的作答", "保留答案", "核对关键字"] {
            XCTAssertTrue(record.searchItems.contains { $0.id == paper.id && $0.matches(term) })
        }
    }
}

extension MathLearningTests {
    func testAcademicLinksAreReferencesAndStayInFrozenExamAndMistake() throws {
        let topic = UUID(), block = UUID()
        var question = MathPractice.generate(.complexRoots, sourceBlockID: block)
        let freeLabel = question.group
        question.academicTopicID = topic
        XCTAssertEqual(question.group, .knowledge(topic))
        XCTAssertNotEqual(freeLabel, question.group)
        var sameName = question
        sameName.academicTopicID = UUID()
        XCTAssertNotEqual(sameName.group, question.group)
        var paper = try MathPaper(title: "共轭根", problems: [question])
        try paper.submit { _, _ in false }
        var record = MathRecord()
        record.problems.append(question)
        try record.savePaper(paper, replacing: nil)
        try record.validate()
        XCTAssertFalse(record.recordIDs.contains(topic))
        XCTAssertFalse(record.recordIDs.contains(block))
        record.problems[0].academicTopicID = nil
        XCTAssertEqual(record.mistakes[0].problem.academicTopicID, topic)
        XCTAssertEqual(record.papers[0].responses[0].problem.sourceBlockID, block)
        record.problems[0].academicTopicID = question.id
        XCTAssertThrowsError(try record.validate())
        record.problems[0].academicTopicID = block
        XCTAssertThrowsError(try record.validate())
    }
}
