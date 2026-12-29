import XCTest

@testable import StudyMath

final class FunctionPlotTests: XCTestCase {
    private func function(_ source: String) throws -> BoundFunction { try RealExpression(source).bind() }

    func testGlobalFactsKeepExactExclusionsAndNeverSubstituteSamples() throws {
        let values = [
            ("x^2-4*x+1", "ℝ", "[-3, +∞)"),
            ("-3*x^2+2", "ℝ", "(−∞, 2]"),
            ("3*x+1", "ℝ", "ℝ"),
            ("x/x", "ℝ ∖ {0}", "{1}"),
            ("(x^2-1)/(x-1)", "ℝ ∖ {1}", "ℝ ∖ {2}"),
            ("1/x", "ℝ ∖ {0}", "ℝ ∖ {0}"),
            ("1/x^2", "ℝ ∖ {0}", "(0, +∞)"),
            ("2/(x^2+1)", "ℝ", "(0, 2]"),
            ("1/(x^2-1)", "ℝ ∖ {-1, 1}", "(−∞, -1] ∪ (0, +∞)"),
            ("2*sin(3*x+2)+4", "ℝ", "[2, 6]"),
            ("-3*cos(x)-1", "ℝ", "[-4, 2]"),
            ("sqrt(4-2*x)", "(−∞, 2]", "[0, +∞)"),
            ("2-abs(x)", "ℝ", "(−∞, 2]"),
            ("log(3,x+1)", "(-1, +∞)", "ℝ"),
            ("exp(x)-2", "ℝ", "(-2, +∞)"),
            ("2^x", "ℝ", "(0, +∞)"),
            ("1/(x-x)", "∅", "∅"),
        ]
        for (text, domain, range) in values {
            let result = try function(text).profile(in: -5...5)
            XCTAssertEqual(result.domain, domain, text)
            XCTAssertEqual(result.range, range, text)
        }
        let profile = try function("sin(x)*ln(x+1)").profile(in: -5...5)
        XCTAssertNil(profile.domain)
        XCTAssertNil(profile.range)
        XCTAssertFalse(profile.completeBreaks)
    }

    func testPolesHolesAsymptotesAndExplicitJumpDetection() throws {
        let rational = try function("(x^2+1)/(x-1)").profile(in: -2...2)
        XCTAssertEqual(rational.asymptotes, ["x = 1", "y = x + 1"])
        XCTAssertEqual(rational.breaks.first?.kind, .pole)
        let removable = try function("(x^2-1)/(x-1)").profile(in: -2...2)
        XCTAssertTrue(removable.asymptotes.isEmpty)
        XCTAssertEqual(removable.breaks.first?.kind, .hole)
        XCTAssertEqual(removable.breaks.first?.limit, 2)
        let tangent = try function("tan(x)").profile(in: -4...4)
        XCTAssertEqual(tangent.breaks.map(\.x), [-Double.pi / 2, Double.pi / 2])
        XCTAssertTrue(try function("tan(100000*x)").profile(in: -4...4).crowded)
        let jump = try function("if(x<1,-1,3)").profile(in: -3...3)
        XCTAssertEqual(jump.breaks.first?.x, 1)
        XCTAssertEqual(jump.breaks.first?.kind, .jump)
    }

    func testAnalysisRejectsPolesAndJumpsButDetectsCrossingsAndLocalExtrema() throws {
        let interval = -4.0...4.0
        let sine = try FunctionAnalysis.scan(function("sin(x)"), in: interval)
        XCTAssertEqual(sine.solutions, .periodic(["kπ"]))
        XCTAssertEqual(sine.nearZeros.count, 3)
        for (actual, expected) in zip(sine.nearZeros, [-Double.pi, 0, Double.pi]) {
            XCTAssertEqual(actual, expected, accuracy: 1e-9)
        }
        XCTAssertEqual(sine.extrema.map(\.kind), [.minimum, .maximum])
        for result in sine.extrema { XCTAssertEqual(abs(result.x), Double.pi / 2, accuracy: 1e-6) }
        let tangent = try FunctionAnalysis.scan(function("tan(x)"), in: interval)
        XCTAssertEqual(tangent.nearZeros.count, 3)
        XCTAssertTrue(tangent.extrema.isEmpty)
        for source in ["if(x<0.13,-1,1)", "1/(exp(x)-2)", "1/(x-0.111)", "exp(x)"] {
            let analysis = try FunctionAnalysis.scan(function(source), in: interval)
            XCTAssertTrue(analysis.nearZeros.isEmpty, source)
        }
        let intersections = try FunctionAnalysis.scan(function("cos(x)"), against: function("x"), in: 0...2)
        XCTAssertEqual(try XCTUnwrap(intersections.nearZeros.first), 0.7390851332, accuracy: 1e-9)
        let tangentRoot = try FunctionAnalysis.scan(function("sin(x-0.4)^2"), in: -1...1)
        XCTAssertEqual(try XCTUnwrap(tangentRoot.nearZeros.first), 0.4, accuracy: 1e-7)
        XCTAssertThrowsError(try FunctionAnalysis.scan(function("x"), in: 0...0))
    }

    func testPortableGraphRoundTripAndHiddenCurvesStayPrivateWhenShared() throws {
        let plot = FunctionPlot(
            curves: [
                GraphCurve("a*x^2", style: .init(color: .green, stroke: .dash, thickness: 3)),
                GraphCurve("b*x+1", style: .init(color: .orange, visible: false)),
            ], parameters: ["a": 1.25, "b": -2])
        let kept = try plot.source(includingHidden: true)
        XCTAssertEqual(try FunctionPlot(source: kept), plot)
        let shared = try plot.source()
        XCTAssertFalse(shared.contains("b*x"))
        XCTAssertFalse(shared.contains("param b"))
        XCTAssertEqual(plot.visibleParameterLabels, ["a = 1.25"])
        XCTAssertFalse(plot.accessibilityLabel.contains("b ="))
        XCTAssertEqual(MathSyntax.diagnostics(in: #"$$\plot{red,dot,2,0:x}$$"#).count, 1)
        XCTAssertEqual(try FunctionPlot(source: shared).series().count, 1)
        XCTAssertEqual(try FunctionPlot(source: #"\plot{sin(x);cos(x)}"#).curves.count, 2)
        for bad in [
            #"\plot{}"#, #"\plot{a*x}"#, #"\plot{param a=2;x}"#, #"\plot{param a=2;param a=1;a*x}"#,
            #"\plot{view=-1,2,3,1;x}"#, #"\plot{view=1,1,2,3;x}"#, #"\plot{view=nan,3,4,5;x}"#,
            #"\plot{param a=inf;a*x}"#, #"\plot{blue,dash,0,1:x}"#, #"\plot{blue,invalid,1,1:x}"#,
            #"\plot{purple,dot,2,2:x}"#, #"\plot{x;x;x;x;x;x;x;x;x}"#, #"\plot{x;}"#, #"\plot{unknown(x)}"#,
        ] {
            XCTAssertThrowsError(try FunctionPlot(source: bad), bad)
        }
    }

    func testFrameBoundsBreaksAndViewportAnchoring() throws {
        let window = GraphWindow.standard
        let anchor = CGPoint(x: 0.13, y: 0.81)
        let before = window.coordinates(at: anchor)
        let zoomed = window.zoom(x: 3.5, y: 1.7, around: anchor)
        XCTAssertEqual(zoomed.coordinates(at: anchor).x, before.x, accuracy: 1e-13)
        XCTAssertEqual(zoomed.coordinates(at: anchor).y, before.y, accuracy: 1e-13)
        XCTAssertEqual(window.zoom(x: .nan, y: 2), window)
        XCTAssertEqual(window.zoom(x: 1e40, y: 1e40), window)
        let size = CGSize(width: 443, height: 290)
        let plot = try FunctionPlot(source: #"\plot{1/(x-0.17);(x^2-1)/(x-1);if(x<0.17,-2,3);sqrt(x)}"#)
        let frame = try PlotFrame(window: window, series: plot.series(), size: size)
        XCTAssertEqual(frame.layers.count, 4)
        XCTAssertEqual(frame.layers[1].holes.count, 1)
        for (index, line) in frame.layers.enumerated() {
            let split = frame.screenPoint(x: index == 1 ? 1 : 0.17, y: 0).x
            XCTAssertFalse(line.paths.isEmpty)
            XCTAssertLessThanOrEqual(line.sampleCount, 443 * 9 + 128)
            for segment in line.paths {
                XCTAssertTrue(
                    segment.allSatisfy { (0...size.width).contains($0.x) && (0...size.height).contains($0.y) })
                if index != 3, let a = segment.first, let b = segment.last {
                    XCTAssertFalse(a.x < split && b.x > split)
                }
            }
        }
        XCTAssertThrowsError(try PlotFrame(window: window, series: plot.series(), size: .zero))
    }

    func testFrameCancellationNeverPublishesPartialCurves() async {
        let work = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            let plot = try FunctionPlot(source: #"\plot{sin(x);cos(x)}"#)
            return try PlotFrame(window: .standard, series: plot.series(), size: CGSize(width: 700, height: 450))
        }
        do { _ = try await work.value; XCTFail("取消后不应得到部分图像") } catch { XCTAssertTrue(error is CancellationError) }
    }
}

extension FunctionPlotTests {
    func testCompositeContinuityAndSymbolicPolesWithDecimalParameters() throws {
        let harmonic = try function("sin(x)^2+cos(x)^2").profile(in: -3...3)
        XCTAssertEqual(harmonic.domain, "ℝ")
        XCTAssertTrue(harmonic.completeBreaks)
        XCTAssertNil(try function("x*ln(x)").profile(in: -3...3).domain)
        let reciprocal = try function("1/sin(x)")
        XCTAssertNil(reciprocal.sample(.pi))
        let facts = reciprocal.profile(in: -4...4)
        XCTAssertEqual(facts.breaks.map(\.x), [-Double.pi, 0, Double.pi])
        XCTAssertEqual(facts.breaks.map(\.kind), [.pole, .pole, .pole])
        let decimal = try RealExpression("a*x^2+b").bind(["a": 0.5, "b": -1.25])
        XCTAssertEqual(decimal.profile(in: -3...3).range, "[-5/4, +∞)")
        let plotted = try RealExpression("a*x").bind(["a": Double.pi])
        XCTAssertNil(plotted.simplified)
    }

    func testAliasedFrequenciesFlagIncompleteInsteadOfAFalseFlatLine() throws {
        let high = try function("sin(1000000*x)")
        let series = [PlotSeries(high, style: .init())]
        let frame = try PlotFrame(window: .standard, series: series, size: CGSize(width: 400, height: 240))
        XCTAssertTrue(try XCTUnwrap(frame.layers.first).incomplete)
        XCTAssertEqual(frame.layers.first?.sampleCount, 0)
        let report = try FunctionAnalysis.scan(high, in: -8...8)
        XCTAssertTrue(report.truncated)
        XCTAssertNil(report.observed)
        let zoomed = GraphWindow.standard.zoom(x: 100000, y: 1)
        let detailed = try PlotFrame(window: zoomed, series: series, size: CGSize(width: 800, height: 400))
        XCTAssertFalse(try XCTUnwrap(detailed.layers.first).paths.isEmpty)
    }
}

extension FunctionPlotTests {
    func testSharedLegendRetainsLongSourcesAndOnlyVisibleParameters() throws {
        let long = String(repeating: "x+", count: 25) + "a"
        let plot = FunctionPlot(
            curves: [
                GraphCurve(long), GraphCurve("b*x", style: CurveStyle(visible: false)),
            ], parameters: ["a": 2, "b": 6])
        let frame = try PlotFrame(window: .standard, series: plot.series(), size: CGSize(width: 280, height: 175))
        let labels = PlotLegend(plot: plot, frame: frame, preview: false)
        XCTAssertEqual(labels.parameters, ["a = 2"])
        XCTAssertEqual(labels.labels.count, 1)
        XCTAssertTrue(labels.labels[0].hasSuffix("…"))
        XCTAssertEqual(labels.captions, ["f1 = " + long])
        XCTAssertTrue(PlotLegend(plot: plot, frame: frame, preview: true).captions.isEmpty)
        let dense = try FunctionPlot(source: #"\plot{sin(1000000*x)}"#)
        let skipped = try PlotFrame(
            window: .standard, series: dense.series(), size: CGSize(width: 280, height: 175))
        XCTAssertTrue(
            PlotLegend(plot: dense, frame: skipped, preview: false).captions.first?.contains("取样不足") == true)
    }
}
