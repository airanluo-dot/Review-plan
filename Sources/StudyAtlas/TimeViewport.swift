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
        /// When moving from a fitted overview to a particular date, keep
        /// the existing time spacing while restoring readable card size.
        var heldRelief: Double?

        var isValid: Bool {
            (0...64).contains(compensation) && (0...64).contains(reduction)
                && (0...128).contains(begin) && compensation <= reduction
                && heldRelief.map { $0.isFinite && $0 >= 0 && $0 <= reduction } != false
        }

        func relief(at value: Double) -> Double {
            if let heldRelief { return heldRelief }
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

    /// When a card is in a distant branch its date may be thousands of points
    /// away. A visible card, unlike its displaced timestamp, is a reliable grip
    /// for slider changes, reversal, undo and external updates.
    private struct CardPin: Sendable, Equatable, Codable {
        let id: String
        let fraction: CGPoint
        // Absent in older preferences, which store a model-space card pin.
        let usesGutter: Bool?
        var isValid: Bool {
            !id.isEmpty && (0...1).contains(fraction.x) && (0...1).contains(fraction.y)
        }
        func pixel(in size: CGSize) -> CGPoint {
            CGPoint(x: fraction.x * size.width, y: fraction.y * size.height)
        }
    }
    private var pin: CardPin?
    public var pinnedID: String? { pin?.id }
    public mutating func releasePin() { pin = nil }

    /// Use the camera of the last *painted* frame. An async reflow may already
    /// be computing newer coordinates for the next display refresh.
    public mutating func hold(
        _ id: String?, in frame: Chronology.Layout, displayed: AtlasCamera, size: CGSize,
        displayedMarker: Bool = false
    ) {
        guard size.width > 1, size.height > 1 else { return }
        if let id, id == pin?.id { return }
        let bounds = CGRect(origin: .zero, size: size)
        let target = id.flatMap { frame.placement(for: $0) }
        let transform = AtlasTransform(displayed, size: size)
        func projected(_ item: Chronology.Placement) -> CGPoint {
            var point = transform.project(item.center)
            if displayedMarker { point.x += AtlasDensity.gutter(for: item.center.x, scale: transform.xScale) }
            return point
        }
        func visible(_ item: Chronology.Placement) -> Bool {
            bounds.contains(projected(item))
        }
        let card: Chronology.Placement?
        if let target, visible(target) {
            card = target
        } else if !(0...size.width).contains(displayed.project(.zero, size: size).x) {
            // Without a selected file, a panned side branch is the only visual
            // reference. Hold the visible card closest to the window center.
            let p = displayed.world(CGPoint(x: size.width / 2, y: size.height / 2), size: size)
            var choice: Chronology.Placement?
            var distance = CGFloat.infinity
            for item in frame.placements where visible(item) {
                let d = hypot(item.center.x - p.x, item.center.y - p.y)
                if d < distance { distance = d; choice = item }
            }
            card = choice
        } else {
            card = nil
        }
        guard let card else { pin = nil; return }
        let point = projected(card)
        pin = CardPin(
            id: card.id, fraction: CGPoint(x: point.x / size.width, y: point.y / size.height),
            usesGutter: displayedMarker ? true : nil)
    }

    private func pinnedDate(in series: Chronology) -> Date? {
        guard let pin, let i = series.positions[pin.id], i >= 0 else { return nil }
        return series.events[i].date
    }

    /// Publish both halves of a frame together. Rebase on the actual file date
    /// first, then align its new collision-free position to the original pixel.
    public mutating func resolve(in series: Chronology, size: CGSize, reusing previous: Chronology.Layout? = nil)
        -> Chronology.Layout
    {
        if let anchor = pinnedDate(in: series) { self.anchor = anchor } else { pin = nil }
        let result = layout(in: series, size: size, reusing: previous)
        if let pin, let item = result.placement(for: pin.id) {
            var p = pin.pixel(in: size)
            if pin.usesGutter == true { p.x -= AtlasDensity.gutter(for: item.center.x, scale: camera.scale) }
            camera.pin(item.center, to: p, size: size)
        }
        return result
    }

    public init() {}

    public var isValid: Bool {
        (0...600).contains(expansion) && camera.isValid && adaptation?.isValid != false && pin?.isValid != false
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

    public func layout(in series: Chronology, size: CGSize, reusing previous: Chronology.Layout? = nil)
        -> Chronology.Layout
    {
        series.layout(
            height: height(size, at: expansion), expansion: expansion,
            reversed: reversed, anchor: anchor ?? midpoint(series), reusing: previous)
    }

    public mutating func fit(_ series: Chronology, size: CGSize) -> Chronology.Layout {
        pin = nil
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
            reversed: reversed, anchor: result.axis.anchor, reusing: result)
        fitCamera(adjusted, size: size, maximumScale: camera.scale)
        let reduction = min(64, max(boost, -camera.exponent))
        // Make space for a card and half its gutter before recovering
        // normal label size. A very long break between active dates must
        // not cause a still-crowded fan to magnify too early.
        let pitch = (Chronology.rowPitch + Chronology.cardSize.height) * 0.5
        let resolved = log2(max(1, Double(series.events.count - 1) * pitch / Self.axisHeight(for: size)))
        let begin = resolved - reduction + series.magnificationDelay(in: size)
        adaptation = Adaptation(compensation: boost, reduction: reduction, begin: min(128, max(0, begin)))
        return adjusted
    }

    private mutating func fitCamera(_ result: Chronology.Layout, size: CGSize, maximumScale: CGFloat) {
        let extent = max(abs(result.bounds.minY), abs(result.bounds.maxY))
        let width = max(result.bounds.width, 505)
        let bounds = CGRect(x: -width / 2, y: -extent, width: width, height: max(1, extent * 2))
        let cap = AtlasLabels.fitLimit(
            outerCenter: (width - Chronology.cardSize.width) * 0.5,
            viewportWidth: size.width, timeline: true)
        camera.fit(bounds, size: size, padding: 22, maximumScale: min(maximumScale, cap))
    }

    public mutating func focus(_ date: Date) {
        pin = nil
        anchor = date
        // Keep the ruler's current points per second when centering a date.
        // Discarding the fitted height here would also move dense events
        // into different columns. Freeze its adjustment so a subsequent
        // stretch applies exactly once to the existing ruler.
        let current = adaptation?.relief(at: expansion)
        adaptation?.heldRelief = current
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
        if let pin, let date = pinnedDate(in: series) {
            setExpansion(value, at: pin.pixel(in: size), size: size, in: series, locked: date)
            return
        }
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
        if locked == nil { pin = nil }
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

    /// During a long gesture keep intermediate work if it advances the
    /// current view. Never flash a stale reversal, a previous card's pose
    /// or a scale the user has already moved back from.
    public func accepts(_ requested: TimeViewport, after displayed: Chronology.Axis?) -> Bool {
        guard requested.reversed == reversed && requested.pinnedID == pinnedID else { return false }
        if requested.expansion == expansion { return requested == self }
        guard let displayed, displayed.reversed == reversed else { return false }
        let previous = displayed.expansion
        return requested.expansion >= min(previous, expansion) && requested.expansion <= max(previous, expansion)
    }

    public mutating func reverse(around date: Date?, in series: Chronology, size: CGSize) {
        if date == nil, let target = pinnedDate(in: series) {
            anchor = target
            reversed.toggle()
            return
        }
        pin = nil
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
        guard oldSize.width > 0, oldSize.height > 0, pin == nil else { return }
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
