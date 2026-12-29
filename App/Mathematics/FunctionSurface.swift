import AppKit
import Observation
import StudyMath
import SwiftUI

@MainActor @Observable
final class FunctionTrace {
    var x: Double?
    var pinned = false
    var limited = false
    var problem: String?

    func pin(_ x: Double) {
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
        view.update(window: window, series: series, x: trace.x)
    }

    static func dismantleNSView(_ view: FunctionView, coordinator: ()) {
        view.shutdown()
    }
}

@MainActor final class FunctionView: NSView {
    var changed: ((GraphWindow) -> Void)?
    weak var trace: FunctionTrace?
    private var displayed: PlotFrame?
    private var graph = GraphWindow.standard
    private var entries = [PlotSeries]()
    private var cursorX: Double?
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

    func shutdown() {
        generation &+= 1
        render?.cancel()
        render = nil
        changed = nil
        trace = nil
        displayed = nil
        setAccessibilityCustomActions(nil)
    }

    func update(window: GraphWindow, series: [PlotSeries], x: Double?) {
        let redraw = window != graph || entries != series
        graph = window
        entries = series
        if redraw {
            if series.isEmpty { displayed = nil }
            schedule()
        }
        if x != cursorX || redraw {
            cursorX = x
            needsDisplay = true
            let range = "横坐标 \(window.minX) 至 \(window.maxX)，纵坐标 \(window.minY) 至 \(window.maxY)"
            let values = series.map { series in
                let y = x.flatMap(series.function.sample)
                return series.function.source + (y.map { "，约 \(MathNumber.format($0))" } ?? "")
            }
            let at = x.map { "，x = \(MathNumber.format($0))" } ?? ""
            setAccessibilityValue(range + at + "，" + values.joined(separator: "，"))
        }
    }

    override func layout() {
        super.layout()
        if bounds.size != scheduledSize { schedule() }
    }

    private func schedule() {
        generation &+= 1
        let id = generation
        let (range, series, size) = (graph, entries, bounds.size)
        scheduledSize = size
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
                self.trace?.limited = next.layers.contains(where: \.incomplete)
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
        if let x = cursorX, frame.window == graph && graph.horizontal.contains(x) {
            let px = frame.screenPoint(x: x, y: 0).x
            context.saveGState()
            context.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
            context.setLineDash(phase: 0, lengths: [4, 4])
            context.move(to: CGPoint(x: px, y: 0))
            context.addLine(to: CGPoint(x: px, y: bounds.height))
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
            for line in frame.layers {
                guard let y = line.series.function.sample(x), graph.vertical.contains(y) else { continue }
                let p = frame.screenPoint(x: x, y: y)
                let dot = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
                context.setFillColor(line.series.style.color.native.cgColor)
                context.fillEllipse(in: dot)
                context.setStrokeColor(NSColor.textBackgroundColor.cgColor)
                context.setLineWidth(1.5)
                context.strokeEllipse(in: dot)
            }
            context.restoreGState()
        }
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
