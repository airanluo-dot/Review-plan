#if os(macOS)
import AppKit
import CoreText

extension CurveColor {
    public var native: NSColor {
        switch self {
        case .blue: return .systemBlue
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .purple: return .systemPurple
        case .pink: return .systemPink
        case .teal: return .systemTeal
        case .red: return .systemRed
        case .indigo: return .systemIndigo
        }
    }
}

extension CurveStroke {
    private var pattern: [CGFloat] {
        switch self {
        case .solid: return []
        case .dash: return [7, 5]
        case .dot: return [1, 5]
        }
    }
    public func apply(to context: CGContext) {
        context.setLineDash(phase: 0, lengths: pattern)
    }
}

/// The reader, canvas, lesson PDF and interactive plot share vector drawing.
/// Coordinates are in points from the top left, including for flipped NSImage.
@MainActor
public enum PlotRenderer {
    public static func draw(_ frame: PlotFrame, in context: CGContext, compact: Bool = false) {
        let size = frame.size
        let bounds = CGRect(origin: .zero, size: size)
        let background = NSColor.textBackgroundColor.cgColor
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        context.setFillColor(background)
        context.fill(bounds)
        let origin = frame.screenPoint(x: 0, y: 0)
        let axisX = min(max(origin.x, 0), bounds.width)
        let axisY = min(max(origin.y, 0), bounds.height)
        let font: CGFloat = compact ? 10 : 11

        context.beginPath()
        for x in frame.xTicks {
            let p = frame.screenPoint(x: x, y: 0).x
            context.move(to: CGPoint(x: p, y: 0))
            context.addLine(to: CGPoint(x: p, y: size.height))
        }
        for y in frame.yTicks {
            let p = frame.screenPoint(x: 0, y: y).y
            context.move(to: CGPoint(x: 0, y: p))
            context.addLine(to: CGPoint(x: size.width, y: p))
        }
        context.setLineWidth(0.6)
        context.setStrokeColor(NSColor.separatorColor.cgColor)
        context.strokePath()
        context.setLineWidth(1)
        context.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
        context.move(to: CGPoint(x: axisX, y: 0))
        context.addLine(to: CGPoint(x: axisX, y: size.height))
        context.move(to: CGPoint(x: 0, y: axisY))
        context.addLine(to: CGPoint(x: size.width, y: axisY))
        context.strokePath()

        let labelColor = NSColor.secondaryLabelColor.cgColor
        let below = min(max(axisY + font + 3, font + 1), size.height - 4)
        for x in frame.xTicks {
            let p = frame.screenPoint(x: x, y: 0).x
            let label = tick(x, span: frame.window.width)
            let w = CGFloat(label.count) * font * 0.65
            if p > w / 2 && p < size.width - w / 2 {
                text(label, at: CGPoint(x: p - w / 2, y: below), color: labelColor, size: font, context: context)
            }
        }
        for y in frame.yTicks where y != 0 {
            let p = frame.screenPoint(x: 0, y: y).y
            let label = tick(y, span: frame.window.height)
            let w = CGFloat(label.count) * font * 0.65
            if p > font && p < size.height - font && abs(p - below) > font {
                let left = min(max(4, axisX - w - 4), size.width - w - 2)
                text(label, at: CGPoint(x: left, y: p + font / 3), color: labelColor, size: font, context: context)
            }
        }
        for layer in frame.layers {
            let style = layer.series.style
            let color = style.color.native.cgColor
            context.beginPath()
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.setStrokeColor(color)
            context.setLineWidth(compact ? min(2, style.thickness) : style.thickness)
            style.stroke.apply(to: context)
            for subpath in layer.paths where subpath.count > 1 { context.addLines(between: subpath) }
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
            for point in layer.endpoints {
                let r: CGFloat = compact ? 2.5 : 3
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r))
            }
            for hole in layer.holes {
                let r: CGFloat = compact ? 3 : 4
                let dot = CGRect(x: hole.x - r, y: hole.y - r, width: 2 * r, height: 2 * r)
                context.setFillColor(background)
                context.fillEllipse(in: dot)
                context.strokeEllipse(in: dot)
            }
        }
    }

    private static func tick(_ value: Double, span: Double) -> String {
        let precision = max(4, min(16, Int(ceil(log10(max(1, abs(value) / span)))) + 3))
        return MathNumber.format(value, precision: precision)
    }

    private static func text(
        _ string: String, at origin: CGPoint, color: CGColor, size: CGFloat, context: CGContext
    ) {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: string,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                ]))
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(color)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
    }

    static func attachment(_ plot: FunctionPlot, size em: CGFloat, previewHeight: CGFloat?) throws
        -> (cell: NSTextAttachment, captions: [String])
    {
        let width = previewHeight.map { min(290, max(96, ($0 - 12) * 1.57)) } ?? min(468, max(260, em * 24))
        let chart = CGSize(width: width, height: width * 0.625)
        let frame = try PlotFrame(window: plot.window, series: plot.series(), size: chart, compact: true)
        let legend = PlotLegend(plot: plot, frame: frame, preview: previewHeight != nil)
        let rows = legend.labels.count
        let size = CGSize(
            width: chart.width, height: chart.height + CGFloat(rows + legend.parameters.count) * 16 + 3)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
            draw(frame, in: context, compact: true)
            context.clip(to: CGRect(origin: .zero, size: size))
            for (i, layer) in frame.layers.prefix(rows).enumerated() {
                let y = chart.height + 14 + CGFloat(i) * 16
                let style = layer.series.style
                context.setStrokeColor(style.color.native.cgColor)
                context.setLineWidth(2)
                style.stroke.apply(to: context)
                context.move(to: CGPoint(x: 4, y: y - 4))
                context.addLine(to: CGPoint(x: 26, y: y - 4))
                context.strokePath()
                text(
                    legend.labels[i], at: CGPoint(x: 32, y: y), color: NSColor.labelColor.cgColor, size: 11,
                    context: context)
            }
            for (index, value) in legend.parameters.enumerated() {
                let y = chart.height + 14 + CGFloat(index + rows) * 16
                text(
                    value, at: CGPoint(x: 4, y: y), color: NSColor.secondaryLabelColor.cgColor, size: 11,
                    context: context)
            }
            return true
        }
        image.cacheMode = .never
        image.accessibilityDescription = plot.accessibilityLabel
        let cell = FormulaCell(image: image, descent: 0)
        cell.setAccessibilityLabel(plot.accessibilityLabel)
        let attachment = NSTextAttachment(fileWrapper: nil)
        attachment.attachmentCell = cell
        attachment.bounds = CGRect(origin: .zero, size: size)
        return (attachment, legend.captions)
    }
}
#endif
