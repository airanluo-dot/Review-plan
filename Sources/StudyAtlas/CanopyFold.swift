import Foundation

/// A fold changes the membership of one projection of the *same* tree.
/// Establish identity correspondence off the drawing thread. Never attempt
/// to morph between independent libraries or across different roots.
public struct CanopyFold: Sendable {
    private let compact: Canopy
    private let expanded: Canopy
    private let opening: Bool
    private let paired: [Int]
    private let added: [Bool]
    private let sweep: CGFloat

    public init?(from before: Canopy, to after: Canopy) {
        guard before.root == after.root, before.placements.count != after.placements.count else { return nil }
        let opening = before.placements.count < after.placements.count
        let compact = opening ? before : after
        let expanded = opening ? after : before
        var pairs = [Int]()
        var extras = [Bool](repeating: true, count: expanded.placements.count)
        pairs.reserveCapacity(compact.placements.count)
        var distance: CGFloat = 0
        for a in compact.placements {
            guard let i = expanded.index(for: a.id), i > (pairs.last ?? -1) else { return nil }
            let b = expanded.placements[i]
            guard a.center.y == b.center.y, a.depth == b.depth,
                a.stem?.representative == b.stem?.representative
            else { return nil }
            distance = max(distance, abs(a.center.x - b.center.x) + abs(a.frame.width - b.frame.width) / 2)
            pairs.append(i)
            extras[i] = false
        }
        self.compact = compact
        self.expanded = expanded
        self.opening = opening
        self.paired = pairs
        self.added = extras
        self.sweep = distance
    }

    public func frame(at progress: CGFloat) -> Frame {
        let t = min(1, max(0, progress))
        let extent = opening ? t : 1 - t
        // Interpolate disjoint intervals at each fixed depth. Their gaps
        // stay positive by convexity. Only after they reach their final
        // positions are the newly exposed descendants allowed to appear.
        let spacing = atlasEase(extent, from: 0, to: 0.56)
        let disclosure = atlasEase(extent, from: 0.56, to: 1)
        return Frame(plan: self, spacing: spacing, disclosure: disclosure)
    }

    public struct Frame: Sendable {
        fileprivate let plan: CanopyFold
        let spacing: CGFloat
        let disclosure: CGFloat

        public var cameraProgress: CGFloat { plan.opening ? spacing : 1 - spacing }
        public var layout: Canopy { spacing < 1 ? plan.compact : plan.expanded }

        public func visible(in region: CGRect) -> [Int] {
            let margin = spacing < 1 ? plan.sweep * spacing : 0
            return layout.visible(in: region.insetBy(dx: -margin, dy: 0))
        }

        public func opacity(at index: Int) -> CGFloat {
            spacing == 1 && plan.added[index] ? disclosure : 1
        }

        func badge(at index: Int) -> CGFloat {
            guard
                spacing < 1 && plan.compact.placements[index].folded
                    && !plan.expanded.placements[plan.paired[index]].folded
            else { return 1 }
            return 1 - atlasEase(spacing, from: 0, to: 0.48)
        }

        public func placement(at index: Int) -> Canopy.Placement {
            if spacing == 1 { return plan.expanded.placements[index] }
            let a = plan.compact.placements[index]
            if spacing == 0 { return a }
            let b = plan.expanded.placements[plan.paired[index]]
            func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * spacing }
            func align(_ x: CGPoint, _ y: CGPoint) -> CGPoint { CGPoint(x: mix(x.x, y.x), y: x.y) }
            let center = align(a.center, b.center)
            let width = mix(a.frame.width, b.frame.width)
            let frame = CGRect(x: center.x - width / 2, y: a.frame.minY, width: width, height: a.frame.height)
            let parent = a.parent.flatMap { p in b.parent.map { align(p, $0) } }
            let stem = a.stem.flatMap { p in
                b.stem.map {
                    Canopy.Stem(
                        representative: p.representative, base: align(p.base, $0.base), top: align(p.top, $0.top))
                }
            }
            return Canopy.Placement(
                id: a.id, depth: a.depth, center: center, frame: frame, parent: parent,
                parentRadius: a.parentRadius, parentIndex: a.parentIndex, priority: a.priority, ordinal: a.ordinal,
                stem: stem, folded: a.folded)
        }
    }
}
