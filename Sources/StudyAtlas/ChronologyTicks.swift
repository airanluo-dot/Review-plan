import Foundation

extension Chronology.Axis {
    /// Marks run from screen top to bottom. Calendar boundaries are sampled only
    /// in the visible interval. A month is not a fixed number of seconds.
    public func ticks(
        in range: ClosedRange<CGFloat>, minimumSpacing: CGFloat = 64, calendar: Calendar = .current
    ) -> [Chronology.Tick] {
        guard range.lowerBound.isFinite, range.upperBound.isFinite,
            minimumSpacing.isFinite, minimumSpacing > 0
        else { return [] }
        let start = max(date(at: reversed ? range.upperBound : range.lowerBound), Self.earliest)
        let end = min(date(at: reversed ? range.lowerBound : range.upperBound), Self.latest)
        guard end >= start else { return [] }
        if start == end {
            let y = y(for: start)
            guard range.contains(y) else { return [] }
            let label = Self.fractionLabel(for: start, precision: 6, calendar: calendar)
            return [Chronology.Tick(date: start, y: y, label: label, isMajor: true)]
        }

        let extent = range.upperBound - range.lowerBound
        guard extent.isFinite else { return [] }
        let spacing = max(minimumSpacing, extent / 512)
        // Do not manufacture precision beyond what a Date can represent near the current origin.
        let resolution = max(start.timeIntervalSinceReferenceDate.ulp, end.timeIntervalSinceReferenceDate.ulp)
        let seconds = max(1e-9, Double(spacing) / pointsPerSecond, resolution * 2)
        var marks = [Chronology.Tick]()
        func append(_ date: Date, label: String, major: Bool) {
            let value = y(for: date)
            guard range.contains(value) else { return }
            if let last = marks.last, abs(value - last.y) < spacing * (1 - 1e-7) { return }
            marks.append(Chronology.Tick(date: date, y: value, label: label, isMajor: major))
        }
        if seconds < 1, let fraction = Self.fractionStep(seconds) {
            // Work relative to a nearby whole second. Accumulating sub-millisecond
            // offsets directly on the full reference interval causes tick drift.
            let value = start.timeIntervalSinceReferenceDate
            let origin = floor(value)
            let first = floor((value - origin) / fraction.step)
            for index in 0..<1024 {
                let stamp = origin + (first + Double(index)) * fraction.step
                let date = Date(timeIntervalSinceReferenceDate: stamp)
                if date > end { break }
                let major = abs(stamp.rounded() - stamp) < fraction.step / 2
                append(
                    date, label: Self.fractionLabel(for: date, precision: fraction.precision, calendar: calendar),
                    major: major)
            }
        } else {
            let step = Self.steps.first { $0.interval >= seconds } ?? CalendarStep(.year, 1000, 31_556_952)
            guard var cursor = step.floor(start, in: calendar) else { return [] }
            for _ in 0..<1024 {
                if cursor > end { break }
                if cursor >= start {
                    let (label, major) = step.label(cursor, in: calendar)
                    let repeated = marks.last?.label == label
                    let suffix = repeated ? (" " + (calendar.timeZone.abbreviation(for: cursor) ?? "")) : ""
                    append(cursor, label: label + suffix, major: major)
                }
                guard let next = calendar.date(byAdding: step.component, value: step.stride, to: cursor),
                    next > cursor
                else { break }
                cursor = next
            }
        }
        if reversed { marks.reverse() }
        return marks
    }

    /// Event captions gain temporal detail independently from the marks on
    /// the ruler. A year disambiguates long archives, fractions short bursts.
    public func caption(for date: Date, scale: CGFloat, calendar: Calendar = .current) -> String {
        let time = date.timeIntervalSinceReferenceDate
        guard scale.isFinite, scale > 0, time.isFinite, date >= Self.earliest,
            date <= Self.latest.addingTimeInterval(1)
        else { return "—" }
        let stride = 64 / (Double(scale) * pointsPerSecond)
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = "\(Self.two(c.month))/\(Self.two(c.day))"
        let clock = "\(Self.two(c.hour)):\(Self.two(c.minute))"
        if stride >= 14 * 86400 { return "\(c.year ?? 1)/\(day)" }
        if stride >= 60 { return day + "   " + clock }
        if stride >= 1 { return day + "  " + clock + ":" + Self.two(c.second) }
        let precision = stride > 0.005 ? 3 : (stride > 0.00001 ? 6 : 7)
        let multiplier = pow(10.0, Double(precision))
        let seconds = floor(time) + ((time - floor(time)) * multiplier).rounded() / multiplier
        let hour = calendar.component(.hour, from: Date(timeIntervalSinceReferenceDate: seconds))
        return Self.two(hour) + ":" + Self.fractionLabel(for: date, precision: precision, calendar: calendar)
    }

    // Restrict calendar formatting, not placement, to civil years 1 through 9999.
    private static let earliest = Date(timeIntervalSince1970: -62_135_596_800)
    private static let latest = Date(timeIntervalSince1970: 253_402_300_799)

    private static func fractionStep(_ minimum: Double) -> (step: Double, precision: Int)? {
        let precision = max(1, min(9, Int(ceil(-log10(minimum)))))
        let unit = pow(10.0, -Double(precision))
        for multiple in [1.0, 2.0, 5.0, 10.0] {
            let step = multiple * unit
            if step >= minimum && step < 1 {
                return (step, multiple == 10 ? precision - 1 : precision)
            }
        }
        return nil
    }

    private static func fractionLabel(for date: Date, precision: Int, calendar: Calendar) -> String {
        let value = date.timeIntervalSinceReferenceDate
        var start = floor(value)
        let scale = pow(10.0, Double(precision))
        var fraction = ((value - start) * scale).rounded()
        if fraction == scale { fraction = 0; start += 1 }
        let seconds = Date(timeIntervalSinceReferenceDate: start)
        let c = calendar.dateComponents([.minute, .second], from: seconds)
        let digits = String(Int(fraction))
        let zeros = String(repeating: "0", count: max(0, precision - digits.count))
        return "\(two(c.minute)):\(two(c.second)).\(zeros)\(digits)"
    }

    private static func two(_ number: Int?) -> String {
        let n = number ?? 0
        return n < 10 ? "0\(n)" : String(n)
    }

    private static let steps: [CalendarStep] = [
        (.second, [1, 2, 5, 10, 15, 30], 1.0),
        (.minute, [1, 2, 5, 10, 15, 30], 60.0),
        (.hour, [1, 2, 3, 6, 12], 3600.0),
        (.day, [1], 86400.0),
        (.weekOfYear, [1], 604800.0),
        (.month, [1, 2, 3, 6], 2_629_746.0),
        (.year, [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000], 31_556_952.0),
    ].flatMap { (component: Calendar.Component, multiples: [Int], interval: Double) in
        multiples.map { CalendarStep(component, $0, interval) }
    }

    private struct CalendarStep: Sendable {
        let component: Calendar.Component
        let stride: Int
        let interval: Double

        init(_ component: Calendar.Component, _ stride: Int, _ seconds: Double) {
            self.component = component
            self.stride = stride
            interval = Double(stride) * seconds
        }

        func floor(_ date: Date, in calendar: Calendar) -> Date? {
            guard let boundary = calendar.dateInterval(of: component, for: date)?.start else { return nil }
            if stride == 1 { return boundary }
            let number = calendar.component(component, from: boundary)
            let remainder = (component == .month ? number - 1 : number) % stride
            return calendar.date(byAdding: component, value: -remainder, to: boundary)
        }

        func label(_ date: Date, in calendar: Calendar) -> (String, Bool) {
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            let d = "\(two(c.month))/\(two(c.day))"
            let time = "\(two(c.hour)):\(two(c.minute))"
            let year = c.year ?? 1
            switch component {
            case .year: return ("\(year)", year.isMultiple(of: stride * 5))
            case .month: return ("\(year).\(two(c.month))", c.month == 1)
            case .day, .weekOfYear:
                let newYear = c.month == 1 && c.day == 1
                return (newYear ? "\(year)/\(d)" : d, c.day == 1)
            case .hour: return (c.hour == 0 ? d : time, c.hour == 0)
            case .minute: return (time, c.minute == 0)
            default: return ("\(time):\(two(c.second))", c.second == 0)
            }
        }
    }
}
