import Foundation

/// A single, continuous level of detail. Each mark stays at its document's
/// projected point. A change of camera origin, a different order of drawing
/// or a cell boundary cannot move it to a different file.
public struct AtlasDensity: Sendable {
    public struct Group: Sendable {
        public let ids: [String]
        public let frame: CGRect
        public let growth: CGFloat
        public let representative: String

        /// Reserve most of the width before transferring ownership. Even
        /// the first interactive frame has room to read a count.
        var expansion: CGFloat { atlasEase(growth, from: 0.45, to: 0.68) }
        var outline: CGRect {
            let width = 8 + (frame.width - 8) * expansion
            let height = 8 + (frame.height - 8) * expansion
            return CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
        }

        var countSize: CGFloat {
            let rect = outline
            return min(12, rect.height * 0.64, (rect.width - 3) / (CGFloat(String(ids.count).count) * 0.64))
        }
    }

    public struct Layer: Sendable {
        public let opacity: CGFloat
        public let interactive: Bool
        public let groups: [Group]
    }

    public var layers: [Layer] { [Layer(opacity: 1, interactive: true, groups: groups)] }

    private struct Member: Sendable {
        let point: CGPoint
        let onScreen: Bool
        let rank: UInt64
        let side: Int
        let cell: Int
        let next: Int
        let disclosure: CGFloat
    }

    private struct Cell: Sendable {
        var head = -1
        var winner = -1
        var highest: UInt64 = 0
    }

    private let transform: AtlasTransform
    private let separateSides: Bool
    private let pitch: CGSize
    private let viewport: CGRect
    private let padded: CGRect
    private let columns: Int
    private var serial = 0
    // Geometry is a plain value array. Neighbor queries never copy or
    // retain filenames; read the identifiers once when assigning hits.
    private var members = [Member]()
    private var keys = [String]()
    private var cells: [Cell]

    public init(camera: AtlasCamera, size: CGSize, separateSides: Bool = false, capacity: Int = 0) {
        transform = AtlasTransform(camera, size: size)
        self.separateSides = separateSides
        // Ease from spacious counts into individually addressable file icons.
        // At 42% even the minimum separation of two cards admits both.
        let space = 1 - atlasEase(transform.xScale, from: 0.10, to: AtlasLabels.overviewLimit)
        let width = 25 + 24 * space
        let height = 20 + 10 * space
        pitch = CGSize(width: width, height: height)
        viewport = CGRect(origin: .zero, size: size)
        padded = viewport.insetBy(dx: -2 * width, dy: -2 * height)
        // Cells are a bounded acceleration structure only. No geometry or
        // membership is computed from their origins. Leave a two-cell halo.
        columns = 5 + Int(min(4096, max(1, padded.width / width)))
        let rows = 5 + Int(min(4096, max(1, padded.height / height)))
        cells = Array(repeating: Cell(), count: columns * rows)
        let estimate = max(0, min(capacity, 65_536))
        members.reserveCapacity(estimate)
        keys.reserveCapacity(estimate)
    }

    public mutating func add(
        _ id: String, at world: CGPoint, ordinal: Int? = nil, tier: Int = 0, disclosure: CGFloat = 1
    ) {
        let order = ordinal ?? serial
        serial += 1
        guard disclosure > 0 else { return }
        var point = transform.project(world)
        let side = separateSides ? (world.x < 0 ? -1 : 1) : 0
        if side != 0 { point.x += Self.gutter(for: world.x, scale: transform.xScale) }
        guard point.x >= padded.minX && point.x < padded.maxX && point.y >= padded.minY && point.y < padded.maxY
        else { return }
        let x = Int(min(4096, (point.x - padded.minX) / pitch.width))
        let y = Int(min(4096, (point.y - padded.minY) / pitch.height))
        let key = (y + 2) * columns + x + 2
        let index = members.count
        let rank = Self.rank(order, tier)
        var cell = cells[key]
        let visible = point.x >= 0 && point.y >= 0 && point.x < viewport.width && point.y < viewport.height
        let member = Member(
            point: point, onScreen: visible, rank: rank, side: side, cell: key, next: cell.head,
            disclosure: disclosure)
        members.append(member)
        keys.append(id)
        cell.head = index
        cell.highest = max(cell.highest, rank)
        if disclosure > 0.5 && (cell.winner < 0 || members[cell.winner].rank < rank) {
            cell.winner = index
        }
        cells[key] = cell
    }

    /// At overview scale reserve enough room for a count on either
    /// side of the spine. Use exactly the same displacement for the label,
    /// its anchor and the endpoint of the corresponding path.
    static func gutter(for x: CGFloat, scale: CGFloat) -> CGFloat {
        let shift = max(0, AtlasLabels.spineReserve - min(Chronology.firstColumn, abs(x)) * scale)
        return x < 0 ? -shift : shift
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
                guard cell.highest > member.rank else { continue }
                var other = cell.head
                while other >= 0 {
                    let candidate = members[other]
                    if candidate.rank > member.rank && candidate.side == member.side {
                        let dx = abs(candidate.point.x - member.point.x) / pitch.width
                        let dy = abs(candidate.point.y - member.point.y) / pitch.height
                        // A new point first clears the previous target, then
                        // materializes in that reserved space. No crossfade overlap.
                        let reserve = candidate.disclosure >= 0.5 ? 0 : 1.26 - 0.52 * candidate.disclosure
                        distance = min(distance, max(dx, dy, reserve))
                        if distance <= 1 { return 0 }
                    }
                    other = candidate.next
                }
            }
        }
        return atlasEase(distance, from: 1, to: 1.26) * atlasEase(member.disclosure, from: 0.5, to: 1)
    }

    /// Input and accessibility see only usable targets. While a new marker is
    /// still small, its members remain on an established one, exactly once.
    public var groups: [Group] { markers.filter { !$0.ids.isEmpty } }

    /// The renderer can additionally draw emerging anchors without labels or
    /// hit rectangles. Both sets use the same distance test and footprint.
    var markers: [Group] {
        guard !members.isEmpty else { return [] }
        var occupants = [Int](repeating: -1, count: cells.count)
        var pending = [(index: Int, growth: CGFloat)]()
        var fallbackSides = Set<Int>()
        var hubs = [Int]()
        var growths = [CGFloat]()
        var ids = [[String]]()
        var visible = [Bool]()
        var inside = [Int](repeating: -1, count: 3)
        var sides = Set<Int>()
        for index in members.indices {
            let m = members[index]
            if m.disclosure > 0.5 && m.onScreen {
                let saved = inside[m.side + 1]
                if saved < 0 || members[saved].rank < m.rank { inside[m.side + 1] = index }
            }
            guard cells[m.cell].winner == index else { continue }
            let value = growth(for: index)
            guard value > 0 else { continue }
            if value < Self.activation {
                pending.append((index, value))
                continue
            }
            let onScreen = m.onScreen
            if onScreen { sides.insert(m.side) }
            occupants[m.cell] = hubs.count
            hubs.append(index)
            growths.append(value)
            ids.append([])
            visible.append(onScreen)
        }

        // If a narrow slice is all that is visible, the only representative
        // may be outside it. Keep a target at the highest-priority visible file instead.
        // Ordinary pans never pull a marker along the edge of the window.
        for index in inside where index >= 0 && !sides.contains(members[index].side) {
            let member = members[index]
            sides.insert(member.side)
            fallbackSides.insert(member.side)
            for j in hubs.indices where members[hubs[j]].side == member.side {
                occupants[members[hubs[j]].cell] = -1
                growths[j] = 0
            }
            occupants[member.cell] = hubs.count
            hubs.append(index)
            growths.append(1)
            ids.append([])
            visible.append(true)
        }

        // At overview scale hundreds of members can occupy one cell. Build
        // its shortlist once rather than walking the same 25 cells per file.
        // A candidate outside this halo has squared distance at least r².
        let expected = members.count / max(1, hubs.count)
        if expected >= 8 {
            for i in ids.indices { ids[i].reserveCapacity(expected) }
        }
        let radius = min(pitch.width * 2, pitch.height * 3.1)
        var candidates = [Int]()
        var ranges = [Range<Int>?](repeating: nil, count: cells.count)
        candidates.reserveCapacity(hubs.count * 12)
        // Assign to the nearest visible anchor. The original ordering within
        // each group is retained for keyboard and accessibility navigation.
        for index in members.indices {
            let m = members[index]
            guard m.disclosure > 0.5 else { continue }
            let cell = m.cell
            let own = occupants[cell]
            if own >= 0 && hubs[own] == index {
                ids[own].append(keys[index])
                continue
            }
            let isInside = m.onScreen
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
            let range: Range<Int>
            if let saved = ranges[cell] {
                range = saved
            } else {
                let start = candidates.count
                for dy in -2...2 {
                    let mid = cell + dy * columns
                    for key in (mid - 2)...(mid + 2) {
                        let candidate = occupants[key]
                        if candidate >= 0 { candidates.append(candidate) }
                    }
                }
                range = start..<candidates.count
                ranges[cell] = range
            }
            for i in range { consider(candidates[i]) }
            // At the edge of a sparse neighborhood an even closer marker
            // may be just beyond the acceleration grid. Keep ownership
            // independent of the grid phase while panning.
            if best < 0 || minimum > radius * radius {
                for j in hubs.indices { consider(j) }
            }
            if best >= 0 { ids[best].append(keys[index]) }
        }
        func marker(_ index: Int, _ ids: [String], _ growth: CGFloat) -> Group {
            let center = members[index].point
            // Width depends on available space, not the instantaneous count.
            // Moving the second file out must not resize its former target.
            let width = min(pitch.width - 3, AtlasLabels.maximumSummaryWidth)
            let height = min(pitch.height - 3, 24)
            let frame = CGRect(
                x: center.x - width * 0.5, y: center.y - height * 0.5, width: width, height: height)
            return Group(ids: ids, frame: frame, growth: growth, representative: keys[index])
        }
        var result = [Group]()
        result.reserveCapacity(hubs.count + pending.count)
        for i in hubs.indices where !ids[i].isEmpty {
            result.append(marker(hubs[i], ids[i], growths[i]))
        }
        for hint in pending where !fallbackSides.contains(members[hint.index].side) {
            result.append(marker(hint.index, [], hint.growth))
        }
        return result
    }

    static let activation: CGFloat = 0.64
}

func atlasEase(_ value: CGFloat, from low: CGFloat, to high: CGFloat) -> CGFloat {
    let t = min(1, max(0, (value - low) / (high - low)))
    return t * t * (3 - 2 * t)
}
