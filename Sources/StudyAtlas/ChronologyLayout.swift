import Foundation

extension Chronology {
    public func layout(height: CGFloat, expansion: Double, reversed: Bool, anchor: Date) -> Layout {
        let axis = self.axis(height: height, expansion: expansion, reversed: reversed, anchor: anchor)
        guard let first = events.first else {
            return Layout(axis: axis, placements: [], segments: [], bounds: .zero, positions: [:])
        }

        // Work in ascending time. Mirroring the result, instead of reassigning lanes on reversal,
        // keeps every file on its original side, including groups of equal timestamps.
        let direction: CGFloat = reversed ? -1 : 1
        let initial = Placement(
            id: first.id, date: first.date, axisY: 0, center: .zero, parent: .zero, segmentRange: 0..<0)
        var placements = [Placement](repeating: initial, count: events.count)
        var segments = [Segment]()
        segments.reserveCapacity(events.count * 6)
        var top = CGFloat.greatestFiniteMagnitude
        var bottom = -CGFloat.greatestFiniteMagnitude
        var reach: CGFloat = 0

        for side in 0...1 {
            let count = (events.count + 1 - side) / 2
            guard count > 0 else { continue }
            let sign: CGFloat = side == 0 ? -1 : 1
            // Even-sized bundles leave a central gap for the horizontal branch.
            // O(sqrt(n)) rows by O(sqrt(n)) columns avoids a single huge line of simultaneous files.
            let bundle = max(2, 2 * Int(sqrt(Double(count) * 0.84)))
            var rows = [Row]()
            rows.reserveCapacity(count)
            for i in 0..<count {
                let timeY = direction * axis.y(for: events[2 * i + side].date)
                rows.append(Row(timeY: timeY, labelY: timeY))
            }
            Self.fanOut(&rows, bundle: bundle)
            Self.makeContour(&rows)

            var previousBottom = rows[0].labelY
            var extensionX: CGFloat = 0
            var channelFloor = -CGFloat.greatestFiniteMagnitude
            let coincident = events[side].date == events[2 * (count - 1) + side].date
            for index in rows.indices {
                let row = rows[index]
                if index > 0 {
                    let boundary = index.isMultiple(of: bundle)
                    // Any pair with overlapping vertical projections necessarily straddles
                    // cuts whose contour gap is small. Those cuts retain their full offsets.
                    let gap = row.suffixTop - previousBottom
                    let pressure = Self.coupling(gap, from: 60, to: 82)
                    if boundary {
                        extensionX += Self.columnPitch
                        // Coincident bundles already share a central opening. Otherwise
                        // route below earlier columns, leaving 8 pt clear of the cards.
                        if !coincident { channelFloor = previousBottom + Self.rowPitch / 2 }
                    }
                    // Bound this cut by its own fully extended reach. Multiplying
                    // the running offset by pressure at every row compounds small
                    // changes into a sudden collapse on long, evenly spaced runs.
                    let fullReach = CGFloat(index / bundle) * Self.columnPitch
                    extensionX = min(extensionX, fullReach * pressure)
                }
                previousBottom = max(previousBottom, row.timeY, row.labelY)
                let sourceIndex = 2 * index + side
                let event = events[sourceIndex]
                let x = Self.firstColumn + extensionX
                let center = CGPoint(x: sign * x, y: row.labelY * direction)
                let stem = CGPoint(x: 0, y: row.timeY * direction)
                let edge = CGPoint(x: sign * (x - Self.cardSize.width / 2), y: center.y)
                let channel = max(channelFloor, row.hubY) * direction
                let firstSegment = segments.count
                let parent = Self.connect(
                    id: event.id, from: stem, to: edge,
                    channel: channel, fork: row.forkY * direction, segments: &segments)
                let placement = Placement(
                    id: event.id, date: event.date, axisY: stem.y, center: center, parent: parent,
                    segmentRange: firstSegment..<segments.count)
                placements[reversed ? reverseOrder[sourceIndex] : sourceIndex] = placement
                top = min(top, center.y - Self.cardSize.height / 2, stem.y, channel)
                bottom = max(bottom, center.y + Self.cardSize.height / 2, stem.y, channel)
                reach = max(reach, x + Self.cardSize.width / 2)
            }
        }

        return Layout(
            axis: axis, placements: placements, segments: segments,
            bounds: CGRect(x: -reach, y: top, width: reach * 2, height: max(Self.cardSize.height, bottom - top)),
            positions: reversed ? reversePositions : positions)
    }

    private struct Row {
        let timeY: CGFloat
        var labelY: CGFloat
        var hubY: CGFloat = 0
        var forkY: CGFloat = 0
        var suffixTop: CGFloat = 0
    }

    /// A shared vertical collector in the empty gutter keeps long branches clear of
    /// nearer cards. Its bends shrink continuously as the card returns to its date.
    private static func connect(
        id: String, from stem: CGPoint, to edge: CGPoint, channel: CGFloat, fork: CGFloat,
        segments: inout [Segment]
    ) -> CGPoint {
        var parent = stem
        if channel != stem.y || fork != channel || edge.y != fork {
            let sign: CGFloat = edge.x < 0 ? -1 : 1
            let hub = CGPoint(x: edge.x - sign * 22, y: channel)
            if channel != stem.y {
                let bend = max(-13, min(13, (channel - stem.y) / 2))
                let start = CGPoint(x: sign * 33, y: stem.y + bend)
                let end = CGPoint(x: start.x, y: channel - bend)
                let exit = CGPoint(x: sign * 44, y: channel)
                segments.append(Segment(id: id, from: stem, to: start))
                if start != end { segments.append(Segment(id: id, from: start, to: end)) }
                segments.append(Segment(id: id, from: end, to: exit))
                segments.append(Segment(id: id, from: exit, to: hub))
            } else {
                segments.append(Segment(id: id, from: stem, to: hub))
            }
            parent = CGPoint(x: edge.x - sign * 11, y: fork)
            segments.append(Segment(id: id, from: hub, to: parent))
        }
        segments.append(Segment(id: id, from: parent, to: edge, isTerminal: true))
        return parent
    }

    /// Push neighboring cards apart from the center of each bundle. Slack between
    /// timestamps absorbs displacement before it reaches an isolated event.
    private static func fanOut(_ rows: inout [Row], bundle: Int) {
        for start in stride(from: 0, to: rows.count, by: bundle) {
            let end = min(start + bundle, rows.count)
            let lower = (start + end - 1) / 2
            let upper = (start + end) / 2
            let middle = (rows[lower].timeY + rows[upper].timeY) / 2
            if lower != upper {
                let half = push(earlier: rows[lower].timeY, later: rows[upper].timeY) / 2
                rows[lower].labelY -= half
                rows[upper].labelY += half
            }
            if lower > start {
                for index in stride(from: lower - 1, through: start, by: -1) {
                    let delta = push(earlier: rows[index].timeY, later: rows[index + 1].labelY)
                    rows[index].labelY -= delta
                }
            }
            if upper + 1 < end {
                for index in (upper + 1)..<end {
                    let delta = push(earlier: rows[index - 1].labelY, later: rows[index].timeY)
                    rows[index].labelY += delta
                }
            }

            let closeness = coupling(rows[end - 1].timeY - rows[start].timeY, from: 12, to: 120)
            for index in start..<end {
                let row = rows[index]
                rows[index].hubY = interpolate(row.timeY, middle, closeness)
                // Pairs branch from shared junctions as the group's density increases.
                let other = index ^ 1
                if other < end {
                    let peer = rows[other]
                    let pair = coupling(abs(row.timeY - peer.timeY), from: 12, to: 58)
                    rows[index].forkY = interpolate(row.labelY, (row.labelY + peer.labelY) / 2, pair)
                } else {
                    rows[index].forkY = row.labelY
                }
            }
        }
    }

    /// Minimum top over every remaining row. Together with the running maximum
    /// of processed rows this replaces an all-pairs collision test with two linear scans.
    private static func makeContour(_ rows: inout [Row]) {
        var top = CGFloat.greatestFiniteMagnitude
        for index in rows.indices.reversed() {
            top = min(top, rows[index].labelY, rows[index].timeY)
            rows[index].suffixTop = top
        }
    }

    /// A smooth majorant of max(0, pitch - separation), with continuous velocity
    /// at the start and end of contact. Very remote rows may be farther than a
    /// point apart in floating-point representation and still need distinct centers.
    private static func push(earlier: CGFloat, later: CGFloat) -> CGFloat {
        let pitch = max(rowPitch, max(earlier.ulp, later.ulp) * 4)
        let deficit = pitch - (later - earlier)
        if deficit <= -8 { return 0 }
        if deficit >= 8 { return deficit }
        let t = deficit + 8
        return t * t / 32
    }

    private static func coupling(_ gap: CGFloat, from low: CGFloat, to high: CGFloat) -> CGFloat {
        if gap <= low { return 1 }
        if gap >= high { return 0 }
        let t = (gap - low) / (high - low)
        return (1 - t) * (1 - t) * (1 + 2 * t)
    }

    private static func interpolate(_ from: CGFloat, _ to: CGFloat, _ t: CGFloat) -> CGFloat {
        if t <= 0 { return from }
        if t >= 1 { return to }
        return from + (to - from) * t
    }
}
