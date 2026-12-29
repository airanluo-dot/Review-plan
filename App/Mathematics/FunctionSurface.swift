import AppKit
import Observation
import StudyMath
import SwiftUI

@MainActor @Observable
final class FunctionTrace {
    var x: Double? { didSet { if x != typedPoint?.value { typedPoint = nil } } }
    private(set) var typedPoint: MathNumber?
    var pinned = false
    var limited = false
    var outside = false
    var problem: String?

    func pin(_ value: MathNumber) {
        typedPoint = value
        x = value.value
        pinned = true
    }

    func pin(_ x: Double) {
        typedPoint = nil
        self.x = x
        pinned = true
    }
}

/// AppKit delivers precise scroll deltas, magnification, tracking and keyboard
/// focus. The SwiftUI owner holds the viewport and the numerical trace.
struct FunctionSurface: NSViewRepresentable {
    @Binding var window: GraphWindow
    let series: [PlotSeries]
    let trace: FunctionTrace

    func makeNSView(context: Context) -> FunctionView { FunctionView(frame: .zero) }

    func updateNSView(_ view: FunctionView, context: Context) {
        let binding = $window
        view.changed = { binding.wrappedValue = $0 }
        view.trace = trace
        view.update(window: window, series: series, x: trace.x, exact: trace.typedPoint)
    }

    static func dismantleNSView(_ view: FunctionView, coordinator: ()) {
        view.shutdown()
    }
}

@MainActor final class FunctionView: NSView {
    var changed: ((GraphWindow) -> Void)?
    weak var trace: FunctionTrace?
    private let driver = FunctionDisplayDriver()
    private let strip = FunctionTraceStrip(frame: .zero)
    private(set) var displayed: PlotFrame?
    private var graph = GraphWindow.standard
    private var entries = [PlotSeries]()
    private var spokenWindow: GraphWindow?
    private var cursorX: Double?
    private var typedPoint: MathNumber?
    private var area: NSTrackingArea?
    private var start: CGPoint?
    private var startGraph = GraphWindow.standard
    private var dragged = false
    private var render: Task<Void, Never>?
    private var scheduledSize = CGSize.zero
    private var generation = 0
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(strip)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("交互式函数图")
        setAccessibilityIdentifier("math.plot.surface")
        setAccessibilityHelp("单击取点，拖动平移，捏合或用加减键缩放，方向键移动，按住 Shift 和左右键追踪横坐标。")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "放大") { [weak self] in
                self?.scale(1.5); return true
            },
            NSAccessibilityCustomAction(name: "缩小") { [weak self] in
                self?.scale(1 / 1.5); return true
            },
            NSAccessibilityCustomAction(name: "恢复范围") { [weak self] in
                self?.move(to: .standard); return true
            },
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(visibilityChanged(_:)),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        } else {
            driver.stop()
        }
    }

    @objc private func visibilityChanged(_ note: Notification) {
        if window?.occlusionState.contains(.visible) == true {
            if displayed?.window != graph || displayed?.size != bounds.size { schedule() }
        } else {
            driver.stop(flush: true)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        strip.needsDisplay = true
    }

    func shutdown() {
        driver.stop()
        generation &+= 1
        render?.cancel()
        render = nil
        changed = nil
        trace = nil
        displayed = nil
        setAccessibilityCustomActions(nil)
    }

    func update(window: GraphWindow, series: [PlotSeries], x: Double?, exact: MathNumber?) {
        let redraw = window != graph || entries != series
        graph = window
        entries = series
        if redraw {
            if series.isEmpty { displayed = nil; needsDisplay = true }
            schedule()
        }
        if x != cursorX || exact != typedPoint || redraw || spokenWindow != window {
            spokenWindow = window
            cursorX = x
            typedPoint = exact
            updateTrace()
            let range = "横坐标 \(window.minX) 至 \(window.maxX)，纵坐标 \(window.minY) 至 \(window.maxY)"
            let values = series.map { series in
                let y = x.flatMap { value(at: $0, for: series.function) }
                return series.function.source + (y.map { "，约 \(MathNumber.format($0))" } ?? "")
            }
            let at = x.map { "，x = \(MathNumber.format($0))" } ?? ""
            setAccessibilityValue(range + at + "，" + values.joined(separator: "，"))
        }
    }

    private func value(at x: Double, for function: BoundFunction) -> Double? {
        if let typedPoint { return try? function.evaluate(atNumber: typedPoint).value }
        return function.sample(x)
    }

    override func layout() {
        super.layout()
        if bounds.size != scheduledSize { schedule() }
    }

    private func updateTrace() {
        guard let frame = displayed, frame.window == graph, frame.size == bounds.size,
            let x = cursorX, graph.horizontal.contains(x)
        else {
            strip.isHidden = true
            return
        }
        let marks = frame.layers.compactMap { line -> FunctionTraceStrip.Mark? in
            guard let y = value(at: x, for: line.series.function), graph.vertical.contains(y) else { return nil }
            return .init(y: frame.screenPoint(x: x, y: y).y, color: line.series.style.color)
        }
        strip.position(at: frame.screenPoint(x: x, y: 0).x, height: bounds.height, marks: marks)
    }

    private func schedule() {
        scheduledSize = bounds.size
        generation &+= 1
        driver.request(self)
    }

    func prepareFrame() {
        let id = generation
        let (range, series, size) = (graph, entries, bounds.size)
        render?.cancel()
        guard size.width >= 1, size.height >= 1 else { return }
        render = Task { [weak self] in
            let task = Task.detached(priority: .userInitiated) {
                try PlotFrame(window: range, series: series, size: size)
            }
            do {
                let next = try await withTaskCancellationHandler(
                    operation: { try await task.value }, onCancel: { task.cancel() })
                try Task.checkCancellation()
                guard let self, self.generation == id else { return }
                self.displayed = next
                self.updateTrace()
                self.trace?.limited = next.layers.contains(where: \.incomplete)
                self.trace?.outside =
                    !next.layers.isEmpty
                    && next.layers.allSatisfy {
                        $0.paths.isEmpty && $0.endpoints.isEmpty && $0.holes.isEmpty
                    }
                self.trace?.problem = nil
                self.needsDisplay = true
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == id else { return }
                self.trace?.problem = error.localizedDescription
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        guard let frame = displayed else { return }
        PlotRenderer.draw(frame, in: context)
        if window?.firstResponder === self {
            context.setStrokeColor(NSColor.keyboardFocusIndicatorColor.cgColor)
            context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    private func unit(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(1, max(0, point.x / max(1, bounds.width))), y: min(1, max(0, point.y / max(1, bounds.height))))
    }

    private func move(to next: GraphWindow) {
        guard next != graph else { return }
        graph = next
        changed?(next)
        strip.isHidden = true
        schedule()
    }

    private func scale(_ factor: Double, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        move(to: graph.zoom(x: factor, y: factor, around: anchor))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        start = local(event)
        startGraph = graph
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = local(event)
        let dx = p.x - start.x, dy = p.y - start.y
        if !dragged && hypot(dx, dy) < 2 { return }
        dragged = true
        move(
            to: startGraph.panned(by: CGSize(width: dx / max(1, bounds.width), height: dy / max(1, bounds.height))))
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged { trace?.pin(graph.coordinates(at: unit(local(event))).x) }
        start = nil
    }

    override func mouseMoved(with event: NSEvent) {
        if trace?.pinned == false { trace?.x = graph.coordinates(at: unit(local(event))).x }
    }

    override func mouseExited(with event: NSEvent) {
        if trace?.pinned == false { trace?.x = nil }
    }

    override func magnify(with event: NSEvent) {
        scale(max(0.1, 1 + event.magnification), anchor: unit(local(event)))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.option) {
            move(
                to: graph.panned(
                    by: CGSize(
                        width: event.scrollingDeltaX / max(1, bounds.width),
                        height: event.scrollingDeltaY / max(1, bounds.height))))
        } else {
            let speed = event.hasPreciseScrollingDeltas ? 0.006 : 0.10
            scale(exp(min(2, max(-2, Double(event.scrollingDeltaY) * speed))), anchor: unit(local(event)))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let delta = 0.08
        if event.modifierFlags.contains(.shift), event.keyCode == 123 || event.keyCode == 124 {
            let center = graph.minX + graph.width / 2
            let x = (trace?.x ?? center) + (event.keyCode == 123 ? -1 : 1) * graph.width / 100
            trace?.pin(min(graph.maxX, max(graph.minX, x)))
            return
        }
        switch event.keyCode {
        case 123: move(to: graph.panned(by: CGSize(width: delta, height: 0)))
        case 124: move(to: graph.panned(by: CGSize(width: -delta, height: 0)))
        case 125: move(to: graph.panned(by: CGSize(width: 0, height: -delta)))
        case 126: move(to: graph.panned(by: CGSize(width: 0, height: delta)))
        case 53: trace?.pinned = false; trace?.x = nil
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": scale(1.4)
            case "-": scale(1 / 1.4)
            case "0": move(to: .standard)
            default: super.keyDown(with: event)
            }
        }
    }
}
