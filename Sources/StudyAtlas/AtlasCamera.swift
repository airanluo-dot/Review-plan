import Foundation

/// Coordinates are relative to a local origin. Small pans survive even when a world
/// coordinate is much larger than a pixel. Never form huge graphics contexts.
public struct AtlasCamera: Codable, Sendable, Equatable {
    public static let precisionRange: ClosedRange<Double> = -400...400
    public private(set) var exponent: Double = 0
    public private(set) var origin = CGPoint.zero
    public private(set) var offset = CGPoint.zero
    public var scale: CGFloat { CGFloat(exp2(exponent)) }

    private struct TierSpacing: Codable, Sendable, Equatable {
        let base: CGFloat
        let amount: CGFloat
        var isValid: Bool { base > 0 && base <= 1 && (0...0.68).contains(amount) }
    }
    private var tiers: TierSpacing?
    // Align a stable semantic level to the fitted view. Never quantize the camera itself.
    private(set) var fittedExponent: Double?

    /// Only hierarchy rows get extra breathing room when a very broad tree
    /// is fitted. Labels keep their original aspect ratio. The timeline and
    /// all projections at 100% or above are strictly uniform.
    public var rowScale: CGFloat { vertical(at: scale) }

    private func vertical(at s: CGFloat) -> CGFloat {
        guard let tiers, s < 1 else { return s }
        // The derivative of y² with respect to s² is at least 1 - 2a².
        // Keeping a ≤ 0.68 makes the response monotone through every scale.
        let lift = tiers.amount * (1 - s * s) * s / hypot(s, tiers.base * 0.43)
        return hypot(s, lift)
    }

    public init() {}

    public var isValid: Bool {
        Self.precisionRange.contains(exponent) && tiers?.isValid != false
            && fittedExponent.map(Self.precisionRange.contains) != false
            && [origin.x, origin.y, offset.x, offset.y].allSatisfy { $0.isFinite && abs($0) < 1e205 }
    }

    public func project(_ p: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: (p.x - origin.x) * scale + offset.x + size.width / 2,
            y: (p.y - origin.y) * rowScale + offset.y + size.height / 2)
    }

    public func world(_ p: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: origin.x + (p.x - size.width / 2 - offset.x) / scale,
            y: origin.y + (p.y - size.height / 2 - offset.y) / rowScale)
    }

    public mutating func pan(_ delta: CGSize) {
        guard delta.width.isFinite && delta.height.isFinite else { return }
        let next = CGPoint(x: offset.x + delta.width, y: offset.y + delta.height)
        guard abs(next.x) < 1e200 && abs(next.y) < 1e200 else { return }
        offset = next
        recenter()
    }

    /// Change scale without moving the world point under the pointer.
    public mutating func zoom(by stops: Double, at point: CGPoint, size: CGSize) {
        guard stops.isFinite, point.x.isFinite, point.y.isFinite else { return }
        let target = min(Self.precisionRange.upperBound, max(Self.precisionRange.lowerBound, exponent + stops))
        guard target != exponent else { return }
        let factor = CGFloat(exp2(target - exponent))
        let rowFactor = tiers == nil ? factor : vertical(at: CGFloat(exp2(target))) / rowScale
        let pivot = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        let updated = CGPoint(
            x: pivot.x + (offset.x - pivot.x) * factor,
            y: pivot.y + (offset.y - pivot.y) * rowFactor)
        guard updated.x.isFinite, updated.y.isFinite else { return }
        offset = updated
        exponent = target
        recenter()
    }

    /// Pin an exact world point to a screen location. Used when an axis changes length.
    public mutating func pin(_ world: CGPoint, to point: CGPoint, size: CGSize) {
        guard world.x.isFinite, world.y.isFinite, point.x.isFinite, point.y.isFinite else { return }
        origin = world
        offset = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
    }

    public mutating func focus(on point: CGPoint, scale: CGFloat? = nil) {
        guard point.x.isFinite, point.y.isFinite else { return }
        origin = point
        offset = .zero
        if let scale, scale.isFinite && scale > 0 {
            exponent = min(400, max(-400, log2(Double(scale))))
        }
    }

    public mutating func fit(_ bounds: CGRect, size: CGSize, padding: CGFloat = 30, maximumScale: CGFloat = 1.4) {
        guard size.width > 0, size.height > 0, !bounds.isNull && !bounds.isInfinite else { return }
        tiers = nil
        let factor = min(
            max(1, size.width - 2 * padding) / max(1, bounds.width),
            max(1, size.height - 2 * padding) / max(1, bounds.height))
        focus(on: CGPoint(x: bounds.midX, y: bounds.midY), scale: min(maximumScale, factor))
        fittedExponent = exponent
    }

    public mutating func fitTree(_ bounds: CGRect, size: CGSize, padding: CGFloat = 20) {
        let cap = AtlasLabels.fitLimit(
            outerCenter: (bounds.width - Canopy.minimumLabelWidth) * 0.5,
            viewportWidth: size.width, timeline: false)
        fit(bounds, size: size, padding: padding, maximumScale: min(1.4, cap))
        guard scale < 0.73, bounds.height > 0, size.height > 2 * padding else { return }
        let limit = (size.height - 2 * padding) / bounds.height
        let amount = min(0.68, max(0, (0.73 - scale) * 1.7), sqrt(max(0, limit * limit - scale * scale)))
        guard amount > 0.001 else { return }
        tiers = TierSpacing(base: scale, amount: amount)
    }

    /// Blend the lens used when fitting a window around a fold. Intermediate
    /// cameras are for display only and are never written to preferences.
    public func interpolating(to other: AtlasCamera, progress: CGFloat) -> AtlasCamera {
        guard progress.isFinite && progress > 0 else { return self }
        guard progress < 1 else { return other }
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + progress * (b - a) }
        var frame = self
        frame.exponent = blend(exponent, other.exponent)
        frame.origin = CGPoint(x: blend(origin.x, other.origin.x), y: blend(origin.y, other.origin.y))
        frame.offset = CGPoint(x: blend(offset.x, other.offset.x), y: blend(offset.y, other.offset.y))
        if let fallback = tiers ?? other.tiers {
            let a = tiers?.base ?? fallback.base, b = other.tiers?.base ?? fallback.base
            frame.tiers = TierSpacing(
                base: min(1, exp2(blend(log2(a), log2(b)))),
                amount: blend(tiers?.amount ?? 0, other.tiers?.amount ?? 0))
        }
        return frame
    }

    /// Use only for culling. Precision for rendering comes from project(), not from rect origins.
    public func visible(in size: CGSize, padding: CGFloat = 0) -> CGRect {
        let p = world(CGPoint(x: -padding, y: -padding), size: size)
        return CGRect(
            origin: p,
            size: CGSize(
                width: (size.width + 2 * padding) / scale,
                height: (size.height + 2 * padding) / rowScale))
    }

    private mutating func recenter() {
        // Recover the low-order remainder in screen points. Dropping it here makes fine
        // trackpad motions vanish after repeated magnification.
        func transfer(_ p: CGFloat, _ delta: CGFloat, _ zoom: CGFloat) -> (CGFloat, CGFloat) {
            guard abs(delta) > 2048 else { return (p, delta) }
            let candidate = p - delta / zoom
            guard candidate.isFinite, abs(candidate) < 1e200 else { return (p, delta) }
            return (candidate, delta + (candidate - p) * zoom)
        }
        (origin.x, offset.x) = transfer(origin.x, offset.x, scale)
        (origin.y, offset.y) = transfer(origin.y, offset.y, rowScale)
    }
}

/// Evaluate magnification once per frame. Work relative to the exact camera
/// origin so a fractional drag survives even at extreme magnification.
struct AtlasTransform: Sendable {
    let origin: CGPoint
    let center: CGPoint
    let xScale: CGFloat
    let yScale: CGFloat

    init(_ camera: AtlasCamera, size: CGSize) {
        origin = camera.origin
        center = CGPoint(x: camera.offset.x + size.width / 2, y: camera.offset.y + size.height / 2)
        xScale = camera.scale
        yScale = camera.rowScale
    }

    func project(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - origin.x) * xScale + center.x, y: (p.y - origin.y) * yScale + center.y)
    }
}
