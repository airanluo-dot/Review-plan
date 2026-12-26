import XCTest

@testable import StudyMath

final class MathSyntaxTests: XCTestCase {
    func testExampleLessonsMatchRealSource() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for path in [
            "Examples/Starter/数学/代数专题/二次方程/求根公式.md",
            "Examples/Starter/数学/复数/复数根/例题.md",
            "Examples/v2/数学/代数专题/复数根/例题.md",
        ] {
            let lesson = try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
            let runs = MathDocument(lesson).runs
            XCTAssertEqual(runs.map(\.source).joined(), lesson)
            XCTAssertTrue(MathSyntax.diagnostics(in: lesson).isEmpty, path)
            XCTAssertGreaterThanOrEqual(
                runs.filter {
                    if case .formula = $0 { return true }
                    return false
                }.count, 5, path)
        }
    }

    func testMixedInlineAndDisplayPreserveSourceAndSpeech() throws {
        let markdown = #"设 $z^2=-1$，由 $$z=\pm i$$ 得解。另有 \(\alpha\) 和 \[\sqrt[3]{x}\]。"#
        let runs = MathDocument(markdown).runs
        XCTAssertEqual(runs.map(\.source).joined(), markdown)
        let forms = runs.compactMap { run -> Bool? in
            if case .formula(_, _, let display) = run { return display }
            return nil
        }
        XCTAssertEqual(forms, [false, true, false, true])
        let speech = try MathSyntax.parse(#"\frac{-b\pm\sqrt{b^2-4ac}}{2a}"#).accessibilityLabel
        XCTAssertTrue(speech.contains("分子"))
        XCTAssertTrue(speech.contains("根号"))
        XCTAssertTrue(speech.contains("分母"))
        XCTAssertTrue(speech.contains("正负"))
    }

    func testPositionAndRecoveryAcrossChineseGraphemes() throws {
        let source = "复习\n👩🏻‍🏫：$x+\\oops{2}$。再试 $2+2$。\n$$\n  \\bad\n$$"
        let issues = MathSyntax.diagnostics(in: source)
        XCTAssertEqual(issues.map(\.line), [2, 4])
        XCTAssertEqual(issues.map(\.column), [6, 3])
        XCTAssertEqual(issues.first?.source, #"$x+\oops{2}$"#)
        XCTAssertTrue(issues.first?.message.contains(#"\oops"#) == true)
        let runs = MathDocument(source).runs
        XCTAssertTrue(
            runs.contains {
                if case .formula = $0 { return true }; return false
            })
        XCTAssertEqual(runs.map(\.source).joined(), source)
    }

    func testMalformedExpressionsDoNotConsumeFollowingParagraphs() {
        let text = "缺少 $x\nyes $y$\n$$x\n\nstill $z$"
        let runs = MathDocument(text).runs
        XCTAssertEqual(MathSyntax.diagnostics(in: text).map(\.line), [1, 3])
        XCTAssertEqual(
            runs.compactMap { run -> String? in
                if case .formula(let formula, _, _) = run { return formula.source }
                return nil
            }, ["y", "z"])
        XCTAssertEqual(runs.map(\.source).joined(), text)
    }

    func testCodeEscapesAndLinksAreLiteral() {
        let tick = "\u{60}"
        let fence = String(repeating: tick, count: 3)
        let literal =
            #"\$5，售价 $20"# + "\n" + tick + #"$\bad$"# + tick
            + "\n" + fence + "latex\n$\\unsupported$\n" + fence + "\n"
            + #"[原件](附件/代数$样本.pdf) 与 $\text{A\$B}$"#
        let runs = MathDocument(literal).runs
        XCTAssertTrue(MathSyntax.diagnostics(in: literal).isEmpty)
        XCTAssertEqual(
            runs.filter {
                if case .formula = $0 { return true }; return false
            }.count, 1)
        XCTAssertEqual(runs.map(\.source).joined(), literal)
    }

    func testNestedScriptsAndRootsPreserveOrder() throws {
        let a = try MathSyntax.parse(#"x_{n+1}^{\sqrt[3]{a}}"#)
        let b = try MathSyntax.parse(#"x^{\sqrt[3]{a}}_{n+1}"#)
        XCTAssertEqual(a.root, b.root)
        XCTAssertNotEqual(a.source, b.source)
        let sum = try MathSyntax.parse(#"\sum_{k=0}^{n}\frac{1}{k+1}"#)
        XCTAssertTrue(sum.accessibilityLabel.contains("下限"))
        XCTAssertTrue(sum.accessibilityLabel.contains("上限"))
    }

    func testMatrixAndFences() throws {
        for name in ["matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix"] {
            let source = "\\begin{\(name)}a&\\frac{1}{2}\\\\c&d\\end{\(name)}"
            let formula = try MathSyntax.parse(source)
            XCTAssertTrue(formula.accessibilityLabel.contains("2 行 2 列矩阵"))
        }
        XCTAssertNoThrow(try MathSyntax.parse(#"\left\langle\alpha,\beta\right\rangle"#))
        XCTAssertNoThrow(try MathSyntax.parse(#"\left.\frac{dx}{dt}\right|_{t=1}"#))
    }

    func testInvalidSyntaxFailsWithOriginalSource() {
        for expression in [
            "", "  ", "x_", "x^2^3", "x_i_j", "^2", "2{a", "(x]", "a&b", #"\unknown{x}"#,
            #"\frac{1}"#, #"\sqrt[]{}"#, #"\left(x"#, #"\right)"#, #"\left\unknown x\right)"#,
            #"\begin{matrix}a&b\\c\end{matrix}"#, #"\begin{bmatrix}x\end{pmatrix}"#,
            #"\begin{matrix}\end{matrix}"#, #"\begin{matrix}a&b"#, #"\text{\bogus}"#,
            #"\mathbb{ABC}"#, #"\input{file}"#, #"\def\x{a}"#, "a\u{0000}b", "\\",
        ] {
            XCTAssertThrowsError(try MathSyntax.parse(expression), expression) {
                let issue = $0 as? MathDiagnostic
                XCTAssertEqual(issue?.source, expression)
                XCTAssertGreaterThanOrEqual(issue?.column ?? -1, 1)
            }
        }
    }

    func testComplexityLimitsAreRecoverable() {
        let formulas = [
            String(repeating: "x", count: 16_385),
            String(repeating: "y", count: 2049),
            String(repeating: "{", count: 500) + "a" + String(repeating: "}", count: 500),
            String(repeating: #"\sqrt{"#, count: 200) + "1" + String(repeating: "}", count: 200),
            #"\begin{matrix}"# + String(repeating: "1&", count: 32) + #"1\end{matrix}"#,
            #"\begin{matrix}"# + String(repeating: #"1\\"#, count: 64) + #"1\end{matrix}"#,
        ]
        for expression in formulas {
            XCTAssertThrowsError(try MathSyntax.parse(expression)) {
                XCTAssertTrue(($0 as? MathDiagnostic)?.message.contains("超过") == true)
            }
        }
    }
}
