import Foundation

/// An ordered, bottom-up tree. Each contour describes occupied x intervals at
/// successive depths. Siblings can share unused space, never a label rectangle.
public struct Canopy: Sendable {
    /// Several direct files can share a length of branch without gaining
    /// another ancestor. The stem is geometry only and has no file identity.
    public struct Stem: Sendable, Equatable {
        public let representative: String
        public let base: CGPoint
        public let top: CGPoint
    }

    public struct Placement: Sendable, Equatable {
        public let id: String
        public let depth: Int
        public let center: CGPoint
        public let frame: CGRect
        public let parent: CGPoint?
        let parentRadius: CGFloat
        let parentIndex: Int?
        let priority: Int
        let ordinal: Int
        public let stem: Stem?
        public let folded: Bool
    }

    let revision = UUID()
    public let root: String
    public let placements: [Placement]
    public let bounds: CGRect
    private let indices: [String: Int]
    private struct Span: Sendable {
        let range: Range<Int>
        let frame: CGRect
    }
    private let spans: [Span]
    private let frames: [CGRect]
    static let minimumLabelWidth: CGFloat = 84
    private static let firstGap: CGFloat = 96
    private static let nextGap: CGFloat = 80

    public init(tree: AtlasTree, root requested: String = AtlasTree.root, folded: Set<String> = []) throws {
        let root = tree.nodes[requested]?.isFile == false ? requested : AtlasTree.root
        var plan = TreePlan()
        _ = try plan.measure(root, tree: tree, folded: folded, depth: 0)
        var placements = [Placement]()
        var indices = [String: Int]()
        var frames = [CGRect]()
        var bounds = CGRect.null
        var stack: [(String, CGPoint?, Int)] = [(root, nil, 0)]
        while let (id, parent, depth) = stack.popLast() {
            try Task.checkCancellation()
            guard let node = tree.nodes[id], let dimensions = plan.sizes[id] else { continue }
            let tier = plan.stacks[id]
            let level = depth + (tier?.row ?? 0)
            let center = CGPoint(
                x: (parent?.x ?? 0) + (plan.offsets[id] ?? 0),
                y: level == 0 ? 0 : -Self.firstGap - CGFloat(level - 1) * Self.nextGap)
            let stem = tier.map { column in
                let x = (parent?.x ?? 0) + column.offset
                let y = -Self.firstGap - CGFloat(depth - 1) * Self.nextGap + 23
                return Stem(
                    representative: column.representative,
                    base: CGPoint(x: x, y: y),
                    top: CGPoint(x: x, y: y - CGFloat(column.lastRow) * Self.nextGap))
            }
            let frame = CGRect(
                x: center.x - dimensions.width / 2, y: center.y - dimensions.height / 2,
                width: dimensions.width, height: dimensions.height)
            let collapsed = folded.contains(id) && !node.children.isEmpty
            indices[id] = placements.count
            var footprint = frame
            func include(_ q: CGPoint) { footprint = footprint.union(CGRect(origin: q, size: .zero)) }
            if let stem {
                include(CGPoint(x: stem.base.x, y: center.y + 23))
                if stem.representative == id, let parent {
                    include(parent); include(stem.base); include(stem.top)
                }
            } else if let parent {
                include(parent)
            }
            frames.append(footprint)
            bounds = bounds.union(frame)
            placements.append(
                Placement(
                    id: id, depth: depth, center: center, frame: frame, parent: parent,
                    parentRadius: (node.parent.flatMap { plan.sizes[$0]?.height } ?? 0) * 0.5,
                    parentIndex: node.parent.flatMap { indices[$0] },
                    priority: depth == 0 ? 3 : (node.isFile ? 0 : 1), ordinal: node.ordinal,
                    stem: stem, folded: collapsed))
            if !collapsed {
                for child in node.children.reversed() { stack.append((child, center, depth + 1)) }
            }
        }
        self.root = root
        self.indices = indices
        self.placements = placements
        self.frames = frames
        // Traversal order keeps nearby siblings together. Index conservative
        // vector bounds, including the shared geometry of tall file clusters.
        self.spans = stride(from: 0, to: frames.count, by: 32).map { start in
            let range = start..<min(start + 32, frames.count)
            return Span(range: range, frame: frames[range].reduce(CGRect.null) { $0.union($1) })
        }
        self.bounds = bounds.insetBy(dx: -10, dy: -8)
    }

    public func index(for id: String) -> Int? { indices[id] }

    public func placement(for id: String) -> Placement? { indices[id].map { placements[$0] } }

    /// Include a connector whose endpoints are both offscreen. A closed
    /// interval still admits a viewport narrower than one world-coordinate ULP.
    public func visible(in rect: CGRect, minimumDistance: CGFloat = 0) -> [Int] {
        guard rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite else { return [] }
        func intersects(_ box: CGRect) -> Bool {
            box.minX <= rect.maxX && box.maxX >= rect.minX && box.minY <= rect.maxY && box.maxY >= rect.minY
        }
        var result = [Int]()
        var sampled = Set<Sample>()
        for span in spans where intersects(span.frame) {
            for i in span.range where intersects(frames[i]) {
                if minimumDistance > 0 {
                    let p = placements[i].center
                    let key = Sample(x: (p.x / minimumDistance).rounded(), y: (p.y / minimumDistance).rounded())
                    if !sampled.insert(key).inserted { continue }
                }
                result.append(i)
            }
        }
        return result
    }

    private struct Sample: Hashable {
        let x: CGFloat
        let y: CGFloat
    }

}

private struct TreePlan {
    struct Band { var left: CGFloat; var right: CGFloat }
    var sizes = [String: CGSize]()
    var offsets = [String: CGFloat]()
    struct Stack {
        let offset: CGFloat
        let representative: String
        let row: Int
        let lastRow: Int
    }
    var stacks = [String: Stack]()

    mutating func measure(_ id: String, tree: AtlasTree, folded: Set<String>, depth: Int) throws -> [Band] {
        try Task.checkCancellation()
        guard let node = tree.nodes[id] else { return [] }
        let size = Self.dimensions(node, isRoot: depth == 0, isFolded: folded.contains(id))
        sizes[id] = size
        let own = Band(left: -size.width / 2, right: size.width / 2)
        guard !node.children.isEmpty, !folded.contains(id) else { return [own] }
        if node.children.count >= 8, node.children.allSatisfy({ tree.nodes[$0]?.isFile == true }) {
            return [own] + (try arrangeFiles(node.children, in: tree))
        }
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

    /// Distribute a wide folder over pairs of leaves growing from common
    /// stems. Keep contour bounds for every occupied tier so neighboring
    /// folders cannot encroach on the connecting paths.
    mutating func arrangeFiles(_ children: [String], in tree: AtlasTree) throws -> [Band] {
        var widest: CGFloat = 0
        for key in children {
            try Task.checkCancellation()
            guard let file = tree.nodes[key] else { continue }
            let box = Self.dimensions(file, isRoot: false, isFolded: false)
            sizes[key] = box
            widest = max(widest, box.width)
        }
        let gutter: CGFloat = 26
        let pitch: CGFloat = (widest + gutter) * 2 + 20
        let columns = max(1, Int((sqrt(CGFloat(children.count) * 76 / pitch)).rounded()))
        let perRow = 2 * columns
        let rows = (children.count + perRow - 1) / perRow
        let left = -CGFloat(columns - 1) * pitch / 2
        var last = [Int](repeating: 0, count: columns)
        func column(_ i: Int) -> Int {
            let start = (i / perRow) * perRow
            let count = min(children.count - start, perRow)
            return i % perRow + (perRow - count) / 2
        }
        for i in children.indices { last[column(i) / 2] = i / perRow }
        for (i, key) in children.enumerated() {
            let index = column(i)
            let sign: CGFloat = index.isMultiple(of: 2) ? -1 : 1
            let offset = left + CGFloat(index / 2) * pitch
            offsets[key] = offset + sign * (gutter + (sizes[key]?.width ?? widest) / 2)
            stacks[key] = Stack(
                offset: offset, representative: children[(index / 2) * 2],
                row: i / perRow, lastRow: last[index / 2])
        }
        let radius = -left + widest + gutter
        return Array(repeating: Band(left: -radius, right: radius), count: rows)
    }

    static func dimensions(_ node: AtlasNode, isRoot: Bool, isFolded: Bool) -> CGSize {
        let units = node.title.unicodeScalars.prefix(30).reduce(CGFloat.zero) { partial, ch in
            partial + (ch.isASCII ? (ch == " " ? 4 : 8.1) : 14.6)
        }
        let extra: CGFloat = isRoot ? 60 : (node.isFile ? 44 : (isFolded ? 87 : 58))
        let width = max(isRoot ? 124 : Canopy.minimumLabelWidth, min(228, ceil(units + extra)))
        return CGSize(width: width, height: isRoot ? 46 : (node.kind == .course ? 40 : 34))
    }
}
