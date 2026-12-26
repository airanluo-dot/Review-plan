import Foundation

/// Rebuild only after committed geometry changes. Entries reference the node array
/// by drawing order. No sorting by UUID is needed for hit testing or layering.
struct CanvasIndex {
    private struct Cell: Hashable {
        let x: Int
        let y: Int

        init(x: Int, y: Int) { self.x = x; self.y = y }

        init(_ x: CGFloat, _ y: CGFloat) {
            self.x = Int(floor(x / 512))
            self.y = Int(floor(y / 512))
        }
    }

    private var cells = [Cell: [Int]]()
    private var indices = [UUID: Int]()
    private let frames: [CGRect]
    private(set) var bounds = CGRect.null

    init(_ nodes: [CanvasNode]) {
        frames = nodes.map(\.frame)
        indices.reserveCapacity(nodes.count)
        for (i, node) in nodes.enumerated() {
            indices[node.id] = i
            bounds = bounds.union(node.frame)
            let start = Cell(node.frame.minX, node.frame.minY)
            let end = Cell(node.frame.maxX, node.frame.maxY)
            for y in start.y...end.y {
                for x in start.x...end.x {
                    cells[Cell(x: x, y: y), default: []].append(i)
                }
            }
        }
    }

    func index(of id: UUID) -> Int? { indices[id] }

    func bounds(of ids: Set<UUID>) -> CGRect {
        ids.reduce(into: CGRect.null) { rect, id in
            if let index = indices[id] { rect = rect.union(frames[index]) }
        }
    }

    func hit(at point: CGPoint) -> Int? {
        guard bounds.contains(point), let bucket = cells[Cell(point.x, point.y)] else { return nil }
        return bucket.last { frames[$0].contains(point) }
    }

    /// Clamp to occupied bounds before converting untrusted floating-point
    /// coordinates to integer cells. Avoid enumerating huge sparse grids.
    func query(_ area: CGRect) -> [Int] {
        guard !bounds.isNull, bounds.intersects(area), !area.isNull else { return [] }
        if area.contains(bounds) { return Array(frames.indices) }
        let clipped = area.intersection(bounds)
        guard clipped.minX.isFinite, clipped.minY.isFinite, clipped.maxX.isFinite, clipped.maxY.isFinite else {
            return []
        }
        let start = Cell(clipped.minX, clipped.minY)
        let end = Cell(clipped.maxX, clipped.maxY)
        let count = (end.x - start.x + 1) * (end.y - start.y + 1)
        if count > cells.count / 2 || frames.count < 16 {
            return frames.indices.filter { frames[$0].intersects(area) }
        }
        var candidates = Set<Int>()
        for y in start.y...end.y {
            for x in start.x...end.x {
                if let bucket = cells[Cell(x: x, y: y)] { candidates.formUnion(bucket) }
            }
        }
        return candidates.filter { frames[$0].intersects(area) }.sorted()
    }

    /// Preserve at least a point of visual separation in a dense, zoomed-out
    /// board. Glyphs in an overview must remain distinguishable at 1× scale.
    func overviewRects(at visible: [Int], viewport: CanvasViewport) -> [CGRect] {
        let scale = viewport.scale
        let origin = viewport.translation
        return visible.map { i in
            let frame = frames[i]
            return CGRect(
                x: (frame.origin.x * scale + origin.x).rounded(),
                y: (frame.origin.y * scale + origin.y).rounded(),
                width: max(1, floor(frame.size.width * scale) - 1),
                height: max(1, floor(frame.size.height * scale) - 1))
        }
    }

    /// A live drag shifts references into or out of view without rebuilding the grid.
    func visible(in area: CGRect, moving ids: Set<UUID>, by delta: CGSize) -> [Int] {
        guard !ids.isEmpty, delta != .zero else { return query(area) }
        let shifted = Set(ids.compactMap { indices[$0] })
        let stationary = query(area).filter { !shifted.contains($0) }
        let moving = query(area.offsetBy(dx: -delta.width, dy: -delta.height)).filter { shifted.contains($0) }
        return (stationary + moving).sorted()
    }

    /// Snap the group as a whole, preserving relative positions. The tolerance
    /// is converted from screen points to world points by the caller.
    func snap(_ group: CGRect, excluding ids: Set<UUID>, in area: CGRect, tolerance: CGFloat) -> CanvasGuides {
        guard !group.isNull, tolerance > 0 else { return CanvasGuides() }
        let excluded = Set(ids.compactMap { indices[$0] })
        var result = CanvasGuides()
        for index in query(area) where !excluded.contains(index) {
            let target = frames[index]
            result.snapX(source: group, target: target, tolerance: tolerance)
            result.snapY(source: group, target: target, tolerance: tolerance)
        }
        return result
    }
}

struct CanvasGuides: Equatable {
    private(set) var vertical: CGFloat?
    private(set) var horizontal: CGFloat?
    private(set) var adjustment = CGSize.zero

    mutating func snapX(source: CGRect, target: CGRect, tolerance: CGFloat) {
        for anchor in [source.minX, source.midX, source.maxX] {
            for candidate in [target.minX, target.midX, target.maxX] {
                let delta = candidate - anchor
                if abs(delta) <= tolerance && (vertical == nil || abs(delta) < abs(adjustment.width)) {
                    adjustment.width = delta
                    vertical = candidate
                }
            }
        }
    }

    mutating func snapY(source: CGRect, target: CGRect, tolerance: CGFloat) {
        for anchor in [source.minY, source.midY, source.maxY] {
            for candidate in [target.minY, target.midY, target.maxY] {
                let delta = candidate - anchor
                if abs(delta) <= tolerance && (horizontal == nil || abs(delta) < abs(adjustment.height)) {
                    adjustment.height = delta
                    horizontal = candidate
                }
            }
        }
    }
}
