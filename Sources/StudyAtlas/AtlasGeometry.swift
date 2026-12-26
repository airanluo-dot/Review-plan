import Foundation

/// Prevent unbounded world coordinates from reaching a finite path rasterizer.
/// Subdivision preserves the original cubic even when both ends are off screen.
public struct AtlasCurve: Sendable, Equatable {
    public let a: CGPoint
    public let b: CGPoint
    public let c: CGPoint
    public let d: CGPoint

    public init(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        self.a = a; self.b = b; self.c = c; self.d = d
    }

    public func drawVisible(in rect: CGRect, _ draw: (AtlasCurve) -> Void) {
        if !crosses(rect) { return }
        if smallEnough { draw(self); return }
        var pending = [self]
        while let candidate = pending.popLast() {
            if !candidate.crosses(rect) { continue }
            if candidate.smallEnough { draw(candidate); continue }
            let left = midpoint(candidate.a, candidate.b)
            let mid = midpoint(candidate.b, candidate.c)
            let right = midpoint(candidate.c, candidate.d)
            let p = midpoint(left, mid), q = midpoint(mid, right)
            let split = midpoint(p, q)
            let first = AtlasCurve(candidate.a, left, p, split)
            let last = AtlasCurve(split, q, right, candidate.d)
            if last != candidate { pending.append(last) }
            if first != candidate { pending.append(first) }
        }
    }

    private var smallEnough: Bool {
        max(abs(a.x), abs(a.y), abs(b.x), abs(b.y), abs(c.x), abs(c.y), abs(d.x), abs(d.y)) < 30000
    }

    private func crosses(_ rect: CGRect) -> Bool {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite, c.x.isFinite, c.y.isFinite, d.x.isFinite,
            d.y.isFinite
        else { return false }
        return min(a.x, b.x, c.x, d.x) <= rect.maxX && max(a.x, b.x, c.x, d.x) >= rect.minX
            && min(a.y, b.y, c.y, d.y) <= rect.maxY && max(a.y, b.y, c.y, d.y) >= rect.minY
    }

    private func midpoint(_ p: CGPoint, _ q: CGPoint) -> CGPoint {
        CGPoint(x: p.x * 0.5 + q.x * 0.5, y: p.y * 0.5 + q.y * 0.5)
    }
}
