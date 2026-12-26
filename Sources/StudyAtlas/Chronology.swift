import Foundation

/// A sorted, immutable event index. Zooming and resizing never change the source dates or event identities.
public struct Chronology: Sendable {
    public struct Event: Identifiable, Sendable, Equatable {
        public let id: String
        public let date: Date

        public init(id: String, date: Date) {
            self.id = id
            self.date = date
        }
    }

    public struct Placement: Identifiable, Sendable, Equatable {
        public let id: String
        /// Index in Chronology.events, independent of reversal, zoom and branch position.
        public let sourceIndex: Int
        public let date: Date
        /// Projected timestamp, not the displaced label's center.
        public let axisY: CGFloat
        public let center: CGPoint
        public let parent: CGPoint
        /// All owned segments, including any duplicated for a shared branch.
        public let segmentRange: Range<Int>

        public var frame: CGRect {
            let size = Chronology.cardSize
            return CGRect(
                x: center.x - size.width / 2, y: center.y - size.height / 2,
                width: size.width, height: size.height)
        }
    }

    /// Ordered from the timestamp on the spine to the inner edge of a card.
    /// Endpoints allow a renderer to supply smooth curves without changing hit geometry.
    public struct Segment: Sendable, Equatable {
        public let id: String
        public let from: CGPoint
        public let to: CGPoint
        /// Only this endpoint follows the visible card edge when the renderer limits text size.
        public let isTerminal: Bool

        init(id: String, from: CGPoint, to: CGPoint, isTerminal: Bool = false) {
            self.id = id
            self.from = from
            self.to = to
            self.isTerminal = isTerminal
        }
    }

    public struct Layout: Sendable {
        public internal(set) var axis: Axis
        let revision: UUID
        let pinIntervals: [Double]
        public let placements: [Placement]
        public let segments: [Segment]
        public let bounds: CGRect
        let positions: [String: Int]
        let index: VisibilityIndex

        init(
            axis: Axis, placements: [Placement], segments: [Segment], bounds: CGRect, positions: [String: Int],
            revision: UUID, pinIntervals: [Double]
        ) {
            self.revision = revision
            self.pinIntervals = pinIntervals
            self.axis = axis
            self.placements = placements
            self.segments = segments
            self.bounds = bounds
            self.positions = positions
            self.index = VisibilityIndex(placements: placements, segments: segments)
        }

        /// Ambiguous IDs have no unique target. All of their entries remain in placements.
        public func placement(for id: String) -> Placement? {
            guard let index = positions[id], index >= 0 else { return nil }
            return placements[index]
        }
    }

    public struct Tick: Sendable, Equatable {
        public let date: Date
        public let y: CGFloat
        public let label: String
        public let isMajor: Bool
    }

    public static let cardSize = CGSize(width: 176, height: 52)
    public static let firstColumn: CGFloat = 155
    public static let columnPitch: CGFloat = 202
    public static let rowPitch: CGFloat = 68

    /// Ascending, retaining input order for events at the same instant.
    public let events: [Event]
    let positions: [String: Int]
    let reversePositions: [String: Int]
    let reverseOrder: [Int]
    let releases: [Double]
    let reversePinIntervals: [Double]
    // A per-model token, never a document identity or a persisted value.
    let revision = UUID()
    let pinIntervals: [Double]
    public var isSingleInstant: Bool { !events.isEmpty && events.first?.date == events.last?.date }

    public init(events: [Event]) {
        // Catalog ordering is the tie-breaker. Keep side assignment independent of display direction.
        let ordered = events.sorted { $0.date < $1.date }
        self.events = ordered
        var positions: [String: Int] = [:]
        var reversePositions: [String: Int] = [:]
        var reverseOrder = [Int](repeating: 0, count: ordered.count)
        var intervals = [Double](repeating: .infinity, count: ordered.count)
        var reverseIntervals = intervals
        positions.reserveCapacity(ordered.count)
        reversePositions.reserveCapacity(ordered.count)
        var first = 0
        while first < ordered.count {
            var end = first + 1
            while end < ordered.count, ordered[first].date == ordered[end].date { end += 1 }
            let instant = ordered[first].date
            let before = first > 0 ? instant.timeIntervalSince(ordered[first - 1].date) : .infinity
            let after = end < ordered.count ? ordered[end].date.timeIntervalSince(instant) : .infinity
            for i in first..<end {
                // Preserve the first mark of a dense run. Subsequent
                // marks may open only after the preceding distinct instant.
                intervals[i] = before
                reverseIntervals[i] = after
                let id = ordered[i].id
                let reverse = ordered.count - end + (i - first)
                reverseOrder[i] = reverse
                let duplicate = positions.updateValue(i, forKey: id) != nil
                reversePositions[id] = duplicate ? -1 : reverse
                if duplicate { positions[id] = -1 }
            }
            first = end
        }
        self.positions = positions
        self.reversePositions = reversePositions
        self.reverseOrder = reverseOrder
        self.pinIntervals = intervals
        self.reversePinIntervals = reverseIntervals
        self.releases = Self.measureCuts(in: ordered)
    }

    /// Keyboard navigation follows the requested direction immediately, even
    /// while the new geometry is still being prepared in another task.
    public func identifiers(reversed: Bool) -> [String] {
        guard reversed else { return events.map(\.id) }
        var result = [String](repeating: "", count: events.count)
        for (i, position) in reverseOrder.enumerated() { result[position] = events[i].id }
        return result
    }

    /// Linear time mapping. The base domain fits the window, and one stop doubles all temporal distances.
    /// The caller can rebase on a nearby Date when zooming past the precision of a distant origin.
    public struct Axis: Sendable, Equatable {
        public let anchor: Date
        public let reversed: Bool
        public let expansion: Double
        public let length: CGFloat
        public let pointsPerSecond: Double

        // Leave headroom for AtlasCamera's additional, independent 2^400 magnification.
        private static let coordinateLimit = 1.0e185

        fileprivate init(height: CGFloat, expansion: Double, reversed: Bool, anchor: Date, duration: Double) {
            self.anchor =
                anchor.timeIntervalSinceReferenceDate.isFinite ? anchor : .init(timeIntervalSinceReferenceDate: 0)
            self.reversed = reversed
            self.expansion = expansion.isFinite ? min(600, max(0, expansion)) : 0
            let viewportHeight = height.isFinite ? max(1, Double(height)) : 1
            let length = min(Self.coordinateLimit, viewportHeight * exp2(self.expansion))
            self.length = CGFloat(length)
            // A single instant has no inherent duration. Center a 24-hour ruler on it without
            // inventing any neighboring timestamps for coincident events.
            let span = duration.isFinite && duration > 0 ? duration : 86400
            pointsPerSecond = min(Double.greatestFiniteMagnitude, length / span)
        }

        public func y(for date: Date) -> CGFloat {
            let distance = date.timeIntervalSince(anchor) * pointsPerSecond
            if distance.isNaN { return 0 }
            let value = min(Self.coordinateLimit, max(-Self.coordinateLimit, distance))
            return CGFloat(reversed ? -value : value)
        }

        public func date(at y: CGFloat) -> Date {
            guard y.isFinite else { return anchor }
            let seconds = Double(reversed ? -y : y) / pointsPerSecond
            let value = anchor.timeIntervalSinceReferenceDate + seconds
            if value.isFinite { return Date(timeIntervalSinceReferenceDate: value) }
            return value.sign == .minus ? Date.distantPast : Date.distantFuture
        }
    }

    public func axis(height: CGFloat, expansion: Double, reversed: Bool, anchor: Date) -> Axis {
        let duration: TimeInterval
        if let first = events.first, let last = events.last {
            duration = last.date.timeIntervalSince(first.date)
        } else {
            duration = 0
        }
        return Axis(height: height, expansion: expansion, reversed: reversed, anchor: anchor, duration: duration)
    }
}
