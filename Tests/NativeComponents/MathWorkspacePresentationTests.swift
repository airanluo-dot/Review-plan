import AppKit
import Foundation
import StudyCore
import StudyMath
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func mathematicsUsesNativeSelectionAndProtectsTwoWindowDrafts() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let block = try #require(lesson.blocks.first?.id)
        let session = host.session
        let state = session.mathematics
        session.showStudy(.math)
        let source = #"\frac{x+1}{2}=3"#
        state.resetFormula(source, block: block)
        let root = try await host.render(
            MathematicsWorkspace(session: session),
            width: 650, height: 470, title: "math-formula-narrow")
        let field = try #require(
            host.nativeViews(NSTextView.self, in: root).first { $0.isEditable && $0.string == source })
        let range = (source as NSString).range(of: "x+1")
        field.setSelectedRange(range)
        field.insertText("x+5", replacementRange: range)
        try await host.waitFor { state.formula == #"\frac{x+5}{2}=3"# }
        #expect(session.needsCloseProtection)
        #expect(await session.flush())
        let note = try #require(session.learning.math.sheets.first)
        #expect(note.source == state.formula && note.sourceBlockID == block)
        #expect(!session.needsCloseProtection)
        let companion = try await host.companionWindow()
        try companion.mathematics.reveal(note)
        state.formula = "x^2=4"
        #expect(await session.flush())
        companion.mathematics.formula = "x^2=9"
        #expect(await companion.flush() == false)
        #expect(companion.needsCloseProtection)
        #expect(companion.mathematics.formula == "x^2=9")
        let reloaded = try await host.library.scan()
        #expect(reloaded.learning.math.sheets.first?.source == "x^2=4")
        #expect(reloaded.catalog.lessons.first?.blocks.first?.text == lesson.blocks.first?.text)
        session.openStudySource(block)
        #expect(session.studyArea == nil && session.blockID == block)
    }

    @Test func graphControlReceivesKeyAndPreservesItsSourceOffCloud() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        try await host.refresh()
        let session = host.session
        session.showStudy(.math)
        let math = session.mathematics
        math.resetGraph(try FunctionPlot(source: #"\plot{sin(x);cos(x);(x^2-1)/(x-1)}"#))
        let root = try await host.render(
            MathematicsWorkspace(session: session),
            width: 780, height: 550, dark: true, title: "math-graph-dark")
        let graph = try #require(host.nativeViews(FunctionView.self, in: root).first)
        #expect(graph.bounds.width > 250 && graph.bounds.height > 140)
        let old = math.graph.window
        let zoom = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "+", charactersIgnoringModifiers: "+", isARepeat: false, keyCode: 24))
        graph.keyDown(with: zoom)
        #expect(math.graph.window.width < old.width)
        let track = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0, windowNumber: 0,
                context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false,
                keyCode: 124))
        graph.keyDown(with: track)
        #expect(graph.trace?.pinned == true)
        #expect(await session.flush())
        let peer = try await host.companionWindow()
        let item = try #require(peer.learning.math.sheets.first)
        try peer.mathematics.reveal(item)
        #expect(peer.mathematics.graph.plot == math.graph.plot)
        #expect(try await host.library.cloudSummary().pending.isEmpty)
        _ = try await host.render(
            MathText("$$\(item.source)$$", size: 15), width: 460, height: 365,
            title: "math-graph-note")
    }

    @Test func expiredMathPaperGradesBlankAndRetainsOnlyActiveIntervals() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let block = try #require(lesson.blocks.first?.id)
        let session = host.session
        let state = session.mathematics
        let problem = MathProblem(
            prompt: "求解 $x^2=9$。", answer: "−3, 3",
            explanation: "两边分别取正、负平方根。", topic: "平方根", sourceBlockID: block)
        let start = Date.now.addingTimeInterval(-120)
        var paper = try MathPaper(title: "合成限时练习", problems: [problem], start: start, minutes: 1)
        paper.recordStudy(from: start, to: start.addingTimeInterval(11))
        paper.recordStudy(from: start.addingTimeInterval(19), to: start.addingTimeInterval(27))
        session.updateLearning(
            "添加合成数学题与试卷",
            { record in
                record.math.problems = [problem]
                try record.math.savePaper(paper, replacing: nil)
            })
        try await host.waitFor { session.operation == nil }
        #expect(session.error == nil)
        session.showStudy(.math)
        state.page = .bank
        state.selectedProblem = problem.id
        let bank = try await host.render(
            MathBank(session: session, model: state), width: 665, height: 485, title: "math-bank")
        let passages = host.nativeViews(NSTextView.self, in: bank)
        #expect(passages.contains { $0.string.contains("求解") })
        state.page = .practice
        state.attempt = MathPaperAttempt(paper)
        _ = try await host.render(
            MathematicsWorkspace(session: session),
            width: 740, height: 555, title: "math-exam-graded")
        try await host.waitFor { session.operation == nil && state.attempt == nil }
        let stored = try await host.library.scan()
        #expect(stored.learning.math.papers.first?.score == 0)
        #expect(stored.learning.math.papers.first?.submitted == start.addingTimeInterval(60))
        #expect(stored.learning.academics.focus.first?.seconds == 19)
        let mistake = try #require(stored.learning.math.mistakes.first)
        #expect(mistake.paperID == paper.id && mistake.problem.sourceBlockID == block)
        state.selectedMistake = mistake.id
        state.page = .mistakes
        _ = try await host.render(
            MathCorrections(session: session, model: state), width: 650, height: 470,
            title: "math-correction-narrow")
    }
}

extension NativeSyncTests {
    @Test func functionSurfaceSeparatesTraceFromPreparedGraph() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        try await host.refresh()
        let trace = FunctionTrace()
        let plot = try FunctionPlot(source: #"\plot{x^2;sin(2*x);1/(x-1);sqrt(x+2);exp(-x*x);if(x<0,-x,x)}"#)
        let series = try plot.series()
        let view = FunctionSurface(window: .constant(plot.window), series: series, trace: trace)
        let root = try await host.render(view, width: 830, height: 520, title: "math-graph-trace")
        let surface = try #require(host.nativeViews(FunctionView.self, in: root).first)
        try await host.waitFor { surface.displayed?.layers.count == 6 }
        let frame = try #require(surface.displayed)
        let strip = try #require(host.nativeViews(FunctionTraceStrip.self, in: surface).first)
        let seriesCount = frame.layers.count
        #expect(seriesCount == series.count)
        #expect(frame.size == surface.bounds.size)
        surface.update(window: plot.window, series: series, x: 0.75, exact: nil)
        #expect(!strip.isHidden && strip.bounds.width == 14)
        #expect(abs(strip.frame.midX - frame.screenPoint(x: 0.75, y: 0).x) < 0.01)
        try host.capture(root, title: "math-graph-inspected")
        // This uses the very same CPU renderer as draw(_:). No window refresh
        // or GPU time is included in these offscreen numbers.
        guard ProcessInfo.processInfo.environment["REVIEW_PLAN_MATH_BENCHMARK"] == "1" else { return }
        let bitmap = try #require(
            CGContext(
                data: nil, width: Int(frame.size.width), height: Int(frame.size.height), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.translateBy(x: 0, y: frame.size.height)
        bitmap.scaleBy(x: 1, y: -1)
        let clock = ContinuousClock()
        var durations = [Double]()
        for i in 0..<47 {
            let start = clock.now
            PlotRenderer.draw(frame, in: bitmap)
            let elapsed = start.duration(to: clock.now)
            if i >= 2 {
                durations.append(
                    Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
            }
        }
        durations.sort()
        let p95 = durations[Int(Double(durations.count - 1) * 0.95)]
        print(
            "PLOT_NATIVE_BENCH layers=\(seriesCount) frames=\(durations.count) bitmap_ms=\(durations[22]) p95_ms=\(p95)"
        )
    }

    @Test func incompleteMathGraphCanCloseAndBeReopenedBeforeExport() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        try await host.refresh()
        let model = host.session.mathematics
        model.graph.rows[0].curve.source = "sin("
        model.graph.rows[1].curve.style.visible = false
        #expect(model.hasUnsavedChanges)
        #expect(await host.session.flush())
        let other = try await host.companionWindow()
        let draft = try #require(other.learning.math.sheets.first)
        #expect(draft.unfinishedGraph != nil)
        try other.mathematics.reveal(draft)
        #expect(other.mathematics.graph.rows[0].curve.source == "sin(")
        #expect(!other.mathematics.graph.rows[1].curve.style.visible)
        #expect(throws: (any Error).self) { try other.mathematics.graph.source(includingHidden: false) }
        other.mathematics.graph.rows[0].curve.source = "sin(x)"
        #expect(await other.flush())
        let current = try await host.library.scan()
        let restored = try #require(current.learning.math.sheets.first)
        #expect(restored.id == draft.id && restored.unfinishedGraph == nil)
        let output = try FunctionPlot(source: restored.source)
        #expect(output.curves.first?.source == "sin(x)")
    }
}
