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
    public let representative: String
    init(ids: [String], frame: CGRect, fold: CGRect?, representative: String? = nil) {
        self.ids = ids
        self.frame = frame
        self.fold = fold
        self.representative = representative ?? ids.first ?? ""
    }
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
        highlights: Set<String> = [], hovered: String? = nil, resources: AtlasResources? = nil
    ) -> [AtlasHit] {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
            camera.isValid
        else { return [] }
        let painter = AtlasPainter(
            context: context, tree: tree, camera: camera, selected: selected,
            highlights: highlights, hovered: hovered, size: size, appearance: appearance,
            resources: resources ?? AtlasResources())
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
    private struct Stroke: Hashable { let color: NSColor; let width: CGFloat }
    private var strokes = [Stroke: CGMutablePath]()
    private var strokeOrder = [Stroke]()
    private let resources: AtlasResources
    let transform: AtlasTransform
    var hits = [AtlasHit]()
    var isOverview: Bool { scale < 0.42 }
    var detail: CGFloat { atlasEase(scale, from: 0.42, to: 0.70) }
    var labelScale: CGFloat {
        // The graph never stops scaling. Above 500% keep symbols and text in
        // a safe native drawing range, with continuous first derivative.
        scale <= 5 ? scale : 5 - 8 * expm1(-(scale - 5) / 8)
    }

    init(
        context: CGContext, tree: AtlasTree, camera: AtlasCamera, selected: String?, highlights: Set<String>,
        hovered: String?, size: CGSize, appearance: NSAppearance, resources: AtlasResources
    ) {
        self.context = context
        self.tree = tree
        self.selected = selected
        self.highlights = highlights
        self.hovered = hovered
        self.size = size
        self.camera = camera
        self.scale = camera.scale
        self.transform = AtlasTransform(camera, size: size)
        self.resources = resources
        resources.prepare(for: appearance)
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
        return hits
    }

    func screen(_ point: CGPoint) -> CGPoint { transform.project(point) }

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

    func symbol(_ name: String, in rect: CGRect, color: NSColor, opacity: CGFloat = 1) {
        guard rect.width > 0, rect.height > 0, opacity > 0,
            let icon = resources.symbol(name, color: color)
        else { return }
        let factor = min(rect.width / max(1, icon.size.width), rect.height / max(1, icon.size.height))
        let target = self.rect(
            at: CGPoint(x: rect.midX, y: rect.midY), width: icon.size.width * factor,
            height: icon.size.height * factor)
        icon.draw(
            in: target, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
    }

    func text(
        _ label: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular,
        color: NSColor = .labelColor, align: NSTextAlignment = .left, digits: Bool = false
    ) {
        guard rect.width > 1, rect.height > 1 else { return }
        // Resolve glyphs at a consistent optical size. Scale outlines in
        // the destination context so a continuous gesture reuses shaping.
        let font = resources.font(weight: weight, digits: digits)
        let ratio = size / font.pointSize
        guard ratio > 0 && ratio.isFinite else { return }
        func line(_ value: String) -> CTLine { resources.line(value, font: font) }
        var output = line(label)
        var width = CGFloat(CTLineGetTypographicBounds(output, nil, nil, nil))
        if width * ratio > rect.width {
            guard let clipped = CTLineCreateTruncatedLine(output, Double(rect.width / ratio), .end, line("…"))
            else {
                return
            }
            output = clipped
            width = CGFloat(CTLineGetTypographicBounds(output, nil, nil, nil))
        }
        let x = align == .center ? rect.midX - width * ratio / 2 : rect.minX
        let y = rect.midY + (font.ascender + font.descender) * ratio / 2
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.scaleBy(x: ratio, y: -ratio)
        context.textMatrix = .identity
        context.textPosition = .zero
        context.setFillColor(color.cgColor)
        CTLineDraw(output, context)
        context.restoreGState()
    }

    /// One visual, one hit rectangle and one accessibility element per
    /// summary. The next resolution grows in vacant space, never over text.
    func drawDensity(_ groups: [AtlasDensity.Group]) {
        for group in groups {
            let target = group.frame
            guard target.intersects(visible) else { continue }
            let key = group.representative
            let active = selected.map(group.ids.contains) == true
            let related = !highlights.isEmpty && group.ids.contains { highlights.contains($0) }
            let color = active || related ? NSColor.controlAccentColor : hue(key)
            let center = CGPoint(x: target.midX, y: target.midY)
            let value = group.growth
            let frame = rect(
                at: center, width: max(0.1, target.width * value), height: max(0.1, target.height * value))
            hits.append(AtlasHit(ids: group.ids, frame: target, fold: nil, representative: key))
            let count = group.ids.count
            let fill = background.blended(withFraction: active ? 0.26 : 0.10, of: color) ?? background
            let edge = color.withAlphaComponent(highContrast || active ? 1 : 0.66)
            let weight: CGFloat = active || key == hovered || related ? 2 : 1
            context.saveGState()
            context.setAlpha(min(1, value * 2))
            roundRect(frame, radius: frame.height / 2, fill: fill, border: edge, width: weight * value)
            let opacity = atlasEase(value, from: 0.38, to: 0.94)
            if opacity > 0 {
                if count > 1 {
                    let textValue = String(count)
                    let fontSize = min(
                        12, frame.height * 0.64, (frame.width - 3) / (CGFloat(textValue.count) * 0.64))
                    if fontSize > 0 {
                        text(
                            textValue, in: frame, size: fontSize, weight: .semibold,
                            color: NSColor.labelColor.withAlphaComponent(opacity), align: .center, digits: true)
                    }
                } else if let node = tree.nodes[key] {
                    let inset = frame.height * 0.14
                    symbol(node.symbol, in: frame.insetBy(dx: inset, dy: inset), color: color, opacity: opacity)
                }
            }
            context.restoreGState()
        }
    }

    /// Morph a single compact icon into its full label. Never fade between
    /// two independently positioned or independently hittable card layers.
    func card(at center: CGPoint, dimensions: CGSize) -> CGRect {
        let amount = detail
        let w = dimensions.width * labelScale, h = dimensions.height * labelScale
        return rect(at: center, width: 22 + amount * (w - 22), height: 17 + amount * (h - 17))
    }

    func between(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: a.minX + t * (b.minX - a.minX), y: a.minY + t * (b.minY - a.minY),
            width: a.width + t * (b.width - a.width), height: a.height + t * (b.height - a.height))
    }
}

/// Bounded, window-local vector resources. An appearance change drops the
/// resolved palette. Titles never leave memory or survive a library change.
@MainActor public final class AtlasResources {
    private struct SymbolKey: Hashable { let name: String; let color: NSColor }
    private struct TypeStyle: Hashable { let weight: CGFloat; let digits: Bool }
    private struct LabelKey: Hashable { let text: String; let font: NSFont }
    private var appearance: NSAppearance.Name?
    private var icons = [SymbolKey: NSImage]()
    private var fonts = [TypeStyle: NSFont]()
    private var lines = [LabelKey: CTLine]()

    public init() {}

    public func clear() {
        lines.removeAll()
        fonts.removeAll()
        icons.removeAll()
    }

    fileprivate func prepare(for appearance: NSAppearance) {
        if self.appearance != appearance.name {
            clear()
            self.appearance = appearance.name
        }
        if lines.count > 1024 { lines.removeAll(keepingCapacity: true) }
        if icons.count > 128 { icons.removeAll(keepingCapacity: true) }
    }

    fileprivate func symbol(_ name: String, color: NSColor) -> NSImage? {
        let key = SymbolKey(name: name, color: color)
        if let icon = icons[key] { return icon }
        let settings = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard
            let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(settings)
        else { return nil }
        icons[key] = icon
        return icon
    }

    fileprivate func font(weight: NSFont.Weight, digits: Bool) -> NSFont {
        let style = TypeStyle(weight: weight.rawValue, digits: digits)
        if let value = fonts[style] { return value }
        let font =
            digits
            ? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: weight)
            : NSFont.systemFont(ofSize: 13.5, weight: weight)
        fonts[style] = font
        return font
    }

    fileprivate func line(_ text: String, font: NSFont) -> CTLine {
        let key = LabelKey(text: text, font: font)
        if let value = lines[key] { return value }
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
        let line = CTLineCreateWithAttributedString(attributed)
        lines[key] = line
        return line
    }
}
#endif
