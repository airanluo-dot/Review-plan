import XCTest

@testable import StudyMath

final class EquationTests: XCTestCase {
    private func f(_ expression: String) throws -> BoundFunction {
        try RealExpression(expression).bind()
    }

    func testExpansionAndCancellationPreserveOriginalDomain() throws {
        XCTAssertEqual(try f("(x+2)*(x-2)").simplified, "x^2 − 4")
        XCTAssertEqual(try f("(x+1)^3").simplified, "x^3 + 3x^2 + 3x + 1")
        XCTAssertEqual(try f("x/2+x/3").simplified, "(5/6)x")
        XCTAssertEqual(try f("(x^2-1)/(x-1)").simplified, "x + 1，x ∈ ℝ ∖ {1}")
        XCTAssertEqual(try f("x/x").simplified, "1，x ∈ ℝ ∖ {0}")
        XCTAssertEqual(try f("1/(1/(x-2))").simplified, "x − 2，x ∈ ℝ ∖ {2}")
        XCTAssertEqual(try f("x^0").simplified, "1，x ∈ ℝ ∖ {0}")
        XCTAssertEqual(try f("1/(x-x)").simplified, "定义域为空")
        XCTAssertNil(try f("x^90").simplified)
        XCTAssertNil(try f("0*ln(x)").simplified)
    }

    func testExactEquationsIntersectionsHolesAndRepeatedRoots() throws {
        func roots(_ source: String, equals other: String = "0", expected: [String], line: UInt = #line) throws {
            guard case .finite(let roots) = try f(source).solve(f(other)) else {
                return XCTFail("No roots for \(source)", line: line)
            }
            XCTAssertEqual(roots.map(\.expression), expected, line: line)
        }
        try roots("3*x+1", expected: ["-1/3"])
        try roots("x^2", equals: "3*x-2", expected: ["1", "2"])
        try roots("x^3-x", expected: ["-1", "0", "1"])
        try roots("(x+2)^4", expected: ["-2"])
        try roots("(x^2-1)/(x-1)", expected: ["-1"])
        try roots("(x^2-4)/(x-2)", equals: "1", expected: ["-1"])
        XCTAssertEqual(try f("x^2+1").solve(), .none)
        XCTAssertEqual(try f("1/(x-x)").solve(), .none)
        XCTAssertEqual(try f("1/(1/(x-2))").solve(), .none)
        XCTAssertEqual(try f("(x^2-2)^2/(x^2-2)").solve(), .none)
        XCTAssertEqual(try f("x/x").solve(f("1")), .infinite(domain: "ℝ ∖ {0}"))
        XCTAssertEqual(try f("x-x").solve(), .infinite(domain: "ℝ"))
        XCTAssertEqual(try f("1/x").solve(), .none)
        XCTAssertEqual(try f("cos(x)").solve(), .periodic(["π/2 + kπ"]))
        XCTAssertEqual(try f("x^3+x-1").solve(), .undetermined)
    }

    func testIrrationalRootsUseStableEvaluationAndExactText() throws {
        let unstable = try f("x^2-100000000x+1")
        guard case .finite(let roots) = unstable.solve() else { return XCTFail("缺根") }
        XCTAssertEqual(roots.count, 2)
        XCTAssertTrue(roots[0].expression.contains("√"))
        XCTAssertEqual(roots[0].value, 1e-8, accuracy: 1e-22)
        XCTAssertEqual(roots[0].value * roots[1].value, 1, accuracy: 1e-14)
        XCTAssertEqual(try f("x^2-1000000000000000000*x+1").solve(), .undetermined)
    }
}

extension EquationTests {
    func testReversibleElementaryEquationsAndExtraneousRootFiltering() throws {
        let cases: [(String, String, [String])] = [
            ("sqrt(x+1)", "x-1", ["3"]),
            ("sqrt(3*x+4)", "2", ["0"]),
            ("abs(2*x-1)", "5", ["-2", "3"]),
            ("root(3, x+3)", "-2", ["-11"]),
            ("2^(x+1)", "8", ["2"]),
            ("log(3,2*x-1)", "2", ["5"]),
            ("ln(x^2)", "0", ["-1", "1"]),
            ("exp(x)", "3", ["ln(3)"]),
            ("3*sqrt(x-1)-6", "0", ["5"]),
            ("abs(x-1)", "x+2", ["-1/2"]),
            ("sqrt(x-1)/(x+1)", "0", []),
        ]
        for (left, right, expected) in cases {
            let result = try f(left).solve(f(right))
            if expected.isEmpty { XCTAssertEqual(result, .undetermined); continue }
            guard case .finite(let roots) = result else { XCTFail("\(left) = \(right)"); continue }
            XCTAssertEqual(roots.map(\.expression), expected, left)
            for root in roots {
                let a = try XCTUnwrap(f(left).sample(root.value))
                let b = try XCTUnwrap(f(right).sample(root.value))
                XCTAssertEqual(a, b, accuracy: 1e-10)
            }
        }
        for source in ["sqrt(x)+1", "abs(x)+4", "cos(x)-2", "exp(x)+1", "2^x", "log(-1,x)", "tanh(x)-1"] {
            XCTAssertEqual(try f(source).solve(), .none, source)
        }
        XCTAssertEqual(try f("sqrt(x+1)").solve(f("-2")), .none)
        XCTAssertEqual(try f("tan(x)").solve(), .periodic(["kπ"]))
        XCTAssertEqual(try f("sin(x)").solve(f("1")), .periodic(["π/2 + 2kπ"]))
        XCTAssertEqual(try f("sin(x^2)").solve(), .undetermined)
    }

    func testQuadraticRadicalAndLogDomainsIncludingIsolatedPoints() throws {
        for (source, domain, image) in [
            ("sqrt(x^2-1)", "(−∞, -1] ∪ [1, +∞)", "[0, +∞)"),
            ("sqrt(4-x^2)", "[-2, 2]", "[0, 2]"),
            ("sqrt(-(x-1)^2)", "{1}", "{0}"),
            ("ln(-(x-1)^2)", "∅", "∅"),
            ("sqrt(-x^2-4)", "∅", "∅"),
            ("ln(x^2)", "ℝ ∖ {0}", "ℝ"),
            ("ln(x^2+1)", "ℝ", "[0, +∞)"),
            ("log(2,4-x^2)", "(-2, 2)", "(−∞, 2]"),
            ("log(1/2,4-x^2)", "(-2, 2)", "[-2, +∞)"),
        ] {
            let profile = try f(source).profile(in: -3...3)
            XCTAssertEqual(profile.domain, domain, source)
            XCTAssertEqual(profile.range, image, source)
        }
        let layer = PlotSeries(try f("sqrt(-(x-1)^2)"), style: .init())
        let frame = try PlotFrame(window: .standard, series: [layer], size: CGSize(width: 491, height: 310))
        XCTAssertEqual(frame.layers.first?.endpoints, [frame.screenPoint(x: 1, y: 0)])
    }

    func testExactTypedAnglesAndConventionalInverseBranches() throws {
        let cases = [
            "sin(pi/6)": "1/2", "cos(pi/3)": "1/2", "cos(2*pi/3)": "-1/2",
            "sec(pi/3)": "2", "csc(-pi/6)": "-2", "tan(pi/4)": "1", "cot(3*pi/4)": "-1",
            "asin(-1)": "−π/2", "acos(-1)": "π", "atan(-1)": "−π/4", "asin(1/2)": "π/6",
        ]
        for (source, expected) in cases {
            XCTAssertEqual(try RealExpression(source).evaluate().exactText, expected, source)
        }
        let point = try RealExpression("pi/2").evaluate()
        XCTAssertThrowsError(try RealExpression("tan(x)").evaluate(atNumber: point))
        XCTAssertEqual(try f("sin(x)").evaluate(atNumber: point).exactText, "1")
    }
}

extension EquationTests {
    func testSymbolicNumbersRemainExactAcrossSolvingAndComparisons() throws {
        let x = try f("x")
        for (source, text) in [("pi", "π"), ("e", "e"), ("sqrt(12)", "2√(3)")] {
            let target = try f(source)
            guard case .finite(let roots) = x.solve(target) else { return XCTFail(source) }
            XCTAssertEqual(roots.map(\.expression), [text])
            XCTAssertEqual(target.solve(), .none)
            XCTAssertEqual(target.solve(target), .infinite(domain: "ℝ"))
            XCTAssertEqual(target.profile(in: -3...3).range, "{\(text)}")
        }
        guard case .finite(let roots) = try f("sqrt(3*x+1)").solve(f("sqrt(7)")) else { return XCTFail() }
        XCTAssertEqual(roots.map(\.value), [2])
        XCTAssertEqual(try f("sqrt(3*x+1)").solve(f("-sqrt(7)")), .none)
        XCTAssertEqual(
            try RealExpression("sqrt(2)").evaluate().exactlyEquals(RealExpression("sqrt(8)/2").evaluate()), true)
        XCTAssertEqual(
            try RealExpression("sqrt(2)").evaluate().exactlyEquals(RealExpression("1.4142135623730951").evaluate()),
            false)
    }
}
