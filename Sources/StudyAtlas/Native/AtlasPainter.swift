#if os(macOS)
import AppKit
import CoreText

extension AtlasNode {
    public var symbol: String {
        switch kind {
        case .library: return "books.vertical.fill"
        case .course: return "folder.fill"
        case .unit, .lesson: return "folder"
        case .directory: return "folder"
        case .module: return "doc.text"
        case .loose, .attachment:
            switch fileExtension {
            case "pdf": return "doc.richtext"
            case "png", "jpg", "jpeg", "tiff", "tif", "heic", "gif", "webp", "heif": return "photo"
            case "m4a", "mp3", "wav", "aac", "caf": return "waveform"
            default: return "doc.plaintext"
            }
        }
    }
}

public struct AtlasHit: Sendable {
    public let ids: [String]
    public let frame: CGRect
    public let fold: CGRect?
    public var single: String? { ids.count == 1 ? ids.first : nil }
}

/// A single immutable frame of local data. The native renderer receives no
/// file access or session object. Its hit map is exactly what it just drew.
public enum AtlasContent: Sendable {
    case tree(Canopy)
    case timeline(Chronology.Layout)

    @MainActor public func draw(
        in context: CGContext, size: CGSize, appearance: NSAppearance,
        tree: AtlasTree, camera: AtlasCamera, selected: String? = nil,
        highlights: Set<String> = [], hovered: String? = nil
    ) -> [AtlasHit] {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
            camera.isValid
        else { return [] }
        let timeline: Bool
        switch self {
        case .tree: timeline = false;
        case .timeline: timeline = true
        }
        let painter = AtlasPainter(
            context: context, tree: tree, camera: camera, selected: selected,
            highlights: highlights, hovered: hovered, size: size, appearance: appearance, timeline: timeline)
        return painter.draw(self)
    }
}

/// Immediate-mode vector drawing. No image of the map is cached or stretched.
@MainActor final class AtlasPainter {
    let context: CGContext
    let size: CGSize
    let tree: AtlasTree
    let selected: String?
    let highlights: Set<String>
    let camera: AtlasCamera
    let hovered: String?
    let visible: CGRect
    let scale: CGFloat
    let highContrast: Bool
    let dark: Bool
    let palette: [NSColor]
    let background = NSColor.textBackgroundColor
    // Per-frame resources have one exact type size, tint and display
    // environment. Never retain an old map or resample its rendered pixels.
    private struct SymbolKey: Hashable { let name: String; let size: CGFloat; let color: NSColor }
    private struct Stroke: Hashable { let color: NSColor; let width: CGFloat }
    private struct TypeStyle: Hashable { let size: CGFloat; let weight: CGFloat; let digits: Bool }
    private struct LabelKey: Hashable { let text: String; let style: TypeStyle }
    private var icons = [SymbolKey: NSImage]()
    private var strokes = [Stroke: CGMutablePath]()
    private var strokeOrder = [Stroke]()
    private var fonts = [TypeStyle: NSFont]()
    private var lines = [LabelKey: CTLine]()
    var hits = [AtlasHit]()
    var density: AtlasDensity
    var isOverview: Bool { scale < 0.56 }
    var labelScale: CGFloat {
        // The graph never stops scaling. Above 500% keep symbols and text in
        // a safe native drawing range, with continuous first derivative.
        scale <= 5 ? scale : 5 - 8 * expm1(-(scale - 5) / 8)
    }
    var overviewOpacity: CGFloat { min(1, max(0, (0.56 - scale) / 0.12)) }

    init(
        context: CGContext, tree: AtlasTree, camera: AtlasCamera, selected: String?, highlights: Set<String>,
        hovered: String?, size: CGSize, appearance: NSAppearance, timeline: Bool
    ) {
        self.context = context
        self.tree = tree
        self.selected = selected
        self.highlights = highlights
        self.hovered = hovered
        self.size = size
        self.camera = camera
        self.scale = camera.scale
        self.density = AtlasDensity(camera: camera, size: size, separateSides: timeline)
        self.visible = CGRect(origin: .zero, size: size)
        self.highContrast =
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            || appearance.name == .accessibilityHighContrastAqua
            || appearance.name == .accessibilityHighContrastDarkAqua
        dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let hues: [NSColor] = [
            dark ? .systemMint : .systemTeal, .systemOrange, .systemBlue, .systemPink, .systemIndigo, .systemGreen,
        ]
        let contrast = highContrast ? 0.32 : (dark ? 0.07 : 0.20)
        palette = hues.map { $0.blended(withFraction: contrast, of: .labelColor) ?? $0 }
    }

    func draw(_ content: AtlasContent) -> [AtlasHit] {
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.clip(to: visible)
        background.setFill()
        visible.fill()
        switch content {
        case .tree(let canopy): drawTree(canopy)
        case .timeline(let layout): drawTimeline(layout)
        }
        if isOverview { drawDensity() }
        return hits
    }

    func screen(_ point: CGPoint) -> CGPoint { camera.project(point, size: size) }

    func hue(_ id: String) -> NSColor {
        guard let item = tree.nodes[id] else { return .controlAccentColor }
        return palette[item.palette % palette.count]
    }

    func rect(at point: CGPoint, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
    }

    func roundRect(_ rect: CGRect, radius: CGFloat, fill: NSColor, border: NSColor? = nil, width: CGFloat = 1) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.setFillColor(fill.cgColor)
        context.addPath(path)
        if let border {
            context.setStrokeColor(border.cgColor)
            context.setLineWidth(width)
            context.drawPath(using: .fillStroke)
        } else {
            context.fillPath()
        }
    }

    func disc(_ point: CGPoint, radius: CGFloat, fill: NSColor) {
        guard visible.insetBy(dx: -radius, dy: -radius).contains(point) else { return }
        context.setFillColor(fill.cgColor)
        context.fillEllipse(in: rect(at: point, width: radius * 2, height: radius * 2))
    }

    func line(from: CGPoint, to: CGPoint, color: NSColor, width: CGFloat) {
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.move(to: from)
        context.addLine(to: to)
        context.strokePath()
    }

    func curve(_ value: AtlasCurve, color: NSColor, width: CGFloat) {
        value.drawVisible(in: visible.insetBy(dx: -width, dy: -width)) { piece in
            let style = Stroke(color: color, width: width)
            let path: CGMutablePath
            if let existing = strokes[style] {
                path = existing
            } else {
                path = CGMutablePath()
                strokes[style] = path
                strokeOrder.append(style)
            }
            path.move(to: piece.a)
            path.addCurve(to: piece.d, control1: piece.b, control2: piece.c)
        }
    }

    func flushBranches() {
        // Mixed-color branches may share pixels. Preserve input order across
        // frames instead of depending on a fresh Dictionary's iteration order.
        for stroke in strokeOrder {
            guard let path = strokes[stroke] else { continue }
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(stroke.width)
            context.addPath(path)
            context.strokePath()
        }
        strokes.removeAll(keepingCapacity: true)
        strokeOrder.removeAll(keepingCapacity: true)
    }

    func symbol(_ name: String, in rect: CGRect, color: NSColor) {
        let key = SymbolKey(name: name, size: rect.height, color: color)
        let icon: NSImage
        if let cached = icons[key] {
            icon = cached
        } else {
            let settings = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .medium)
                .applying(.init(paletteColors: [color]))
            guard
                let shape = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(settings)
            else { return }
            icons[key] = shape
            icon = shape
        }
        let factor = min(rect.width / max(1, icon.size.width), rect.height / max(1, icon.size.height))
        let target = self.rect(
            at: CGPoint(x: rect.midX, y: rect.midY), width: icon.size.width * factor,
            height: icon.size.height * factor)
        icon.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func text(
        _ label: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular,
        color: NSColor = .labelColor, align: NSTextAlignment = .left, digits: Bool = false
    ) {
        guard rect.width > 1, rect.height > 1 else { return }
        let style = TypeStyle(size: size, weight: weight.rawValue, digits: digits)
        let font: NSFont
        if let value = fonts[style] {
            font = value
        } else {
            font =
                digits
                ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            fonts[style] = font
        }
        func line(_ value: String) -> CTLine {
            let key = LabelKey(text: value, style: style)
            if let result = lines[key] { return result }
            let attributed = NSAttributedString(
                string: value,
                attributes: [
                    .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                ])
            let result = CTLineCreateWithAttributedString(attributed)
            lines[key] = result
            return result
        }
        var output = line(label)
        var width = CGFloat(CTLineGetTypographicBounds(output, nil, nil, nil))
        if width > rect.width {
            guard let clipped = CTLineCreateTruncatedLine(output, Double(rect.width), .end, line("…")) else {
                return
            }
            output = clipped
            width = CGFloat(CTLineGetTypographicBounds(output, nil, nil, nil))
        }
        let x = align == .center ? rect.midX - width / 2 : rect.minX
        let y = rect.midY + (font.ascender + font.descender) / 2
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        context.setFillColor(color.cgColor)
        CTLineDraw(output, context)
        context.restoreGState()
    }

    func drawDensity() {
        context.saveGState()
        defer { context.restoreGState() }
        for layer in density.layers {
            // In the split/merge interval show small position markers, never
            // two overlapping sets of numerals. The hit layer is unique.
            let detail = max(0, layer.opacity * 2 - 1)
            context.setAlpha(overviewOpacity * min(1, layer.opacity * 1.8))
            for group in layer.groups {
                let target = group.frame
                guard target.intersects(visible), let first = group.ids.first else { continue }
                let active = selected.map(group.ids.contains) == true
                let related = !highlights.isEmpty && group.ids.contains { highlights.contains($0) }
                let color = active || related ? NSColor.controlAccentColor : hue(first)
                let center = CGPoint(x: target.midX, y: target.midY)
                if overviewOpacity >= 0.5 && layer.interactive {
                    hits.append(AtlasHit(ids: group.ids, frame: target, fold: nil))
                }
                if detail == 0 {
                    disc(center, radius: 3.5, fill: color)
                    continue
                }
                let frame = rect(
                    at: center, width: 7 + (target.width - 7) * detail, height: 7 + (target.height - 7) * detail)
                let fill = background.blended(withFraction: active ? 0.28 : 0.10, of: color) ?? background
                let radius = frame.height / 2
                let edge = color.withAlphaComponent(highContrast ? 1 : 0.85)
                roundRect(
                    frame, radius: radius, fill: fill, border: edge, width: active || first == hovered ? 2 : 1)
                if detail < 0.35 { continue }
                let count = group.ids.count
                if count > 1 {
                    let value = "\(count)"
                    let fontSize = min(12, frame.height * 0.68, (frame.width - 4) / (CGFloat(value.count) * 0.65))
                    text(value, in: frame, size: fontSize, weight: .semibold, align: .center, digits: true)
                } else if let node = tree.nodes[first] {
                    let inset = frame.height * 0.17
                    symbol(node.symbol, in: frame.insetBy(dx: inset, dy: inset), color: color)
                }
            }
        }
    }
}
#endif
