import XCTest

@testable import StudyMath

final class PlotPerformanceTests: XCTestCase {
    /// Compare the same expression family at different parameter values,
    /// excluding SwiftUI and GPU work. No machine-specific pass threshold.
    func testInteractiveFrameBudgetAndParameterChanges() throws {
        let extended = ProcessInfo.processInfo.environment["REVIEW_PLAN_MATH_BENCHMARK"] == "1"
        let count = extended ? 45 : 3
        let families = [
            ["a*x^2", "sin(2*x)", "1/(x-1)", "sqrt(x+2)", "exp(-x*x)", "if(x<0,-x,x)"],
            (1...8).map { "a*x^3 + \($0)*x^2 - 2*x + 1" },
        ]
        for (family, strings) in families.enumerated() {
            let functions = try strings.map(RealExpression.init)
            var timings = [Double]()
            let clock = ContinuousClock()
            var samples = 0
            for i in 0..<(count + 2) {
                let value = Double(i + 1) / 8
                let lines = try functions.map { PlotSeries(try $0.bind(["a": value]), style: .init()) }
                if family == 0 {
                    XCTAssertEqual(try XCTUnwrap(lines[0].function.sample(2)), 4 * value, accuracy: 1e-10)
                }
                let start = clock.now
                let frame = try PlotFrame(window: .standard, series: lines, size: CGSize(width: 1024, height: 640))
                let elapsed = start.duration(to: clock.now)
                if i >= 2 {
                    timings.append(
                        Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
                }
                XCTAssertEqual(frame.layers.count, lines.count)
                XCTAssertTrue(frame.layers.allSatisfy { !$0.paths.isEmpty && $0.sampleCount <= 1024 * 9 + 128 })
                samples += frame.layers.reduce(0) { $0 + $1.sampleCount }
            }
            if extended {
                timings.sort()
                let median = timings[count / 2], p95 = timings[Int(Double(count - 1) * 0.95)]
                print(
                    "PLOT_BENCH family=\(family) curves=\(strings.count) frames=\(count) samples=\(samples) median_ms=\(median) p95_ms=\(p95)"
                )
            }
        }
    }
}

extension PlotPerformanceTests {
    func testSIMDMatchesScalarAndCannotAlterDomain() throws {
        for expression in ["2*x^4-3*x^2+2", "x^3+x", "-x^2+1", "4-x", "3", "0.025*x^2+2*x-5"] {
            let function = try RealExpression(expression).bind()
            let sampler = try XCTUnwrap(PolynomialSampler(function.term))
            for n in -24...24 {
                let values = SIMD4<Double>(Double(n), Double(n) + 0.125, Double(n) + 0.25, Double(n) + 0.5)
                let vector = sampler.values(at: values)
                for i in 0..<4 {
                    let scalar = try XCTUnwrap(function.sample(values[i]))
                    XCTAssertEqual(vector[i], scalar, accuracy: max(1, abs(scalar)) * 1e-13)
                }
            }
        }
        for expression in ["x^0", "x^2/x", "(x-1)^2", "sin(x)", "0*ln(x)", "1e200*x", "x/(x-1)", "x^5", "x-x"] {
            XCTAssertNil(try PolynomialSampler(RealExpression(expression).bind().term), expression)
        }
        let series = try FunctionPlot(source: #"\plot{2*x^4-3*x^2+2;x}"#).series()
        for width in [511, 512] {
            let frame = try PlotFrame(window: .standard, series: series, size: CGSize(width: width, height: 320))
            let straight = try XCTUnwrap(frame.layers.last)
            XCTAssertEqual(straight.sampleCount, 2 * width + 1)
            let end = try XCTUnwrap(straight.paths.last?.last)
            XCTAssertEqual(end.y, 0, accuracy: 1e-8)
        }
    }
}
