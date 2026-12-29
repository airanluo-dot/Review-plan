import XCTest

@testable import StudyMath

final class PiecewiseTests: XCTestCase {
    func testExactFirstMatchDomainAndImageForOpenAndClosedPieces() throws {
        for (source, domain, image) in [
            ("if(x<0,-x,x)", "ℝ", "[0, +∞)"),
            ("cases(x<0,x^2,x>=0,sqrt(x))", "ℝ", "[0, +∞)"),
            ("cases(-2<=x<1,2*x,1<=x<3,x+2)", "[-2, 3)", "[-4, 2) ∪ [3, 5)"),
            ("cases(x!=0,x^2)", "(−∞, 0) ∪ (0, +∞)", "(0, +∞)"),
            ("if(x<=0,2,1)", "ℝ", "{1} ∪ {2}"),
            ("if(x=0,7,x)", "ℝ", "(−∞, 0) ∪ (0, +∞)"),
            ("cases(x<2,4,x<3,x^2,else,-1)", "ℝ", "{-1} ∪ [4, 9)"),
            ("if(x<=0,sqrt(x),0)", "[0, +∞)", "{0}"),
            ("cases(x<0,sqrt(x),x>0,sqrt(-x))", "∅", "∅"),
        ] {
            let f = try RealExpression(source).bind()
            let facts = f.profile(in: -5...5)
            XCTAssertEqual(facts.domain, domain, source)
            XCTAssertEqual(facts.range, image, source)
        }
    }

    func testDiscontinuityMarkersAndExactAnswers() throws {
        let plot = try FunctionPlot(source: #"\plot{if(x<=0,2,1);if(x=0,7,x);cases(x!=0,x^2)}"#)
        let series = try plot.series()
        let first = series[0].function
        let jump = try XCTUnwrap(first.profile(in: -5...5).breaks.first)
        XCTAssertEqual(jump.kind, .jump)
        XCTAssertEqual(jump.open, [1])
        XCTAssertEqual(jump.included, 2)
        let hole = try XCTUnwrap(series[1].function.profile(in: -5...5).breaks.first)
        XCTAssertEqual(hole.kind, .hole)
        XCTAssertEqual(hole.limit, 0)
        XCTAssertEqual(hole.included, 7)
        let frame = try PlotFrame(window: .standard, series: series, size: CGSize(width: 500, height: 400))
        XCTAssertEqual(frame.layers.map(\.holes.count), [1, 1, 1])
        XCTAssertEqual(frame.layers.map(\.endpoints.count), [1, 0, 0])
        XCTAssertEqual(first.solve(), .none)
        XCTAssertEqual(try first.solve(RealExpression("2").bind()), .infinite(domain: "(−∞, 0]"))
        XCTAssertEqual(series[1].function.solve(), .none)
        XCTAssertEqual(series[2].function.solve(), .none)
        let radical = try RealExpression("if(x<0,x+1,sqrt(x))").bind()
        guard case .finite(let roots) = radical.solve() else { return XCTFail("缺少分支解") }
        XCTAssertEqual(roots.map(\.value), [-1, 0])
    }

    func testBoundsThatRoundToTheSameDoubleAreStillComparedExactly() throws {
        let a = try XCTUnwrap(ExactFraction(Int64.max - 1, Int64.max))
        let b = try XCTUnwrap(ExactFraction(Int64.max - 2, Int64.max - 1))
        XCTAssertEqual(a.value, b.value)
        XCTAssertGreaterThan(a, b)
        XCTAssertLessThan(a.negative, b.negative)
        let f = try RealExpression("cases(0<=x<1,1,x>=1,2)").bind()
        XCTAssertEqual(f.sample(1), 2)
        XCTAssertNil(f.sample(-1))
    }
}
