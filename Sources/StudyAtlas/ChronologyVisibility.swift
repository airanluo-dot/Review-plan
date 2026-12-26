import Foundation

extension Chronology {
    /// Indices into Layout. Pins reference placements by their exact projected timestamps.
    public struct Visible: Sendable {
        public let placements: [Int]
        public let segments: [Int]
        public let pins: [Int]
    }

    /// Closed bounds also represent points and horizontal or vertical lines. CGRect's empty
    /// intersection rules would lose these, including a viewport narrower than one world ULP.
    fileprivate struct Box: Sendable {
        var left = CGFloat.infinity
        var top = CGFloat.infinity
        var right = -CGFloat.infinity
        var bottom = -CGFloat.infinity

        mutating func include(_ other: Box) {
            left = min(left, other.left)
            right = max(right, other.right)
            top = min(top, other.top)
            bottom = max(bottom, other.bottom)
        }

        func intersects(_ other: Box) -> Bool {
            right >= other.left && left <= other.right && bottom >= other.top && top <= other.bottom
        }

        static func branch(_ segment: Segment) -> Box {
            let a = segment.from
            var b = segment.to
            if segment.isTerminal {
                // A renderer may limit the card's screen size, extending the final
                // Bézier past its model-space endpoint as far as the card center.
                b.x += (b.x < 0 ? -1 : 1) * Chronology.cardSize.width / 2
            }
            return Box(left: min(a.x, b.x), top: min(a.y, b.y), right: max(a.x, b.x), bottom: max(a.y, b.y))
        }
    }

    /// Fixed-size blocks bound the cost of panning without sorting or building
    /// a new spatial tree on every fractional change of the temporal scale.
    struct VisibilityIndex: Sendable {
        fileprivate struct Block: Sendable {
            var bounds = Box()
            var bits: UInt64 = 0
        }

        fileprivate let cards: [Box]
        fileprivate let paths: [Block]

        init(placements: [Placement], segments: [Segment]) {
            var cards = [Box]()
            cards.reserveCapacity((placements.count + 63) / 64)
            for start in stride(from: 0, to: placements.count, by: 64) {
                var bounds = Box()
                for i in start..<min(start + 64, placements.count) {
                    let center = placements[i].center
                    // Left and right events interleave. Bounding the radial distance
                    // skips distant columns even when the viewport crosses the axis.
                    let x = abs(center.x)
                    bounds.include(Box(left: x, top: center.y, right: x, bottom: center.y))
                }
                cards.append(bounds)
            }
            self.cards = cards

            var paths = [Block]()
            paths.reserveCapacity((segments.count + 63) / 64)
            var previous = 0
            var current = 0
            for start in stride(from: 0, to: segments.count, by: 64) {
                var block = Block()
                for i in start..<min(start + 64, segments.count) {
                    let segment = segments[i]
                    let peer = previous + (i - current)
                    // Adjacent files can repeat whole stretches of a shared branch.
                    // Keep every original path for selection, index one copy for drawing.
                    if peer >= current || !segment.sharesGeometry(with: segments[peer]) {
                        block.bits |= 1 << (i - start)
                        block.bounds.include(Box.branch(segment))
                    }
                    if segment.isTerminal {
                        previous = current
                        current = i + 1
                    }
                }
                paths.append(block)
            }
            self.paths = paths
        }
    }
}

extension Chronology.Segment {
    fileprivate func sharesGeometry(with other: Self) -> Bool {
        from == other.from && to == other.to && isTerminal == other.isTerminal
    }

    fileprivate func close(to other: Self, tolerance: CGFloat) -> Bool {
        abs(from.x - other.from.x) < tolerance && abs(from.y - other.from.y) < tolerance
            && abs(to.x - other.to.x) < tolerance && abs(to.y - other.to.y) < tolerance
    }
}

extension Chronology.Layout {
    /// If several timestamps project to one pixel, preserve the leading
    /// instant. Its follower can appear after there is room for both radii.
    /// Use original times, even when the previous mark is outside the clip.
    func radius(for index: Int, scale: CGFloat, selected selectedIndex: Int?) -> CGFloat {
        if selectedIndex == index { return 7 }
        let item = placements[index]
        let distance = pinIntervals[item.sourceIndex] * axis.pointsPerSecond * scale
        let progress = atlasEase(distance, from: 7, to: 15)
        var radius: CGFloat = 5.5 * progress
        if let selectedIndex {
            let clearance = abs(item.axisY - placements[selectedIndex].axisY) * scale
            radius = min(radius, max(0, clearance - 8))
        }
        return radius
    }

    /// Conservative world-space culling for vector rendering. Use the camera's
    /// padded viewport. Positive minimumDistance combines nearby axis pins and
    /// shared lines closer than one quarter of that distance at both ends.
    public func visible(
        in rect: CGRect, minimumDistance: CGFloat = 0, selected: String? = nil,
        includeBranches: Bool = true
    ) -> Chronology.Visible {
        guard !rect.isNull, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite,
            rect.maxX.isFinite, rect.maxY.isFinite, minimumDistance.isFinite
        else { return .init(placements: [], segments: [], pins: []) }
        let box = Chronology.Box(left: rect.minX, top: rect.minY, right: rect.maxX, bottom: rect.maxY)
        let selectedIndex = selected.flatMap { positions[$0] }.flatMap { $0 >= 0 ? $0 : nil }
        let selectedPath = selectedIndex.map { placements[$0].segmentRange } ?? 0..<0
        return .init(
            placements: visibleCards(box),
            segments: includeBranches
                ? visibleSegments(box, tolerance: minimumDistance / 4, selected: selectedPath) : [],
            pins: visiblePins(box, spacing: max(0, minimumDistance), selected: selectedIndex))
    }

    private func visibleCards(_ box: Chronology.Box) -> [Int] {
        let left = box.left - Chronology.cardSize.width / 2
        let right = box.right + Chronology.cardSize.width / 2
        let radial = Chronology.Box(
            left: max(0, left, -right), top: box.top - Chronology.cardSize.height / 2,
            right: max(-left, right), bottom: box.bottom + Chronology.cardSize.height / 2)
        var visible = [Int]()
        for (block, bounds) in index.cards.enumerated() where bounds.intersects(radial) {
            let start = block * 64
            for i in start..<min(start + 64, placements.count) {
                let p = placements[i].center
                if p.x >= left && p.x <= right && p.y >= radial.top && p.y <= radial.bottom {
                    visible.append(i)
                }
            }
        }
        return visible
    }

    private func visibleSegments(_ box: Chronology.Box, tolerance: CGFloat, selected: Range<Int>) -> [Int] {
        var visible = [Int]()
        // Keep one recent sample per part of the branch. In a tightly compressed
        // span thousands of unequal timestamps can project into the same pixel.
        var recent = [Int](repeating: -1, count: 4)
        for (block, group) in index.paths.enumerated() where group.bounds.intersects(box) {
            var bits = group.bits
            while bits != 0 {
                let i = block * 64 + bits.trailingZeroBitCount
                bits &= bits - 1
                let line = segments[i]
                guard Chronology.Box.branch(line).intersects(box) else { continue }
                if tolerance > 0 && !line.isTerminal {
                    let kind: Int
                    if line.from.x == 0 {
                        kind = 0
                    } else if line.from.x == line.to.x {
                        kind = 1
                    } else if line.from.y == line.to.y {
                        kind = 2
                    } else {
                        kind = 3
                    }
                    let last = recent[kind]
                    if last >= 0 && line.close(to: segments[last], tolerance: tolerance) { continue }
                    recent[kind] = i
                }
                if !selected.isEmpty && selected.contains(where: { line.sharesGeometry(with: segments[$0]) }) {
                    continue
                }
                visible.append(i)
            }
        }
        // A selected file can own a shared segment suppressed in the background index.
        for i in selected where Chronology.Box.branch(segments[i]).intersects(box) {
            visible.append(i)
        }
        return visible
    }

    private func visiblePins(_ box: Chronology.Box, spacing: CGFloat, selected: Int?) -> [Int] {
        guard box.left <= 0 && box.right >= 0 else { return [] }
        func lowerBound(_ y: CGFloat, from start: Int) -> Int {
            var lo = start, hi = placements.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if placements[mid].axisY < y { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        var visible = [Int]()
        var i = lowerBound(box.top, from: 0)
        while i < placements.count && placements[i].axisY <= box.bottom {
            if let selected, selected > i, placements[selected].axisY <= box.bottom,
                placements[selected].axisY - placements[i].axisY < spacing
            {
                i = selected
            }
            visible.append(i)
            let y = placements[i].axisY
            i += 1
            if spacing > 0 && i < placements.count && placements[i].axisY - y < spacing {
                i = lowerBound(max(y.nextUp, y + spacing), from: i)
            }
        }
        return visible
    }
}
