#if os(macOS)
import AppKit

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
        context.fillPath()
        if let border {
            context.setStrokeColor(border.cgColor)
            context.setLineWidth(width)
            context.addPath(path)
            context.strokePath()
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
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        value.drawVisible(in: visible.insetBy(dx: -width, dy: -width)) { piece in
            context.move(to: piece.a)
            context.addCurve(to: piece.d, control1: piece.b, control2: piece.c)
            context.strokePath()
        }
    }

    func symbol(_ name: String, in rect: CGRect, color: NSColor) {
        let settings = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard
            let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
                settings)
        else { return }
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
        let font =
            digits
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = align
        let h = ceil(font.ascender - font.descender + font.leading)
        let box = CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h + 1)
        (label as NSString).draw(
            in: box, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    func drawDensity() {
        context.saveGState()
        defer { context.restoreGState() }
        for layer in density.layers {
            context.setAlpha(overviewOpacity * layer.opacity)
            for group in layer.groups {
                let frame = group.frame
                guard frame.intersects(visible), let first = group.ids.first else { continue }
                let count = group.ids.count
                let active = selected.map(group.ids.contains) == true
                let related = !highlights.isEmpty && group.ids.contains { highlights.contains($0) }
                let color = active || related ? NSColor.controlAccentColor : hue(first)
                let radius = frame.height / 2
                roundRect(
                    frame, radius: radius, fill: background, border: color.withAlphaComponent(0.85),
                    width: active || first == hovered ? 2 : 1)
                roundRect(frame, radius: radius, fill: color.withAlphaComponent(active ? 0.26 : 0.12))
                if count > 1 {
                    let value = "\(count)"
                    let fontSize = min(12, frame.height * 0.68, (frame.width - 6) / (CGFloat(value.count) * 0.65))
                    text(value, in: frame, size: fontSize, weight: .semibold, align: .center, digits: true)
                } else if let node = tree.nodes[first] {
                    let inset = frame.height * 0.17
                    symbol(node.symbol, in: frame.insetBy(dx: inset, dy: inset), color: color)
                }
                if overviewOpacity >= 0.5 && layer.interactive {
                    hits.append(AtlasHit(ids: group.ids, frame: frame, fold: nil))
                }
            }
        }
    }
}
#endif
