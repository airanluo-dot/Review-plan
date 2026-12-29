import XCTest

@testable import StudyMath

final class FormulaCalculationTests: XCTestCase {
    func testStructuredEditorOpensOnlyLosslessPatternsAndPreservesCells() throws {
        for shape in FormulaPattern.Kind.allCases {
            let template = FormulaPattern(shape)
            let raw = try template.checkedSource()
            XCTAssertEqual(FormulaPattern(editing: raw)?.source, raw)
        }
        let nested = FormulaPattern(.fraction, selection: #"\frac{a}{b}"#)
        XCTAssertEqual(try FormulaPattern(editing: nested.checkedSource())?[0, 0], #"\frac{a}{b}"#)
        XCTAssertNil(FormulaPattern(editing: #"\frac{a}{b}+\frac{1}{x}"#))
        XCTAssertNil(FormulaPattern(editing: #"\begin{bmatrix}x&y\\x\end{bmatrix}"#))
        let power = FormulaPattern(.power, selection: "x+1")
        XCTAssertEqual(try power.checkedSource(), #"\left(x+1\right)^{2}"#)
        XCTAssertEqual(FormulaPattern(editing: power.source)?.source, power.source)
        guard case .expression(let square) = try FormulaCalculation(power.source) else { return XCTFail() }
        XCTAssertEqual(try square.evaluate(at: 2).exactText, "9")
        var matrix = FormulaPattern(.matrix)
        matrix.resize(rows: 3, columns: 4)
        matrix[2, 3] = "x^2"
        matrix.resize(rows: 1, columns: 1)
        XCTAssertEqual(matrix.source, #"\begin{bmatrix}1\end{bmatrix}"#)
        matrix.resize(rows: 3, columns: 4)
        XCTAssertEqual(matrix[2, 3], "x^2")
        matrix[2, 3] = ""
        XCTAssertThrowsError(try matrix.checkedSource())
        matrix[2, 3] = "2&4"
        XCTAssertThrowsError(try matrix.checkedSource())
    }

    func testFormulaToExpressionKeepsFractionsPowersCasesAndDefinitions() throws {
        let values = [
            (#"\frac{1}{\sqrt[3]{8}}+\frac{3}{4}"#, "5/4"),
            (#"\sin^2(x)+\cos^2(x)"#, "1"),
            (#"\log_{2}(8)"#, "3"),
            (#"\left|-3\right|"#, "3"),
            (#"f(x)=\begin{cases}\sqrt{-x}&x<0\\x^2+1&x\geq 0\end{cases}"#, "1"),
            (#"12^2"#, "144"),
            (#"\sqrt{\frac{4}{9}}"#, "2/3"),
        ]
        for (formula, expected) in values {
            guard case .expression(let value) = try FormulaCalculation(formula) else { return XCTFail(formula) }
            XCTAssertEqual(try value.evaluate(at: 0).exactText, expected, formula)
        }
        guard case .equation(let lhs, let rhs) = try FormulaCalculation(#"\frac{x+1}{2}=3"#),
            case .finite(let values) = try lhs.bind().solve(rhs.bind())
        else { return XCTFail("无法解析等式") }
        XCTAssertEqual(values.map(\.expression), ["5"])
        for text in [#"a=b=c"#, #"\sum_{1}^{4}x"#, #"\text{3+3}"#, #"\pm 3"#, #"\sin^2 x"#, #"\sqrt{"#] {
            XCTAssertThrowsError(try FormulaCalculation(text), text)
        }
    }

    func testMatrixExactEliminationSingularSwapAndUnsupportedCells() throws {
        guard
            case .matrix(let a, let determinant) = try FormulaCalculation(#"\begin{vmatrix}0&1\\2&3\end{vmatrix}"#)
        else { return XCTFail() }
        XCTAssertTrue(determinant)
        let result = try a.elimination()
        XCTAssertEqual(result.determinant.description, "-2")
        XCTAssertEqual(result.inverse?.latex, #"\begin{bmatrix}\frac{-3}{2}&\frac{1}{2}\\1&0\end{bmatrix}"#)
        XCTAssertEqual(try a.transposed().latex, #"\begin{bmatrix}0&2\\1&3\end{bmatrix}"#)
        guard case .matrix(let b, _) = try FormulaCalculation(#"\begin{bmatrix}1&2\\2&4\end{bmatrix}"#)
        else { return XCTFail() }
        XCTAssertNil(try b.elimination().inverse)
        XCTAssertThrowsError(try ExactMatrix([]))
        XCTAssertThrowsError(try ExactMatrix([[.one], [.zero, .one]]))
        XCTAssertThrowsError(try FormulaCalculation(#"\begin{pmatrix}x&1\\1&1\end{pmatrix}"#))
        XCTAssertThrowsError(try FormulaCalculation(#"\begin{matrix}\sqrt{2}\end{matrix}"#))
    }

    func testOnlyProvedAnswersAreGradedAutomatically() {
        XCTAssertEqual(MathGrading.matches("{x=2，x=-1}", integers: [-1, 2]), true)
        XCTAssertEqual(MathGrading.matches("sqrt(4), -3/3", integers: [-1, 2]), true)
        XCTAssertEqual(MathGrading.matches("log(2,8)", integers: [3]), true)
        XCTAssertEqual(MathGrading.matches("2", integers: [-1, 2]), false)
        XCTAssertEqual(MathGrading.matches("-1,2,2", integers: [-1, 2]), false)
        XCTAssertEqual(MathGrading.matches("3.0000000000001", integers: [3]), false)
        XCTAssertNil(MathGrading.matches("sqrt(2)", integers: [1]))
        XCTAssertNil(MathGrading.matches("我的推导", integers: [1]))
        XCTAssertNil(MathGrading.matches("1,2,", integers: [1, 2]))
        XCTAssertNil(MathGrading.matches("1/0", integers: [1]))
    }

    func testDisplayPlotsFollowMarkdownBoundariesAndValidation() throws {
        let graph = #"\plot{sin(x);cos(x)}"#
        let valid = "比较两条曲线\n$$\(graph)$$\n再算 $1+1$"
        let input = "~~~md\n$$\\plot{bad(x)}$$\n~~~\n" + valid
        XCTAssertEqual(MathSyntax.expressions(in: input), [graph, "1+1"])
        XCTAssertTrue(MathSyntax.diagnostics(in: input).isEmpty)
        let doc = MathDocument(valid)
        XCTAssertEqual(doc.runs.map(\.source).joined(), valid)
        XCTAssertEqual(ReadingParagraph.make(doc).map(\.kind), [.body, .display, .body])
        XCTAssertEqual(MathSyntax.diagnostics(in: "$\(graph)$").count, 1)
        let invalid = "标题\n$$\\plot{view=-1,1,0,0;x}$$\n$$x=2$$"
        XCTAssertEqual(MathSyntax.diagnostics(in: invalid).map(\.line), [2])
        XCTAssertEqual(MathSyntax.expressions(in: invalid), ["x=2"])
        let large = String(repeating: input + "\n", count: 400)
        let sections = try ReadingSection.plan(large)
        XCTAssertEqual(sections.map(\.markdown).joined(), large)
        XCTAssertTrue(
            sections.allSatisfy {
                MathDocument($0.markdown, origin: $0.position).runs.allSatisfy {
                    if case .failure = $0 { return false }
                    return true
                }
            })
    }
}
