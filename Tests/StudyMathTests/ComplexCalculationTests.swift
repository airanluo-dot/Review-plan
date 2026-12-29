import XCTest

@testable import StudyMath

final class ComplexCalculationTests: XCTestCase {
    private func calculate(_ latex: String) throws -> ComplexCalculation {
        guard case .complex(let result) = try FormulaCalculation(latex) else {
            throw RealFailure.unsupported("Expected a complex expression")
        }
        return result
    }

    private func roots(_ latex: String) throws -> [ComplexRoot] {
        guard case .finite(let result) = try calculate(latex) else {
            throw RealFailure.unsupported("Expected finitely many complex roots")
        }
        return result
    }

    func testOriginalLessonHasConsistentResultsThroughEveryDerivationStep() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let lesson = root.appendingPathComponent("Examples/Starter/数学/复数/复数根/例题.md")
        let markdown = try String(contentsOf: lesson, encoding: .utf8)
        let formulas = MathSyntax.expressions(in: markdown)
        XCTAssertEqual(formulas.count, 5)
        for expression in formulas.prefix(4) {
            let values = try roots(expression)
            XCTAssertEqual(values.map(\.real), [-1, -1])
            XCTAssertEqual(values.map(\.imaginary).sorted(), [-2, 2])
            XCTAssertTrue(values.allSatisfy { $0.exact != nil }, expression)
        }
        guard case .equation(let lhs, _) = try FormulaCalculation(formulas[4]) else { return XCTFail() }
        XCTAssertThrowsError(try lhs.evaluate())
    }

    func testArithmeticAndPrincipalRootAreExactInTheirDeclaredDomain() throws {
        let expected = [
            "i^2": "-1", "i^3": "−i", "i^{64}": "1", "i^{-1}": "−i", "(2+3i)(2-3i)": "13",
            #"\frac{1+i}{1-i}"#: "i", #"\frac{3+4i}{2}"#: "3/2 + 2i",
            "(1+i)^2": "2i", "(1+i)^{-2}": "−(1/2)i",
        ]
        for (source, description) in expected {
            guard case .number(let result) = try calculate(source) else { return XCTFail(source) }
            XCTAssertEqual(result.description, description, source)
        }
        XCTAssertEqual(try calculate("i^2=-1"), .assertion(true))
        XCTAssertEqual(try calculate("i^2=1"), .assertion(false))
        XCTAssertEqual(try calculate(#"\sqrt{-4}=2i"#), .assertion(true))
        XCTAssertEqual(try calculate(#"\sqrt{-4}=-2i"#), .assertion(false))
        XCTAssertEqual(try calculate("i=i=i"), .assertion(true))
    }

    func testQuadraticHandlesDegeneracyMultiplicityAndSymbolicRadicals() throws {
        XCTAssertEqual(try calculate("z-z=0"), .all)
        XCTAssertEqual(try calculate("z-z=1"), .none)
        XCTAssertEqual(try roots("2z+3=0").first?.expression, "-3/2")
        XCTAssertEqual(try roots("(1+i)*z=2").first?.expression, "1 − i")
        XCTAssertEqual(try roots("(z+3)^2=0").map(\.real), [-3])
        XCTAssertEqual(try roots("z^2=4").map(\.real), [-2, 2])
        XCTAssertEqual(try roots("z=3\\pm 0i").count, 1)
        let values = try roots("-2z^2-4z-5=0")
        XCTAssertEqual(values.count, 2)
        for value in values {
            XCTAssertNil(value.exact)
            XCTAssertTrue(value.expression.contains("√"))
            XCTAssertEqual(value.real, -1)
            XCTAssertEqual(abs(value.imaginary), sqrt(1.5), accuracy: 1e-14)
        }
        let real = try roots("z^2=2")
        XCTAssertEqual(real.count, 2)
        XCTAssertEqual(real[0].real, -sqrt(2), accuracy: 1e-14)
        XCTAssertEqual(real[1].real, sqrt(2), accuracy: 1e-14)
    }

    func testRootPairsSatisfyFiftySixIndependentPolynomialSubstitutions() throws {
        for real in -3...3 {
            for imaginary in 1...8 {
                let b = -2 * real
                let c = real * real + imaginary * imaginary
                let expression = "z^2+\(b)z+\(c)=0"
                let values = try roots(expression)
                XCTAssertEqual(values.count, 2)
                for point in values {
                    let z = try XCTUnwrap(point.exact)
                    let linear = ExactComplex(real: try XCTUnwrap(ExactFraction(Int64(b))), imaginary: .zero)
                    let constant = ExactComplex(real: try XCTUnwrap(ExactFraction(Int64(c))), imaginary: .zero)
                    let residual = try z.multiplied(by: z).adding(linear.multiplied(by: z)).adding(constant)
                    XCTAssertEqual(residual, .zero, expression)
                }
            }
        }
    }

    func testUnderdeterminedOrUndefinedExpressionsNeverYieldPartialAnswers() throws {
        for source in [
            "i/0", "1/(i-i)", "z/z=1", "z^{-1}=0", "z^0=1", "z^3=0", "x+z=1",
            "a*z+1=0", "i^{65}", "i^{1/2}", "z+1", "z^2+i=0", "z=2=3", "z+1=\\pm2i\\pm1",
            "9999999999999999999i", "9223372036854775807i*2",
        ] { XCTAssertThrowsError(try calculate(source), source) }
        XCTAssertThrowsError(try RealExpression("i"))
        XCTAssertThrowsError(try RealExpression("z"))
        if case .expression = try FormulaCalculation("\\sin(x)+\\pi") {} else { XCTFail("Unexpected complex mode") }
        let a = try RealExpression("x^2+1").bind()
        let b = try RealExpression("0").bind()
        XCTAssertEqual(a.solve(b), .none)
        let complex = try ComplexCalculation.polynomialRoots(a, b)
        guard case .finite(let answers) = complex else { return XCTFail() }
        XCTAssertEqual(answers.map(\.imaginary), [-1, 1])
        XCTAssertThrowsError(try ComplexCalculation.polynomialRoots(RealExpression("1/x").bind(), b))
    }
}
