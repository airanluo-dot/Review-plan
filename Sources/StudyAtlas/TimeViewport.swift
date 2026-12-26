import Foundation

/// The ruler's temporal scale is independent of the magnification of its branches.
/// Anchor is a real instant near the viewport, not a fraction of total content height.
public struct TimeViewport: Sendable, Equatable, Codable {
    public private(set) var anchor: Date?
    public private(set) var expansion: Double = 0
    public private(set) var reversed = false
    public var camera = AtlasCamera()

    // In a large collection, fitting the full paper width can shrink an entire
    // year into just a few pixels. Compensate on the ruler, then continuously
    // restore legible card sizes as the time between events increases. A user's
    // independent spatial zoom is multiplied on top of this adaptation.
    private struct Adaptation: Codable, Equatable, Sendable {
        let compensation: Double
        let reduction: Double
        let begin: Double

        var isValid: Bool {
            (0...64).contains(compensation) && (0...64).contains(reduction)
                && (0...128).contains(begin) && compensation <= reduction
        }

        func relief(at value: Double) -> Double {
            guard reduction > 0 else { return 0 }
            // A short ease-in/out with constant velocity in between. The derivative
            // stays below 1 so that the world-space scale never goes backwards.
            let shoulder = min(0.25, reduction)
            let x = 0.90 * (value - begin)
            if x <= 0 { return 0 }
            if x >= reduction + shoulder { return reduction }
            if x < shoulder { return x * x / (2 * shoulder) }
            if x > reduction {
                let d = reduction + shoulder - x
                return reduction - d * d / (2 * shoulder)
            }
            return x - shoulder / 2
        }
    }

    private var adaptation: Adaptation?

    public init() {}

    public var isValid: Bool {
        (0...600).contains(expansion) && camera.isValid && adaptation?.isValid != false
            && (anchor.map {
                $0.timeIntervalSinceReferenceDate.isFinite && abs($0.timeIntervalSinceReferenceDate) < 1e15
            } ?? true)
    }

    public static func axisHeight(for size: CGSize) -> CGFloat { max(1, size.height - 150) }

    private func height(_ size: CGSize, at value: Double) -> CGFloat {
        let base = Self.axisHeight(for: size)
        guard let adaptation, adaptation.reduction > 0 else { return base }
        let fraction = 1 - adaptation.relief(at: value) / adaptation.reduction
        return base * exp2(adaptation.compensation * fraction)
    }

    public func axis(in series: Chronology, size: CGSize) -> Chronology.Axis {
        series.axis(
            height: height(size, at: expansion), expansion: expansion,
            reversed: reversed, anchor: anchor ?? midpoint(series))
    }

    public func layout(in series: Chronology, size: CGSize) -> Chronology.Layout {
        series.layout(
            height: height(size, at: expansion), expansion: expansion,
            reversed: reversed, anchor: anchor ?? midpoint(series))
    }

    public mutating func fit(_ series: Chronology, size: CGSize) -> Chronology.Layout {
        anchor = midpoint(series)
        expansion = 0
        adaptation = nil
        let result = layout(in: series, size: size)
        fitCamera(result, size: size, maximumScale: 1)
        let boost = min(64, -camera.exponent)
        guard boost > 0.0001 else { return result }

        // The first pass fits the branch envelope. A second pass restores the
        // vertical extent of the ruler and includes any displaced edge cards.
        let adjusted = series.layout(
            height: Self.axisHeight(for: size) * exp2(boost), expansion: 0,
            reversed: reversed, anchor: result.axis.anchor)
        fitCamera(adjusted, size: size, maximumScale: camera.scale)
        let reduction = min(64, max(boost, -camera.exponent))
        let resolved = log2(max(1, Double(series.events.count - 1) * 40 / Self.axisHeight(for: size)))
        adaptation = Adaptation(
            compensation: boost, reduction: reduction, begin: max(0, resolved - reduction))
        return adjusted
    }

    private mutating func fitCamera(_ result: Chronology.Layout, size: CGSize, maximumScale: CGFloat) {
        let extent = max(abs(result.bounds.minY), abs(result.bounds.maxY))
        let width = max(result.bounds.width, 505)
        let bounds = CGRect(x: -width / 2, y: -extent, width: width, height: max(1, extent * 2))
        camera.fit(bounds, size: size, padding: 22, maximumScale: maximumScale)
    }

    public mutating func focus(_ date: Date) {
        anchor = date
        // A deliberate jump to a file leaves the compressed overview behind.
        adaptation = nil
        camera.focus(on: .zero, scale: max(camera.scale, 1))
    }

    private func nearest(to focus: Date, in series: Chronology) -> Date {
        guard !series.events.isEmpty else { return focus }
        var low = 0, high = series.events.count
        while low < high {
            let middle = (low + high) / 2
            if series.events[middle].date < focus { low = middle + 1 } else { high = middle }
        }
        let a = series.events[max(0, low - 1)].date
        let b = series.events[min(series.events.count - 1, low)].date
        return abs(focus.timeIntervalSince(a)) <= abs(focus.timeIntervalSince(b)) ? a : b
    }

    /// Keyboard and slider changes pin an actual event, even in a large gap.
    /// Binary search on the immutable date index avoids a dependency on a
    /// possibly pending layout from the previous display frame.
    public mutating func stretch(
        to value: Double, near selected: Date?, size: CGSize, in series: Chronology
    ) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        guard !series.events.isEmpty else { return }
        let axis = axis(in: series, size: size)
        func pixel(_ instant: Date) -> CGPoint {
            camera.project(CGPoint(x: 0, y: axis.y(for: instant)), size: size)
        }
        let date: Date
        if let selected, (0...size.height).contains(pixel(selected).y) {
            date = selected
        } else {
            let focus = axis.date(at: camera.world(center, size: size).y)
            date = nearest(to: focus, in: series)
        }
        var pin = pixel(date)
        if pin.y < 0 || pin.y > size.height {
            // Do not teleport out of an intentionally explored gap on contraction.
            setExpansion(value, at: center, size: size, in: series)
            return
        }
        if pin.x < 0 || pin.x > size.width { pin.x = center.x }
        setExpansion(value, at: pin, size: size, in: series, locked: date)
    }

    public mutating func setExpansion(
        _ value: Double, at pixel: CGPoint, size: CGSize, in series: Chronology, locked: Date? = nil
    ) {
        guard value.isFinite, pixel.x.isFinite, pixel.y.isFinite else { return }
        let next = max(0, min(600, value))
        guard next != expansion else { return }
        let old = axis(in: series, size: size)
        let before = camera.world(pixel, size: size)
        let start = series.events.first?.date ?? old.anchor
        let end = series.events.last?.date ?? old.anchor
        // Stretch near the visible data. Do not extrapolate absurd calendar dates
        // when a pinch begins in the blank space beyond the first or last card.
        let sampled = min(end, max(start, old.date(at: before.y)))
        let exact = nearest(to: sampled, in: series)
        let overPin = abs((old.y(for: exact) - before.y) * camera.scale) < 1e-7
        let target = locked ?? (overPin ? exact : sampled)
        let delta = old.y(for: target) - before.y
        let factor = exp2(next - expansion) * height(size, at: next) / height(size, at: expansion)
        let newY: CGFloat
        if locked != nil || overPin {
            // Pixel-to-world round-off at an exact pin must not be magnified
            // into a visible offset by a single high-magnification gesture.
            newY = 0
        } else if target == start && (reversed ? delta < 0 : delta > 0)
            || target == end && (reversed ? delta > 0 : delta < 0)
        {
            newY = -delta
        } else {
            newY = -delta * factor
        }
        guard newY.isFinite, abs(newY) < 1e200 else { return }
        if let adaptation {
            camera.zoom(by: adaptation.relief(at: next) - adaptation.relief(at: expansion), at: pixel, size: size)
        }
        anchor = target
        expansion = next
        camera.pin(CGPoint(x: before.x, y: newY), to: pixel, size: size)
    }

    public mutating func reverse(around date: Date?, in series: Chronology, size: CGSize) {
        let old = axis(in: series, size: size)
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
        let old = axis(in: series, size: oldSize)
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
