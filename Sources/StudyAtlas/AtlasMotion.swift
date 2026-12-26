import Foundation

/// A monotone transition for *discrete* commands. Direct manipulation
/// (trackpad, slider and drag) continues to use the exact, unfiltered input.
public struct AtlasMotion: Sendable {
    public let start: Double
    public let target: Double
    public let began: TimeInterval
    public let duration: TimeInterval
    private let tangent: Double

    public init(
        from start: Double, to target: Double, at time: TimeInterval,
        duration: TimeInterval, velocity: Double = 0
    ) {
        self.start = start.isFinite ? start : 0
        self.target = target.isFinite ? target : self.start
        began = time.isFinite ? time : 0
        self.duration = duration.isFinite ? max(0, duration) : 0
        // An initial Hermite tangent of at most 3 times the secant is
        // monotone up to the zero-speed endpoint, including after retargeting.
        let distance = self.target - self.start
        tangent = distance == 0 || !velocity.isFinite ? 0 : min(3, max(0, velocity * self.duration / distance))
    }

    public struct Sample: Sendable {
        public let value: Double
        public let velocity: Double
        public let progress: CGFloat
        public let finished: Bool
    }

    public func sample(at time: TimeInterval) -> Sample {
        guard time.isFinite && duration > 0 && time < began + duration && target != start else {
            return Sample(value: target, velocity: 0, progress: 1, finished: true)
        }
        let t = max(0, min(1, (time - began) / duration))
        let u = 1 - t
        let fraction = t * t * (3 - 2 * t) + tangent * t * u * u
        let rate = 6 * t * u + tangent * u * (1 - 3 * t)
        return Sample(
            value: start + (target - start) * fraction, velocity: rate * (target - start) / duration,
            progress: fraction, finished: false)
    }
}

/// A gesture which began over empty space must not acquire an item that
/// subsequently slides under the cursor. Trackpad inertia keeps the same grip.
public struct AtlasGrip: Sendable {
    private struct Origin: Sendable {
        let id: String?
        let point: CGPoint
    }
    private var origin: Origin?
    public init() {}

    public mutating func update(at point: CGPoint, began: Bool, candidate: @autoclosure () -> String?) -> (
        point: CGPoint, id: String?
    ) {
        if began || origin == nil { origin = Origin(id: candidate(), point: point) }
        return (origin?.point ?? point, origin?.id)
    }

    public mutating func end() { origin = nil }
}
