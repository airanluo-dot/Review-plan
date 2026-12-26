import Foundation

/// A single, continuous level of detail. Each mark stays at its document's
/// projected point. A change of camera origin, a different order of drawing
/// or a cell boundary cannot move it to a different file.
public struct AtlasDensity: Sendable {
    public struct Group: Sendable {
        public fileprivate(set) var ids: [String]
        public let frame: CGRect
        public let growth: CGFloat
        public let representative: String
    }

    public struct Layer: Sendable {
        public let opacity: CGFloat
        public let interactive: Bool
        public let groups: [Group]
    }

    public var layers: [Layer] { [Layer(opacity: 1, interactive: true, groups: groups)] }

    private struct Member: Sendable {
        let id: String
        let point: CGPoint
        let rank: UInt64
        let side: Int
        let cell: Int
        let next: Int
    }

    private struct Cell: Sendable {
        var head = -1
        var winner = -1
        var marker = -1
    }

    private let transform: AtlasTransform
    private let separateSides: Bool
    private let pitch: CGSize
    private let viewport: CGRect
    private let padded: CGRect
    private let columns: Int
    private let sideShift: CGFloat
    private var members = [Member]()
    private var cells: [Cell]

    public init(camera: AtlasCamera, size: CGSize, separateSides: Bool = false) {
        transform = AtlasTransform(camera, size: size)
        self.separateSides = separateSides
        // Ease from spacious counts into individually addressable file icons.
        // At 44% even the minimum separation of two cards admits both.
        let space = 1 - atlasEase(transform.xScale, from: 0.10, to: 0.42)
        let width = 25 + 24 * space
        let height = 20 + 10 * space
        pitch = CGSize(width: width, height: height)
        sideShift = separateSides ? max(0, 32 - Chronology.firstColumn * transform.xScale) : 0
        viewport = CGRect(origin: .zero, size: size)
        padded = viewport.insetBy(dx: -2 * width, dy: -2 * height)
        // Cells are a bounded acceleration structure only. No geometry or
        // membership is computed from their origins. Leave a two-cell halo.
        columns = 5 + Int(min(4096, max(1, padded.width / width)))
        let rows = 5 + Int(min(4096, max(1, padded.height / height)))
        cells = Array(repeating: Cell(), count: columns * rows)
    }

    public mutating func add(_ id: String, at world: CGPoint, ordinal: Int? = nil, tier: Int = 0) {
        var point = transform.project(world)
        let side = separateSides ? (world.x < 0 ? -1 : 1) : 0
        if side != 0 {
            let x = (world.x - transform.origin.x) * transform.xScale
            let bias = max(sideShift, 32 - abs(world.x * transform.xScale))
            point.x = x + transform.center.x + CGFloat(side) * bias
        }
        guard padded.contains(point) else { return }
        let x = Int(min(4096, (point.x - padded.minX) / pitch.width))
        let y = Int(min(4096, (point.y - padded.minY) / pitch.height))
        let key = (y + 2) * columns + x + 2
        let index = members.count
        let rank = Self.rank(ordinal ?? index, tier)
        let member = Member(id: id, point: point, rank: rank, side: side, cell: key, next: cells[key].head)
        members.append(member)
        cells[key].head = index
        let other = cells[key].winner
        if other < 0 || members[other].rank < rank { cells[key].winner = index }
    }

    /// Mix the immutable file order, avoiding strips of consecutive winners.
    /// This is a drawing priority only. IDs and their source order never change.
    private static func rank(_ ordinal: Int, _ tier: Int) -> UInt64 {
        var v = UInt64(truncatingIfNeeded: ordinal) &+ 0x9e37_79b9_7f4a_7c15
        v = (v ^ (v >> 30)) &* 0xbf58_476d_1ce4_e5b9
        v = (v ^ (v >> 27)) &* 0x94d0_49bb_1331_11eb
        return UInt64(clamping: min(255, tier)) << 56 | ((v ^ (v >> 31)) >> 8)
    }

    /// All higher-priority points participate, even those too small to draw.
    /// So an emerging marker cannot cause its neighbor to blink out. Within one
    /// cell only its maximum can grow. A two-cell halo covers the full easing interval.
    private func growth(for index: Int) -> CGFloat {
        let member = members[index]
        var distance: CGFloat = 1.26
        for dy in -2...2 {
            let mid = member.cell + dy * columns
            for key in (mid - 2)...(mid + 2) {
                let cell = cells[key]
                guard cell.winner >= 0 && members[cell.winner].rank > member.rank else { continue }
                var other = cell.head
                while other >= 0 {
                    let candidate = members[other]
                    if candidate.rank > member.rank && candidate.side == member.side {
                        let dx = abs(candidate.point.x - member.point.x) / pitch.width
                        let dy = abs(candidate.point.y - member.point.y) / pitch.height
                        distance = min(distance, max(dx, dy))
                        if distance <= 1 { return 0 }
                    }
                    other = candidate.next
                }
            }
        }
        return atlasEase(distance, from: 1, to: 1.26)
    }

    public var groups: [Group] {
        guard !members.isEmpty else { return [] }
        var bins = cells
        var hubs = [Int]()
        var growths = [CGFloat]()
        var ids = [[String]]()
        var visible = [Bool]()
        var inside = [Int]()
        var sides = Set<Int>()
        for index in members.indices {
            let m = members[index]
            let p = m.point
            if viewport.contains(p) { inside.append(index) }
            guard bins[m.cell].winner == index else { continue }
            let value = growth(for: index)
            guard value > 0 else { continue }
            let onScreen = viewport.contains(p)
            if onScreen { sides.insert(m.side) }
            bins[m.cell].marker = hubs.count
            hubs.append(index)
            growths.append(value)
            ids.append([])
            visible.append(onScreen)
        }

        // If a narrow slice is all that is visible, the only representative
        // may be outside it. Keep a target at the first visible file instead.
        // Ordinary pans never pull a marker along the edge of the window.
        for index in inside where !sides.contains(members[index].side) {
            let member = members[index]
            sides.insert(member.side)
            for j in hubs.indices where members[hubs[j]].side == member.side {
                bins[members[hubs[j]].cell].marker = -1
                growths[j] = 0
            }
            bins[member.cell].marker = hubs.count
            hubs.append(index)
            growths.append(1)
            ids.append([])
            visible.append(true)
        }

        // Assign to the nearest visible anchor. The original ordering within
        // each group is retained for keyboard and accessibility navigation.
        for index in members.indices {
            let m = members[index]
            let cell = m.cell
            let own = bins[cell].marker
            if own >= 0 && hubs[own] == index {
                ids[own].append(m.id)
                continue
            }
            let isInside = viewport.contains(m.point)
            var best = -1
            var minimum = CGFloat.infinity
            func consider(_ i: Int) {
                guard i >= 0 && growths[i] > 0 && (!isInside || visible[i]) else { return }
                let hub = members[hubs[i]]
                guard hub.side == m.side else { return }
                let dx = abs(m.point.x - hub.point.x)
                let dy = abs(m.point.y - hub.point.y) * 1.55
                let score = dx * dx + dy * dy + (1 - growths[i]) * pitch.width * pitch.width
                // A midpoint tie can differ by a few ULPs after rebasing a remote date.
                // Break near ties by order, never by screen coordinates or iteration order.
                let tied = abs(score - minimum) <= max(1, score) * 1e-6
                if (tied && best >= 0 && hub.rank > members[hubs[best]].rank) || (!tied && score < minimum) {
                    minimum = score
                    best = i
                }
            }
            for dy in -2...2 {
                let mid = cell + dy * columns
                for key in (mid - 2)...(mid + 2) { consider(bins[key].marker) }
            }
            if best < 0 {
                for j in hubs.indices { consider(j) }
            }
            if best >= 0 { ids[best].append(m.id) }
        }
        var groups = [Group]()
        for i in hubs.indices where !ids[i].isEmpty {
            let hub = members[hubs[i]]
            let center = hub.point
            let count = ids[i].count
            let width = min(pitch.width - 3, count > 1 ? 46 : 24)
            let height = min(pitch.height - 3, 24)
            let frame = CGRect(
                x: center.x - width * 0.5, y: center.y - height * 0.5, width: width, height: height)
            groups.append(Group(ids: ids[i], frame: frame, growth: growths[i], representative: hub.id))
        }
        return groups
    }
}

func atlasEase(_ value: CGFloat, from low: CGFloat, to high: CGFloat) -> CGFloat {
    let t = min(1, max(0, (value - low) / (high - low)))
    return t * t * (3 - 2 * t)
}
