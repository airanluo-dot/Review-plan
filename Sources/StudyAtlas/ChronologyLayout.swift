import Foundation

extension Chronology {
    public func layout(
        height: CGFloat, expansion: Double, reversed: Bool, anchor: Date, reusing previous: Layout? = nil
    ) -> Layout {
        let axis = self.axis(height: height, expansion: expansion, reversed: reversed, anchor: anchor)
        guard let first = events.first else {
            return Layout(
                axis: axis, placements: [], segments: [], bounds: .zero, positions: [:], revision: revision,
                pinIntervals: reversed ? reversePinIntervals : pinIntervals)
        }

        // A change to the ruler cannot separate equal timestamps. Reuse
        // the immutable vectors and index only if the exact projection of
        // this instant is unchanged in the very same model and direction.
        if isSingleInstant, var frame = previous, frame.revision == revision,
            frame.axis.reversed == reversed, frame.placements.first?.axisY == axis.y(for: first.date)
        {
            frame.axis = axis
            return frame
        }

        // Work in ascending time. Mirroring the result, instead of reassigning lanes on reversal,
        // keeps every file on its original side, including groups of equal timestamps.
        let direction: CGFloat = reversed ? -1 : 1
        let initial = Placement(
            id: first.id, sourceIndex: 0, date: first.date, axisY: 0, center: .zero, parent: .zero,
            segmentRange: 0..<0)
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
            let bundle = Self.bundleSize(count)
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
                    let clearance = Self.coupling(gap, from: 60, to: releases.isEmpty ? 82 : Self.safeGap)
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
                    if extensionX > 0 && clearance < 1 {
                        let rate = releases.isEmpty ? 0 : releases[2 * index + side]
                        let strain = Self.resistance(axis.pointsPerSecond, after: rate)
                        extensionX = min(extensionX, fullReach * max(clearance, strain))
                    }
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
                    id: event.id, sourceIndex: sourceIndex, date: event.date, axisY: stem.y, center: center,
                    parent: parent,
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
            positions: reversed ? reversePositions : positions, revision: revision,
            pinIntervals: reversed ? reversePinIntervals : pinIntervals)
    }

    // A release begins with a card-height clearance and a 12 pt margin.
    // At 68 pt pitch this avoids holding a distant column behind a long
    // plateau as successive rows come out of contact.
    private static let safeGap: CGFloat = cardSize.height + 12

    private static func bundleSize(_ count: Int) -> Int {
        max(2, 2 * Int(sqrt(Double(count) * 0.84)))
    }

    /// A long break between two dense clusters is not evidence of space
    /// *within* either cluster. Estimate the occupied duration in consecutive
    /// two-sided bundles. Only oversized fans need this compensation.
    func magnificationDelay(in size: CGSize) -> Double {
        let block = 2 * Self.bundleSize((events.count + 1) / 2)
        guard events.count >= block * 4, let a = events.first?.date, let b = events.last?.date else { return 0 }
        let duration = b.timeIntervalSince(a)
        guard duration > 0 && duration.isFinite else { return 0 }
        var spans = [Double]()
        for start in stride(from: 0, to: events.count - 1, by: block) {
            let end = min(events.count - 1, start + block)
            let span = events[end].date.timeIntervalSince(events[start].date)
            spans.append(span)
        }
        // Winsorize the upper quarter. The original axis, date differences
        // and ordering are untouched. This affects the fitted lens only.
        let limit = spans.sorted()[spans.count * 3 / 4]
        guard limit > 0 && limit.isFinite else { return 0 }
        let effective = spans.reduce(0) { $0 + min($1, limit) }
        let excursion = Double(block / 2 - 1) * Self.rowPitch / 2
        let weight = atlasEase(excursion / max(1, size.height), from: 1, to: 2)
        return weight * max(0, log2(duration) - log2(effective))
    }

    // Before a cached temporal threshold a cut cannot relax. Afterwards use
    // the same continuous ease regardless of the number of rows pressing on it.
    private static func resistance(_ rate: Double, after contact: Double) -> CGFloat {
        guard contact > 0 else { return 0 }
        guard rate > contact else { return 1 }
        // Half the reach remains after about 28% more temporal separation.
        let q = (rate / contact - 1) * 3.6
        if q >= 8 { return 0 }
        return coupling(q, from: 3, to: 8) / (1 + q * q)
    }

    /// A fan of 100 cards can clear the last 22 pt of a cut in less than
    /// 0.01 stops. Measuring the release in *points* then snaps every later
    /// column back to the spine at once. Find a safe onset once on the sorted
    /// index, and ease the return in the ratio of time scales instead.
    ///
    /// Only the onset is estimated. The actual projections, shape of the
    /// easing curve and the live collision guard above are never quantized.
    static func measureCuts(in events: [Event]) -> [Double] {
        // Small fans don't have multiple distant columns to collapse.
        guard events.count >= 12 else { return [] }
        var limits = [Double](repeating: .infinity, count: events.count)
        for side in 0...1 {
            let count = (events.count + 1 - side) / 2
            let bundle = bundleSize(count)
            let gaps = (0..<count).map { i -> Double in
                guard i > 0 else { return 0 }
                let j = 2 * i + side
                return events[j].date.timeIntervalSince(events[j - 2].date)
            }
            guard gaps.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return [] }
            var below = [CGFloat](repeating: 0, count: count)
            // Two full stacks are already independent. Cap enormous gaps
            // before computing ULPs, retaining subsecond precision locally.
            let limit = Double(2 * bundle + 2) * (rowPitch + 8)
            let increment = exp2(1.0 / 8.0)
            var rate = 0.0
            var longest = gaps.max() ?? 0
            while longest > 0 {
                rate = max(safeGap / longest, rate * increment)
                guard rate.isFinite else { break }
                // Write the actual label as time + (F - B)/2, where F and B
                // are nonnegative forward/backward pushes. Each push can
                // only decrease as the ruler stretches, but their difference
                // can change sign. Test the entire interval [time-B/2,
                // time+F/2], so a transient gap cannot reopen a column.
                var backward: CGFloat = 0
                for i in stride(from: count - 2, through: 0, by: -1) {
                    let spacing = min(limit, gaps[i + 1] * rate)
                    backward = (i + 1).isMultiple(of: bundle) ? 0 : push(earlier: backward, later: spacing)
                    below[i] = max(backward * 0.5, below[i + 1] - spacing)
                }
                var forward: CGFloat = 0
                var above: CGFloat = 0
                longest = 0
                for i in 1..<count {
                    let spacing = min(limit, gaps[i] * rate)
                    let j = 2 * i + side
                    if gaps[i] > 0 && limits[j].isInfinite {
                        if spacing - above - below[i] >= safeGap {
                            limits[j] = rate
                        } else {
                            longest = max(longest, gaps[i])
                        }
                    }
                    forward = i.isMultiple(of: bundle) ? 0 : push(earlier: forward, later: spacing)
                    above = max(forward * 0.5, above - spacing)
                }
            }
        }
        return limits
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

    /// Push neighboring cards apart from both ends of each bundle. Slack between
    /// timestamps absorbs displacement before it reaches an isolated event.
    private static func fanOut(_ rows: inout [Row], bundle: Int) {
        for start in stride(from: 0, to: rows.count, by: bundle) {
            let end = min(start + bundle, rows.count)
            let lower = (start + end - 1) / 2
            let upper = (start + end) / 2
            let middle = (rows[lower].timeY + rows[upper].timeY) / 2
            // Average two feasible envelopes, one laid out from each
            // end of the fan. This gives tied timestamps a symmetric
            // footprint even where one bundle ends and the next begins.
            if end > start + 1 {
                for i in (start + 1)..<end {
                    let delta = push(earlier: rows[i - 1].labelY, later: rows[i].timeY)
                    rows[i].labelY += delta
                }
                var next = rows[end - 1].timeY
                for i in stride(from: end - 1, through: start, by: -1) {
                    let delta = i == end - 1 ? 0 : push(earlier: rows[i].timeY, later: next)
                    next = rows[i].timeY - delta
                    rows[i].labelY = next * 0.5 + rows[i].labelY * 0.5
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
