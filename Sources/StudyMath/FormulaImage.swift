#if os(macOS)
import AppKit
import CoreText

/// TextKit 1 asks the cell for its lower-left offset from the line's baseline.
final class FormulaCell: NSTextAttachmentCell {
    nonisolated private let descent: CGFloat

    init(image: NSImage, descent: CGFloat) {
        self.descent = descent
        super.init(imageCell: image)
    }

    required init(coder: NSCoder) {
        descent = coder.decodeDouble(forKey: "mathDescent")
        super.init(coder: coder)
    }

    override func encode(with coder: NSCoder) {
        super.encode(with: coder)
        coder.encode(Double(descent), forKey: "mathDescent")
    }

    override func draw(
        withFrame cellFrame: NSRect, in controlView: NSView?,
        characterIndex charIndex: Int, layoutManager: NSLayoutManager
    ) {
        // The surrounding glyphs can have fractional advances. Snapping only the
        // attachment's drawing rect avoids a second interpolation on 1× screens.
        let aligned = controlView?.backingAlignedRect(cellFrame, options: .alignAllEdgesNearest) ?? cellFrame
        super.draw(withFrame: aligned, in: controlView, characterIndex: charIndex, layoutManager: layoutManager)
    }

    nonisolated override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: -descent)
    }
}

/// One page-local table for both measurement and drawing. A repeated variable
/// reuses its immutable CTLine. No font objects or bitmaps enter the data model.
@MainActor
final class FormulaImage {
    private struct Key: Hashable {
        let text: String
        let italic: Bool
        let size: CGFloat
    }

    private var runs: [Key: (CTLine, GlyphExtent)] = [:]

    private func run(_ text: String, _ face: MathFace, _ size: CGFloat) -> (CTLine, GlyphExtent) {
        let key = Key(text: text, italic: face == .italic, size: size)
        if let cached = runs[key] { return cached }
        let stix = key.italic ? "STIXGeneral-Italic" : "STIXGeneral-Regular"
        let times = key.italic ? "TimesNewRomanPS-ItalicMT" : "TimesNewRomanPSMT"
        let font =
            NSFont(name: stix, size: size) ?? NSFont(name: times, size: size) ?? NSFont.systemFont(ofSize: size)
        let richText = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
        let line = CTLineCreateWithAttributedString(richText)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let advance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let bearing: CGFloat
        let width: CGFloat
        if !ink.isNull && !ink.isEmpty {
            // Italic letters and large operators can extend outside their advances.
            bearing = max(0, -ink.minX)
            width = max(advance, ink.maxX) + bearing
            ascent = max(0, ink.maxY)
            descent = max(0, -ink.minY)
        } else {
            bearing = 0
            width = advance
        }
        let extent = GlyphExtent(width: width, ascent: ascent, descent: descent, xOffset: bearing)
        runs[key] = (line, extent)
        return (line, extent)
    }

    func attachment(_ formula: MathFormula, size: CGFloat, display: Bool) -> NSTextAttachment {
        let style = MathStyle(size: size, display: display)
        let typesetter = MathTypesetter { [self] text, face, em in run(text, face, em).1 }
        let box = typesetter.layout(formula.root, style)
        let commands: [Drawing] = box.marks.map { mark in
            switch mark.shape {
            case .glyph(let text, let face, let size, let scale):
                return .line(run(text, face, size).0, at: mark.origin, verticalScale: scale)
            case .stroke(let points, let thickness):
                return .path(
                    points.map { CGPoint(x: $0.x + mark.origin.x, y: $0.y + mark.origin.y) }, width: thickness)
            }
        }
        let pad = max(1, style.em * 0.09)
        let descent = ceil(box.descent + pad)
        let bounds = NSSize(width: ceil(box.width + pad * 2), height: descent + ceil(box.ascent + pad))
        // A drawing handler preserves vector detail at backing-scale or zoom
        // changes. It captures only immutable primitives, never a text view.
        let image = NSImage(size: bounds, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / bounds.width, y: rect.height / bounds.height)
            context.translateBy(x: pad, y: descent)
            context.setFillColor(NSColor.labelColor.cgColor)
            context.setStrokeColor(NSColor.labelColor.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.textMatrix = .identity
            for command in commands { command.draw(in: context) }
            return true
        }
        image.cacheMode = .never
        image.accessibilityDescription = formula.accessibilityLabel
        let cell = FormulaCell(image: image, descent: descent)
        cell.setAccessibilityLabel(formula.accessibilityLabel)
        let attachment = NSTextAttachment(fileWrapper: nil)
        attachment.attachmentCell = cell
        attachment.bounds = NSRect(x: 0, y: -descent, width: bounds.width, height: bounds.height)
        return attachment
    }
}

private enum Drawing {
    case line(CTLine, at: CGPoint, verticalScale: CGFloat)
    case path([CGPoint], width: CGFloat)

    func draw(in context: CGContext) {
        switch self {
        case .line(let line, let point, let scale):
            context.saveGState()
            context.translateBy(x: point.x, y: point.y)
            context.scaleBy(x: 1, y: scale)
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        case .path(let points, let width):
            context.beginPath()
            context.setLineWidth(width)
            context.addLines(between: points)
            context.strokePath()
        }
    }
}
#endif
