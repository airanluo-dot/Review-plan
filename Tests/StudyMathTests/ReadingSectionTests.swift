import XCTest

@testable import StudyMath

final class ReadingSectionTests: XCTestCase {
    func testLongLectureKeepsEveryByteAndBlockCoordinates() throws {
        let paragraph = "回顾 $x^2$ 及 $\\frac{1}{2}$。\r\n"
        let good = String(repeating: paragraph, count: 260)
        let lecture = good + "警告：$\\unknown{q}$。\n" + good
        XCTAssertTrue(ReadingSection.requiresPaging(lecture))
        let sections = try ReadingSection.plan(lecture)
        XCTAssertGreaterThan(sections.count, 10)
        XCTAssertTrue(sections.map(\.markdown).joined().utf8.elementsEqual(lecture.utf8))
        XCTAssertEqual(sections.map(\.id), Array(sections.indices))
        let runs = sections.flatMap { MathDocument($0.markdown, origin: $0.position).runs }
        XCTAssertEqual(
            runs.compactMap { run -> MathDiagnostic? in
                if case .failure(let issue) = run { return issue }
                return nil
            }, MathSyntax.diagnostics(in: lecture))
        XCTAssertEqual(
            runs.filter {
                if case .formula = $0 { return true }; return false
            }.count, 1040)
    }

    func testDenseSingleLineAndFencedCodeKeepTheirSemantics() throws {
        let source =
            String(repeating: "👩🏻‍🏫 $x$ ", count: 180)
            + #"$\bad$"# + "\n~~~latex\n" + String(repeating: "$\\ignored$\n", count: 150)
            + "~~~\n$$\n\\sqrt{\\frac{1}{2}}\n$$"
        let sections = try ReadingSection.plan(source)
        let runs = sections.flatMap { MathDocument($0.markdown, origin: $0.position).runs }
        let diagnostics = runs.compactMap { run -> MathDiagnostic? in
            if case .failure(let error) = run { return error }
            return nil
        }
        XCTAssertEqual(diagnostics, MathSyntax.diagnostics(in: source))
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertEqual(runs.map(\.source).joined(), source)
        XCTAssertEqual(
            runs.filter {
                if case .formula = $0 { return true }; return false
            }.count, 181)
        XCTAssertTrue(sections.contains { $0.position.fence != nil })
        let paragraphs = sections.flatMap { ReadingParagraph.make(MathDocument($0.markdown, origin: $0.position)) }
        XCTAssertEqual(paragraphs.filter { $0.kind == .code }.count, 150)
    }

    func testUnbrokenCJKAndEmojiLinesNeverSplitGraphemes() throws {
        let source = String(repeating: "👩🏻‍🏫学习", count: 3400)
        let sections = try ReadingSection.plan(source)
        XCTAssertGreaterThan(sections.count, 2)
        XCTAssertTrue(sections.map(\.markdown).joined().utf8.elementsEqual(source.utf8))
        XCTAssertEqual(sections.map(\.markdown.count).reduce(0, +), source.count)
        XCTAssertFalse(ReadingSection.requiresPaging("小段 $x^2$ 文字"))
    }

    func testCancelledPaginationDoesNotReturnPartialPages() async {
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ReadingSection.plan("短文")
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled work must not publish a partial result")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testPlanningCostOnSyntheticTranscript() throws {
        let rows = ProcessInfo.processInfo.environment["REVIEW_PLAN_MATH_BENCHMARK"] == "1" ? 150_000 : 1500
        let transcript = String(repeating: "通勤及出行 **commuting** 日常口语练习。\n", count: rows)
        let clock = ContinuousClock()
        let start = clock.now
        let sections = try ReadingSection.plan(transcript)
        let split = clock.now
        let first = try XCTUnwrap(sections.first)
        let visible = ReadingParagraph.make(MathDocument(first.markdown, origin: first.position))
        let finish = clock.now
        XCTAssertEqual(visible.count, 48)
        XCTAssertEqual(sections.map(\.markdown.utf8.count).reduce(0, +), transcript.utf8.count)
        if rows > 1500 {
            print(
                "StudyMath • bytes=\(transcript.utf8.count) sections=\(sections.count) plan=\(start.duration(to: split)) first=\(split.duration(to: finish))"
            )
        }
    }

    func testEverySupportedLineBreakKeepsDiagnosticsAligned() {
        for newline in ["\n", "\r\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}", "\u{000B}", "\u{000C}"] {
            let source = "line one" + newline + "line two" + newline + "错 $\\invalid$"
            let errors = MathSyntax.diagnostics(in: source)
            XCTAssertEqual(errors.map(\.line), [3])
            XCTAssertEqual(errors.map(\.column), [4])
        }
    }

    func testVeryLargeFenceIsBoundedAndDoesNotHideTheFollowingParagraph() throws {
        let code = String(repeating: "保留 $\\bad$ 原文。\n", count: 5000)
        let text = "  ~~~latex\n" + code + "~~~not a closing marker\n$\\literal$\n~~~~\n只显示 $x$。"
        let sections = try ReadingSection.plan(text)
        XCTAssertGreaterThan(sections.count, 100)
        XCTAssertTrue(sections.allSatisfy { $0.markdown.utf8.count <= 16_384 })
        let paragraphs = sections.flatMap { ReadingParagraph.make(MathDocument($0.markdown, origin: $0.position)) }
        XCTAssertEqual(paragraphs.filter { $0.kind == .code }.count, 5002)
        XCTAssertEqual(paragraphs.last?.kind, .body)
        XCTAssertTrue(MathSyntax.diagnostics(in: text).isEmpty)
        XCTAssertEqual(sections.map(\.markdown).joined(), text)
    }
}
