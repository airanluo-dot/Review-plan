import Foundation

/// An ordered, bottom-up tree. Each contour describes occupied x intervals at
/// successive depths. Siblings can share unused space, never a label rectangle.
public struct Canopy: Sendable {
    public struct Placement: Sendable, Equatable {
        public let id: String
        public let depth: Int
        public let center: CGPoint
        public let frame: CGRect
        public let parent: CGPoint?
        let parentRadius: CGFloat
        public let folded: Bool
    }

    public let root: String
    public let placements: [Placement]
    public let bounds: CGRect
    private let indices: [String: Int]
    private let rows: [[Int]]
    private static let firstGap: CGFloat = 96
    private static let nextGap: CGFloat = 80

    public init(tree: AtlasTree, root requested: String = AtlasTree.root, folded: Set<String> = []) throws {
        let root = tree.nodes[requested]?.isFile == false ? requested : AtlasTree.root
        var plan = TreePlan()
        _ = try plan.measure(root, tree: tree, folded: folded, depth: 0)
        var placements = [Placement]()
        var indices = [String: Int]()
        var rows = [[Int]]()
        var bounds = CGRect.null
        var stack: [(String, CGPoint?, Int)] = [(root, nil, 0)]
        while let (id, parent, depth) = stack.popLast() {
            try Task.checkCancellation()
            guard let node = tree.nodes[id], let dimensions = plan.sizes[id] else { continue }
            let center = CGPoint(
                x: (parent?.x ?? 0) + (plan.offsets[id] ?? 0),
                y: depth == 0 ? 0 : -Self.firstGap - CGFloat(depth - 1) * Self.nextGap)
            let frame = CGRect(
                x: center.x - dimensions.width / 2, y: center.y - dimensions.height / 2,
                width: dimensions.width, height: dimensions.height)
            let collapsed = folded.contains(id) && !node.children.isEmpty
            if rows.count == depth { rows.append([]) }
            rows[depth].append(placements.count)
            indices[id] = placements.count
            bounds = bounds.union(frame)
            placements.append(
                Placement(
                    id: id, depth: depth, center: center, frame: frame, parent: parent,
                    parentRadius: (node.parent.flatMap { plan.sizes[$0]?.height } ?? 0) * 0.5,
                    folded: collapsed))
            if !collapsed {
                for child in node.children.reversed() { stack.append((child, center, depth + 1)) }
            }
        }
        self.root = root
        self.indices = indices
        self.placements = placements
        self.rows = rows
        self.bounds = bounds.union(CGRect(x: -86, y: 0, width: 172, height: 53)).insetBy(dx: -10, dy: -8)
    }

    public func placement(for id: String) -> Placement? { indices[id].map { placements[$0] } }

    /// Include a connector whose endpoints are both offscreen. Parent and child
    /// columns preserve order, so their center ranges are monotonic within a row.
    public func visible(in rect: CGRect, minimumDistance: CGFloat = 0) -> [Int] {
        guard rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite else {
            return []
        }
        var result = [Int]()
        for row in rows {
            guard let i = row.first else { continue }
            let first = placements[i]
            let yMax = first.parent?.y ?? first.center.y
            guard rect.maxY >= first.center.y - 32, rect.minY <= yMax + 55 else { continue }
            var low = 0
            var high = row.count
            while low < high {
                let mid = (low + high) / 2
                let node = placements[row[mid]]
                if max(node.center.x, node.parent?.x ?? node.center.x) < rect.minX - 132 {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            var last = -CGFloat.infinity
            for j in low..<row.count {
                let item = placements[row[j]]
                if min(item.center.x, item.parent?.x ?? item.center.x) > rect.maxX + 132 { break }
                if item.center.x - last >= minimumDistance || j == row.count - 1 {
                    result.append(row[j])
                    last = item.center.x
                }
            }
        }
        return result
    }
}

private struct TreePlan {
    struct Band { var left: CGFloat; var right: CGFloat }
    var sizes = [String: CGSize]()
    var offsets = [String: CGFloat]()

    mutating func measure(_ id: String, tree: AtlasTree, folded: Set<String>, depth: Int) throws -> [Band] {
        try Task.checkCancellation()
        guard let node = tree.nodes[id] else { return [] }
        let size = Self.dimensions(node, isRoot: depth == 0, isFolded: folded.contains(id))
        sizes[id] = size
        let own = Band(left: -size.width / 2, right: size.width / 2)
        guard !node.children.isEmpty, !folded.contains(id) else { return [own] }
        var occupied = [Band]()
        var last: CGFloat = 0
        for child in node.children {
            let shape = try measure(child, tree: tree, folded: folded, depth: depth + 1)
            let gap: CGFloat = depth == 0 ? 46 : (depth == 1 ? 32 : 17)
            var shift: CGFloat = 0
            for i in 0..<min(shape.count, occupied.count) {
                shift = max(shift, occupied[i].right + gap - shape[i].left)
            }
            for (i, band) in shape.enumerated() {
                let next = Band(left: band.left + shift, right: band.right + shift)
                if i == occupied.count {
                    occupied.append(next)
                } else {
                    occupied[i].left = min(next.left, occupied[i].left)
                    occupied[i].right = max(next.right, occupied[i].right)
                }
            }
            offsets[child] = shift
            last = shift
        }
        let middle =
            node.children.count == 1 && depth > 0 ? (depth.isMultiple(of: 2) ? CGFloat(14) : -14) : last * 0.5
        for child in node.children { offsets[child, default: 0] -= middle }
        return [own] + occupied.map { Band(left: $0.left - middle, right: $0.right - middle) }
    }

    static func dimensions(_ node: AtlasNode, isRoot: Bool, isFolded: Bool) -> CGSize {
        let units = node.title.unicodeScalars.prefix(30).reduce(CGFloat.zero) { partial, ch in
            partial + (ch.isASCII ? (ch == " " ? 4 : 8.1) : 14.6)
        }
        let extra: CGFloat = isRoot ? 60 : (node.isFile ? 44 : (isFolded ? 87 : 58))
        let width = max(isRoot ? 124 : 84, min(228, ceil(units + extra)))
        return CGSize(width: width, height: isRoot ? 46 : (node.kind == .course ? 40 : 34))
    }
}
