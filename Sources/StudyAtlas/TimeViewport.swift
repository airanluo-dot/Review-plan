import Foundation

/// The ruler's temporal scale is independent of the magnification of its branches.
/// Anchor is a real instant near the viewport, not a fraction of total content height.
public struct TimeViewport: Sendable, Equatable, Codable {
    public private(set) var anchor: Date?
    public private(set) var expansion: Double = 0
    public private(set) var reversed = false
    public var camera = AtlasCamera()

    public init() {}

    public var isValid: Bool {
        (0...600).contains(expansion) && camera.isValid
            && (anchor.map {
                $0.timeIntervalSinceReferenceDate.isFinite && abs($0.timeIntervalSinceReferenceDate) < 1e15
            } ?? true)
    }

    public static func axisHeight(for size: CGSize) -> CGFloat { max(1, size.height - 150) }

    public func layout(in series: Chronology, size: CGSize) -> Chronology.Layout {
        series.layout(
            height: Self.axisHeight(for: size), expansion: expansion,
            reversed: reversed, anchor: anchor ?? midpoint(series))
    }

    public mutating func fit(_ series: Chronology, size: CGSize) -> Chronology.Layout {
        anchor = midpoint(series)
        expansion = 0
        let result = layout(in: series, size: size)
        let extent = max(abs(result.bounds.minY), abs(result.bounds.maxY))
        let width = max(result.bounds.width, 505)
        let bounds = CGRect(x: -width / 2, y: -extent, width: width, height: max(1, extent * 2))
        camera.fit(bounds, size: size, padding: 22, maximumScale: 1)
        return result
    }

    public mutating func focus(_ date: Date) {
        anchor = date
        camera.focus(on: .zero, scale: max(camera.scale, 1))
    }

    public mutating func setExpansion(_ value: Double, at pixel: CGPoint, size: CGSize, in series: Chronology) {
        guard value.isFinite, pixel.x.isFinite, pixel.y.isFinite else { return }
        let next = max(0, min(600, value))
        guard next != expansion else { return }
        let height = Self.axisHeight(for: size)
        let old = series.axis(
            height: height, expansion: expansion, reversed: reversed,
            anchor: anchor ?? midpoint(series))
        let before = camera.world(pixel, size: size)
        let start = series.events.first?.date ?? old.anchor
        let end = series.events.last?.date ?? old.anchor
        // Stretch near the visible data. Do not extrapolate absurd calendar dates
        // when a pinch begins in the blank space beyond the first or last card.
        let target = min(end, max(start, old.date(at: before.y)))
        let delta = old.y(for: target) - before.y
        let factor = CGFloat(exp2(next - expansion))
        let newY: CGFloat
        if target == start && (reversed ? delta < 0 : delta > 0)
            || target == end && (reversed ? delta > 0 : delta < 0)
        {
            newY = -delta
        } else {
            newY = -delta * factor
        }
        guard newY.isFinite, abs(newY) < 1e200 else { return }
        anchor = target
        expansion = next
        camera.pin(CGPoint(x: before.x, y: newY), to: pixel, size: size)
    }

    public mutating func reverse(around date: Date?, in series: Chronology, size: CGSize) {
        let old = series.axis(
            height: Self.axisHeight(for: size), expansion: expansion, reversed: reversed,
            anchor: anchor ?? midpoint(series))
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let world = camera.world(center, size: size)
        let instant =
            date
            ?? min(
                series.events.last?.date ?? old.anchor,
                max(series.events.first?.date ?? old.anchor, old.date(at: world.y)))
        let projected = camera.project(CGPoint(x: world.x, y: old.y(for: instant)), size: size)
        if projected.y.isFinite && abs(projected.y) < 1e195 {
            anchor = instant
            camera.pin(CGPoint(x: world.x, y: 0), to: projected, size: size)
        }
        reversed.toggle()
    }

    /// Rebase after a window resize. A zero-length span is simply one moment.
    public mutating func resize(from oldSize: CGSize, to newSize: CGSize, in series: Chronology) {
        guard oldSize.width > 0, oldSize.height > 0 else { return }
        let old = series.axis(
            height: Self.axisHeight(for: oldSize), expansion: expansion,
            reversed: reversed, anchor: anchor ?? midpoint(series))
        let center = camera.world(CGPoint(x: oldSize.width / 2, y: oldSize.height / 2), size: oldSize)
        let target = min(
            series.events.last?.date ?? old.anchor,
            max(series.events.first?.date ?? old.anchor, old.date(at: center.y)))
        let y = (center.y - old.y(for: target)) * Self.axisHeight(for: newSize) / Self.axisHeight(for: oldSize)
        guard y.isFinite && abs(y) < 1e195 else { return }
        anchor = target
        camera.focus(on: CGPoint(x: center.x, y: y))
    }

    /// A monotonic, non-quantized transfer function gives ordinary scales room
    /// on a small control and still permits extreme magnification.
    public static func slider(for expansion: Double) -> Double {
        guard expansion.isFinite else { return 0 }
        let e = min(600, max(0, expansion))
        return (604.0 / 600.0) * e / (4 + e)
    }

    public static func expansion(for slider: Double) -> Double {
        guard slider.isFinite else { return 0 }
        let s = max(0, min(1, slider))
        return min(600, 4 * s / (604.0 / 600.0 - s))
    }

    private func midpoint(_ series: Chronology) -> Date {
        guard let first = series.events.first, let last = series.events.last else {
            return Date(timeIntervalSinceReferenceDate: 0)
        }
        return first.date.addingTimeInterval(last.date.timeIntervalSince(first.date) / 2)
    }
}
