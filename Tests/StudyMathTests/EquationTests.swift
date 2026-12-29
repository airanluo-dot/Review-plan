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
        XCTAssertEqual(try f("cos(x)").solve(), .undetermined)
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
