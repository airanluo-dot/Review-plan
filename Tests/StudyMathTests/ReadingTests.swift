import XCTest

@testable import StudyMath

final class ReadingTests: XCTestCase {
    func testReadingStylesAndMultilineDisplay() {
        let input = """
            ## 配方法
            - 两边同时加 $1$
            > 先移项
            $$
            (z+1)^2=-4
            $$
            故 $z=-1\\pm 2i$。
            """
        let paragraphs = ReadingParagraph.make(MathDocument(input))
        XCTAssertEqual(paragraphs.map(\.kind), [.heading(2), .list, .quote, .display, .body])
        XCTAssertEqual(paragraphs[0].runs, [.text("配方法")])
        XCTAssertEqual(paragraphs[1].runs.first, .text("•  两边同时加 "))
        XCTAssertEqual(paragraphs[2].runs, [.text("先移项")])
        XCTAssertEqual(paragraphs[3].runs.first?.source, "$$\n(z+1)^2=-4\n$$")
    }

    func testCodeRemainsLiteralAndDisplaySplitsSurroundingProse() {
        let input = """
            ~~~latex
            ## $\\bad$
            ~~~
            取值$$x=2$$之后。
            """
        let document = MathDocument(input)
        XCTAssertEqual(document.runs.map(\.source).joined(), input)
        let paragraphs = ReadingParagraph.make(document)
        XCTAssertEqual(paragraphs.map(\.kind), [.code, .body, .display, .body])
        XCTAssertEqual(paragraphs.first?.runs, [.text(#"## $\bad$"#)])
    }

    func testCurrencyIsLiteralButMissingMathematicalDelimiterIsReported() {
        XCTAssertTrue(MathSyntax.diagnostics(in: "价格 $20.85").isEmpty)
        XCTAssertEqual(MathSyntax.diagnostics(in: "根为 $2i").count, 1)
        XCTAssertEqual(MathSyntax.diagnostics(in: #"$2x+\bad"#).first?.source, #"$2x+\bad"#)
    }

    func testSeededEditsNeverDiscardInput() {
        // Fixed seed and dictionary provide reproducible, short incomplete edits.
        let tokens = [
            "a", "傅", "😎", "\t", "\r\n", "$", "$$", "\\", "\\(", "\\]", "~~~", "\u{60}",
            "_", "^", "{", "}", "[", ")", " ", "\\sum", "\\left", "\\end{matrix}", "&", "\\sqrt{", ".",
        ]
        var seed: UInt64 = 0xC041
        for i in 0..<600 {
            var text = ""
            for _ in 0..<(i % 37) {
                seed = 6364136223846793005 &* seed &+ 1
                text += tokens[Int((seed >> 32) % UInt64(tokens.count))]
            }
            let document = MathDocument(text)
            XCTAssertEqual(document.runs.map(\.source).joined().utf8.elementsEqual(text.utf8), true)
            _ = ReadingParagraph.make(document)
            for run in document.runs {
                if case .failure(let issue) = run {
                    XCTAssertGreaterThan(issue.line, 0)
                    XCTAssertGreaterThan(issue.column, 0)
                    XCTAssertFalse(issue.source.isEmpty)
                }
            }
        }
    }
}
