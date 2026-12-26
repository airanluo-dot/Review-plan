import Foundation

extension Canopy.Placement {
    /// Route long lateral spans through the free corridor between rows. Starting
    /// a single cubic at the centers lets sufficiently wide arcs cut across siblings.
    public var branch: AtlasCurve? {
        guard let parent else { return nil }
        // A course and a loose file in the first row can have different
        // heights. Clear the tallest neighbor before descending to its sibling.
        let landing = depth == 1 ? max(frame.maxY, center.y + 20) : frame.maxY
        let tip = stem?.base ?? CGPoint(x: center.x, y: landing)
        let start = CGPoint(x: parent.x, y: parent.y - parentRadius)
        let gap = start.y - tip.y
        return AtlasCurve(
            start,
            CGPoint(x: start.x, y: start.y - gap * 0.52),
            CGPoint(x: tip.x, y: tip.y + gap * 0.52),
            tip)
    }
    /// A smooth side shoot, attached to the real parent via the shared stem.
    public var twig: AtlasCurve? {
        guard let stem else { return nil }
        let sign: CGFloat = center.x < stem.base.x ? -1 : 1
        let a = CGPoint(x: stem.base.x, y: center.y + 23)
        let d = CGPoint(x: center.x - sign * frame.width / 2, y: center.y)
        return AtlasCurve(a, CGPoint(x: a.x, y: a.y - 16), CGPoint(x: d.x - sign * 16, y: d.y), d)
    }

}

/// Wide, flat folders may have many thousands of off-screen children. Only
/// coalesce strokes with the same projected entry, middle and exit on screen.
/// Identity, hit testing and the selected trail are independent of this cache.
public struct CanopyStrokeBins {
    private struct Trace: Hashable {
        let x0: Int, x1: Int, y0: Int, y1: Int, ym: Int, layer: Int
    }

    private var rendered = Set<Trace>()
    private let viewport: CGRect
    public init(in viewport: CGRect) { self.viewport = viewport }

    public mutating func accept(_ arm: AtlasCurve, layer: Int) -> Bool {
        guard arm.a.x.isFinite, arm.a.y.isFinite, arm.d.x.isFinite, arm.d.y.isFinite,
            min(arm.a.y, arm.d.y) <= viewport.maxY, max(arm.a.y, arm.d.y) >= viewport.minY
        else { return false }
        let left = max(viewport.minX, min(arm.a.x, arm.d.x))
        let right = min(viewport.maxX, max(arm.a.x, arm.d.x))
        guard right >= left else { return false }
        let width = arm.d.x - arm.a.x
        guard width.isFinite, abs(width) > 0.01 else { return true }
        func ordinate(at x: CGFloat) -> CGFloat {
            // Invert x(t) = a.x + (d.x-a.x) (3t²-2t³) of the vertical-tangent
            // canopy curve. Evaluate close to the endpoint to limit cancellation.
            let u = min(1, max(0, (x - arm.a.x) / width))
            let t: CGFloat
            if u < 1e-8 {
                t = sqrt(u / 3)
            } else if u > 1 - 1e-8 {
                t = 1 - sqrt((1 - u) / 3)
            } else {
                t = 0.5 - sin(asin(1 - 2 * u) / 3)
            }
            let r = 1 - t
            return r * r * r * arm.a.y + 3 * r * r * t * arm.b.y + 3 * r * t * t * arm.c.y + t * t * t * arm.d.y
        }
        let l = ordinate(at: left), r = ordinate(at: right)
        guard l.isFinite, r.isFinite, min(l, r) <= viewport.maxY, max(l, r) >= viewport.minY else { return false }
        let mid = ordinate(at: (left + right) * 0.5)
        guard mid.isFinite else { return false }
        func bucket(_ value: CGFloat) -> Int {
            Int((max(-1e12, min(1e12, value)) * 1.5).rounded())
        }
        let key = Trace(
            x0: bucket(left), x1: bucket(right), y0: bucket(l), y1: bucket(r), ym: bucket(mid), layer: layer)
        return rendered.insert(key).inserted
    }
}
