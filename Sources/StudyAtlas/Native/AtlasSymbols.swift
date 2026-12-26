#if os(macOS)
import AppKit

/// Never rescale a previous frame. During one draw pass the same SF Symbol
/// can occur hundreds of times at the exact same destination size and tint.
/// Share the native drawing in a layer created for this graphics context.
@MainActor struct AtlasSymbols {
    private struct Key: Hashable {
        let source: ObjectIdentifier
        let width: CGFloat
        let height: CGFloat
    }
    private var layers = [Key: CGLayer]()
    private var compatible = true

    mutating func draw(_ icon: NSImage, in target: CGRect, opacity: CGFloat, context: CGContext) {
        guard compatible, opacity == 1, target.width > 0, target.height > 0,
            max(target.width, target.height) <= 36
        else {
            icon.draw(
                in: target, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil
            )
            return
        }
        let key = Key(source: ObjectIdentifier(icon), width: target.width, height: target.height)
        let inset: CGFloat = 2
        let layer: CGLayer
        if let existing = layers[key] {
            layer = existing
        } else {
            let box = CGSize(width: ceil(target.width) + 2 * inset, height: ceil(target.height) + 2 * inset)
            guard let created = CGLayer(context, size: box, auxiliaryInfo: nil), let local = created.context,
                abs(local.ctm.a) == abs(context.ctm.a), abs(local.ctm.d) == abs(context.ctm.d)
            else {
                compatible = false
                // Some print and scaled bitmap contexts supply a layer with a
                // different native resolution. Draw the vector directly then.
                icon.draw(
                    in: target, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true,
                    hints: nil)
                return
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: local, flipped: true)
            let frame = CGRect(origin: CGPoint(x: inset, y: inset), size: target.size)
            icon.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            layers[key] = created
            layer = created
        }
        context.draw(layer, at: CGPoint(x: target.minX - inset, y: target.minY - inset))
    }
}
#endif
