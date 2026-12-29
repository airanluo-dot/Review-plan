import AppKit
import QuartzCore
import StudyMath

/// A burst of pointer, gesture or slider updates launches at most one new
/// geometry job per display tick. Submit the first change without added latency.
/// Hidden windows can still produce a correct synchronous layout/capture cycle.
@MainActor final class FunctionDisplayDriver: NSObject {
    private weak var surface: FunctionView?
    private var link: CADisplayLink?
    private var waiting = false

    func request(_ view: FunctionView) {
        guard view.window?.occlusionState.contains(.visible) == true, !view.isHiddenOrHasHiddenAncestor else {
            stop()
            view.prepareFrame()
            return
        }
        if link == nil {
            surface = view
            let next = view.displayLink(target: self, selector: #selector(tick(_:)))
            link = next
            next.add(to: .main, forMode: .common)
            view.prepareFrame()
        } else {
            waiting = true
        }
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard let surface, waiting else { stop(); return }
        waiting = false
        surface.prepareFrame()
    }

    func stop(flush: Bool = false) {
        link?.invalidate()
        link = nil
        if flush && waiting { surface?.prepareFrame() }
        waiting = false
        surface = nil
    }
}

/// Only a narrow transparent strip changes while inspecting the same curve.
/// The backing layer of the parent retains its axes, labels and vector plot.
/// AppKit's standard composition path also works without a discrete GPU.
@MainActor final class FunctionTraceStrip: NSView {
    struct Mark {
        let y: CGFloat
        let color: CurveColor
    }

    private var marks = [Mark]()
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    func position(at x: CGFloat, height: CGFloat, marks: [Mark]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = CGRect(x: x - 7, y: 0, width: 14, height: height)
        self.marks = marks
        isHidden = false
        needsDisplay = true
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
        context.setLineDash(phase: 0, lengths: [4, 4])
        context.move(to: CGPoint(x: bounds.midX, y: 0))
        context.addLine(to: CGPoint(x: bounds.midX, y: bounds.height))
        context.strokePath()
        context.setLineDash(phase: 0, lengths: [])
        for mark in marks {
            let dot = CGRect(x: bounds.midX - 4, y: mark.y - 4, width: 8, height: 8)
            context.setFillColor(mark.color.native.cgColor)
            context.fillEllipse(in: dot)
            context.setStrokeColor(NSColor.textBackgroundColor.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: dot)
        }
    }
}
