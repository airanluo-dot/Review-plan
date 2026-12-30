import XCTest

@testable import StudyMath

final class RealExpressionTests: XCTestCase {
    func testCheckedRationalArithmeticPowerAssociativityAndPrecedence() throws {
        let cases = [
            "2/3+1/6": "5/6", "0.1 + 0.2 - 0.3": "0", "1e-3 + .2": "201/1000",
            "-2^2": "-4", "2^3^2": "512", "(-2)^-3": "-1/8", "2^-2^2": "1/16",
            "(-8)^(1/3)": "-2", "(-8)^(2/3)": "4", "root(5,-32)": "-2",
            "sqrt(9/16)": "3/4", "cbrt(-27)": "-3", "log(2, 1/8)": "-3", "log(100)": "2",
            "log2(256)": "8", "sin(pi)": "0", "cos(π)": "-1", "sin(3*pi/2)": "-1",
            "1/2 * π": "π/2", "(3*pi)/(2*pi)": "3/2", "floor(-4/3)": "-2", "ceil(-4/3)": "-1",
            "max(min(7,3),-5)": "3", "ln(1)": "0", "exp(0)": "1",
        ]
        for (source, expected) in cases {
            XCTAssertEqual(try RealExpression(source).evaluate().exactText, expected, source)
        }
        let approx = try RealExpression("sqrt(2)").evaluate()
        XCTAssertEqual(approx.exactText, "√(2)")
        XCTAssertEqual(approx.value, sqrt(2), accuracy: 1e-14)
        XCTAssertNil(try RealExpression("9000000000000000000*2").evaluate().exactText)
        XCTAssertNil(ExactFraction(Int64.min))
        XCTAssertNil(ExactFraction(1, 0))
        XCTAssertNil(ExactFraction(Int64.max)?.adding(.one))
        XCTAssertEqual(ExactFraction(Int64.max)?.root(1)?.numerator, .max)
    }

    func testSubstitutionAndPiecewiseAvoidEvaluatingInactiveBranches() throws {
        let f = try RealExpression("f(x) = ax^2 + b(x+1)")
        XCTAssertEqual(f.parameters, ["a", "b"])
        XCTAssertThrowsError(try f.bind(["a": 1]))
        XCTAssertEqual(try f.evaluate(at: -3, parameters: ["a": 2, "b": -4]).exactText, "26")
        let cases = try RealExpression("cases(x<0,sqrt(-x),0<=x<1,1/2, x>=1, ln(x))")
        XCTAssertEqual(try cases.evaluate(at: -9).exactText, "3")
        XCTAssertEqual(try cases.evaluate(at: 0).exactText, "1/2")
        XCTAssertEqual(try cases.evaluate(at: 1).exactText, "0")
        XCTAssertEqual(try RealExpression("if(x=0,42,1/x)").bind().sample(0), 42)
        XCTAssertEqual(try RealExpression("cases(x!=0,1/x,else,9)").bind().sample(0), 9)
        XCTAssertNil(try RealExpression("cases(x>0,x)").bind().sample(0))
        XCTAssertThrowsError(try RealExpression("cases(x>0,x)").evaluate(at: 0))
    }

    func testDomainFailuresCannotBecomeFiniteCoordinates() throws {
        for text in [
            "0^0", "0^-3", "0/0", "1/0", "1/sin(pi)", "sqrt(-1)", "root(2,-4)", "root(1.5,1)",
            "(-9)^(1/2)", "ln(0)", "log(-2,3)", "log(1,3)", "log(2,-1)", "asin(2)", "acos(-3)",
            "tan(pi/2)", "sec(3*pi/2)", "cot(0)", "csc(pi)", "exp(10000)", "exp(-10000)",
            "1e-300 * 1e-300", "10^500", "1e300 / 1e-300",
        ] {
            let expression = try RealExpression(text)
            XCTAssertThrowsError(try expression.evaluate(), text)
            XCTAssertNil(try expression.bind().sample(0), text)
        }
        XCTAssertThrowsError(try RealExpression("x").evaluate(at: .infinity))
        XCTAssertThrowsError(try RealExpression("x").evaluate())
        XCTAssertNil(try RealExpression("x").bind().sample(.nan))
    }

    func testMalformedExpressionsAreBoundedAndRejected() throws {
        for text in [
            "", "2 3", "x2", "1.2.3", "x+", "2**3", "f(x)=()", "cos 3", "log()", "min(1)", "sin(x,y)",
            "log(1,2,3)", "cases(x,1)", "cases(x=1,1,)", "if(x=0,1)", "x<0", "x!", "x%3", "unknown(x)",
            "1E999", ".e5", "1e-500", "x^", ")", "sin(x", String(repeating: "-", count: 10000) + "1",
            String(repeating: "x+", count: 500) + "x", String(repeating: "1", count: 16_385),
        ] {
            XCTAssertThrowsError(try RealExpression(text), text)
        }
    }

    func testSampleAndFullEvaluationAgreeInRealDomain() throws {
        for source in [
            "sin(x)^2 + cos(x)^2", "abs(x)-2", "root(3,x)", "x^(1/3)", "ln(x^2+1)", "log(2,x^2+1)",
            "2(x+1)(x-1)", "if(x<0,exp(x),sqrt(x))", "tanh(x)", "atan(2x)", "cbrt(x^3+5)",
        ] {
            let expression = try RealExpression(source)
            let function = try expression.bind()
            for n in -100...100 {
                let x = Double(n) / 10
                let y = try expression.evaluate(at: x).value
                XCTAssertEqual(try XCTUnwrap(function.sample(x)), y, accuracy: 1e-10 * max(1, abs(y)), source)
            }
        }
    }
}

extension RealExpressionTests {
    func testLiteralEulerAndDecimalApproximationStayDistinct() throws {
        XCTAssertEqual(try RealExpression("ln(e)").evaluate().exactText, "1")
        XCTAssertEqual(try RealExpression("exp(1)").evaluate().exactText, "e")
        XCTAssertEqual(try RealExpression("e/e").evaluate().exactText, "1")
        XCTAssertNil(try RealExpression("ln(2.718281828459045)").evaluate().exactText)
        let target = try RealExpression("2").bind()
        guard case .finite(let roots) = try RealExpression("e^x").bind().solve(target) else {
            return XCTFail("Expected natural logarithm")
        }
        XCTAssertEqual(roots.first?.expression, "ln(2)")
        // The decimal itself is a short, exact rational distinct from Euler's number.
        guard case .finite(let rational) = try RealExpression("2.718281828459045^x").bind().solve(target) else {
            return XCTFail("The literal has an exact rational base")
        }
        XCTAssertEqual(rational.first?.expression, "log(543656365691809/200000000000000, 2)")
    }

    func testPreciseConditionsAvoidLargeFractionAndNearEqualityRoundingErrors() throws {
        let condition = "if(9223372036854775806/9223372036854775807 < 1,1,2)"
        XCTAssertEqual(try RealExpression(condition).evaluate().exactText, "1")
        XCTAssertThrowsError(try RealExpression("if(1e20+1=1e20,2,3)").evaluate())
        XCTAssertThrowsError(try RealExpression("log(9223372036854775806/9223372036854775807,2)").evaluate()) {
            guard case RealFailure.precision = $0 else { return XCTFail("精度边界不能误标为定义域错误") }
        }
        let f = try RealExpression("x").bind()
        XCTAssertThrowsError(
            try PlotFrame(
                window: .standard,
                series: [PlotSeries(f, style: .init(thickness: .infinity))], size: CGSize(width: 400, height: 240)))
    }
}

extension RealExpressionTests {
    func testFoldingCannotResurrectInvalidConstantsByRounding() throws {
        for source in [
            "(-2)^2.000000000000000001", "root(2.000000000000000001,9)",
            "(-2)^sqrt(1.0000000000000002)", "x+1/0", "x+sqrt(-1)",
        ] {
            let expression = try RealExpression(source)
            XCTAssertThrowsError(try expression.evaluate(at: -2), source)
            XCTAssertNil(try expression.bind().sample(-2), source)
        }
        let unusable = try RealExpression("x+sqrt(-1)").bind()
        XCTAssertEqual(unusable.profile(in: -2...2).domain, "∅")
        XCTAssertEqual(unusable.solve(), .none)
        let dynamic = try RealExpression("x^2.000000000000000001").bind()
        XCTAssertNil(dynamic.sample(-2))
        XCTAssertEqual(dynamic.sample(2), 4)
        let conditional = try RealExpression("if(9223372036854775806/9223372036854775807 < 1,x,2)").bind()
        XCTAssertEqual(conditional.sample(8), 8)
        let inactive = try RealExpression("if(x<0,1/0,sqrt(x))").bind()
        XCTAssertEqual(inactive.sample(4), 2)
        XCTAssertNil(inactive.sample(-4))
    }

    func testBoundedMaximumDepthAndIntegerOverflowRemainRecoverable() async throws {
        let largestSum = String(repeating: "x+", count: 160) + "x"
        let task = Task.detached {
            let expression = try RealExpression(largestSum)
            let value = try expression.evaluate(at: 1).value
            print("MATH_MAX_DEPTH exact evaluation completed")
            let f = try expression.bind()
            print("MATH_MAX_DEPTH binding completed")
            let sample = f.sample(2)
            print("MATH_MAX_DEPTH sampling completed")
            let simplified = f.simplified
            print("MATH_MAX_DEPTH rational simplification completed")
            return (value, sample, simplified)
        }
        let result = try await task.value
        XCTAssertEqual(result.0, 161)
        XCTAssertEqual(result.1, 322)
        XCTAssertEqual(result.2, "161x")
        // Preserve ordering for non-associative operators at the same limit.
        let difference = try RealExpression("x" + String(repeating: "-1", count: 160))
        XCTAssertEqual(try difference.evaluate(at: 162).exactText, "2")
        XCTAssertEqual(try difference.bind().sample(162), 2)
        XCTAssertEqual(try difference.bind().simplified, "x − 160")
        let quotient = try RealExpression("x/2/3")
        XCTAssertEqual(try quotient.evaluate(at: 12).exactText, "2")
        XCTAssertEqual(try quotient.bind().sample(12), 2)
        XCTAssertThrowsError(try RealExpression(largestSum + "+1"))
        XCTAssertThrowsError(try RealExpression("0." + String(repeating: "0", count: 15_000)))
    }
}

extension RealExpressionTests {
    func testRadicalArithmeticDoesNotTurnAnExactPoleIntoALargeNumber() throws {
        let values = [
            "sqrt(12)": "2√(3)", "sqrt(2)^2": "2", "sqrt(12)*sqrt(3)": "6",
            "sqrt(8)/sqrt(2)": "2", "sqrt(8)-sqrt(2)": "√(2)", "sqrt(8)+sqrt(2)": "3√(2)",
            "-sqrt(2)-sqrt(8)": "−3√(2)", "-sqrt(2)+sqrt(8)": "√(2)",
            "sqrt(2)-sqrt(2)": "0", "(-sqrt(3))^3": "−3√(3)",
            "sin(pi/4)^2 + cos(pi/4)^2": "1", "tan(pi/3)": "√(3)",
            "root(2, 12)": "2√(3)", "2^(1/2) * 2^(1/2)": "2",
        ]
        for (text, expected) in values {
            XCTAssertEqual(try RealExpression(text).evaluate().exactText, expected, text)
        }
        let invalid = try RealExpression("1/(sqrt(2)^2-2)")
        XCTAssertThrowsError(try invalid.evaluate())
        XCTAssertNil(try invalid.bind().sample(0))
        let typed = try RealExpression("sqrt(2)").evaluate()
        XCTAssertThrowsError(try RealExpression("1/(x^2-2)").bind().evaluate(atNumber: typed))
        XCTAssertThrowsError(try RealExpression("1/(sin(1)^2+cos(1)^2-1)").evaluate())
    }
}
