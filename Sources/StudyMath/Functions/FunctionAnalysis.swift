import Foundation

public struct LocalExtremum: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case minimum = "极小值"
        case maximum = "极大值"
    }
    public let x: Double
    public let y: Double
    public let kind: Kind
}

/// A scan never generalizes a viewport to the real line. In particular, an
/// empty candidate list is different from an algebraic proof of no solution.
public struct FunctionAnalysis: Equatable, Sendable {
    public let profile: FunctionProfile
    public let solutions: RealSolutions
    public let interval: ClosedRange<Double>
    public let nearZeros: [Double]
    public let extrema: [LocalExtremum]
    public let observed: ClosedRange<Double>?
    public let truncated: Bool

    public static func scan(
        _ function: BoundFunction, against other: BoundFunction? = nil,
        in interval: ClosedRange<Double>, samples: Int = 1536
    ) throws -> Self {
        try Task.checkCancellation()
        guard interval.lowerBound.isFinite, interval.upperBound.isFinite,
            (interval.upperBound - interval.lowerBound).isFinite, interval.upperBound > interval.lowerBound
        else { throw RealFailure.domain("请检查分析范围") }
        let f =
            other.map { BoundFunction(source: "", term: .binary(.subtract, function.term, $0.term)) } ?? function
        let solutions = function.solve(other)
        let profile = f.profile(in: interval)
        let points = min(8192, max(64, samples))
        var breaks = profile.breaks
        var unresolved = profile.needsMoreSamples(in: interval, count: points)
        if let other {
            for item in [function, other] {
                let facts = item.profile(in: interval)
                unresolved = unresolved || facts.needsMoreSamples(in: interval, count: points)
                breaks += facts.breaks
            }
        }
        if unresolved {
            return Self(
                profile: profile, solutions: solutions, interval: interval, nearZeros: [], extrema: [],
                observed: nil, truncated: true)
        }
        let searchRoots: Bool
        switch solutions {
        case .periodic, .undetermined: searchRoots = true
        case .finite, .none, .infinite: searchRoots = false
        }
        var scan = Scanner(
            function: f, searchRoots: searchRoots, searchExtrema: other == nil,
            breaks: breaks.map(\.x).filter(interval.contains).sorted(), interval: interval, samples: points)
        try scan.run()
        return Self(
            profile: profile, solutions: solutions, interval: interval,
            nearZeros: scan.nearZeros.sorted(), extrema: scan.extrema,
            observed: scan.high >= scan.low ? scan.low...scan.high : nil,
            truncated: scan.truncated || profile.crowded)
    }
}

private struct Scanner {
    let function: BoundFunction
    let searchRoots: Bool
    let searchExtrema: Bool
    let breaks: [Double]
    let interval: ClosedRange<Double>
    let samples: Int
    var low = Double.infinity
    var high = -Double.infinity
    var nearZeros = [Double]()
    var extrema = [LocalExtremum]()
    var truncated = false

    private var step: Double { (interval.upperBound - interval.lowerBound) / Double(samples) }
    private func cut(_ a: Double, _ b: Double) -> Bool {
        breaks.contains { $0 > a && $0 < b }
    }

    mutating func run() throws {
        guard step > 0 && interval.lowerBound + step > interval.lowerBound else {
            throw RealFailure.precision("分析范围太窄，无法区分取样点")
        }
        var previous: CGPoint?, before: CGPoint?
        for i in 0...samples {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            let x = i == samples ? interval.upperBound : interval.lowerBound + Double(i) * step
            guard let y = function.sample(x) else {
                before = nil
                previous = nil
                continue
            }
            low = min(low, y)
            high = max(high, y)
            if let p = previous {
                if searchRoots {
                    if p.y == 0 && ((before?.y ?? 0) != 0 || y != 0) { appendRoot(p.x) }
                    if i == samples, y == 0, p.y != 0 { appendRoot(x) }
                    if y != 0, p.y != 0, p.y.sign != y.sign, !cut(p.x, x) {
                        if nearZeros.count >= 128 {
                            truncated = true
                        } else if let candidate = crossing(from: p, to: CGPoint(x: x, y: y)) {
                            appendRoot(candidate)
                        }
                    }
                }
                if let first = before, (searchExtrema || searchRoots), !cut(first.x, x) {
                    let maximum = p.y >= first.y && p.y >= y && (p.y > first.y || p.y > y)
                    let minimum = p.y <= first.y && p.y <= y && (p.y < first.y || p.y < y)
                    if minimum || maximum {
                        if extrema.count >= 128 || nearZeros.count >= 128 {
                            truncated = true
                        } else if let result = refineExtreme(first.x, x, minimum: minimum) {
                            if searchExtrema, extrema.last.map({ abs($0.x - result.x) > step * 1e-4 }) ?? true {
                                extrema.append(result)
                            }
                            // Include a possible touching root only with a small
                            // residual relative to both surrounding samples.
                            if searchRoots && abs(result.y) <= 1e-11 * min(abs(first.y), abs(y)) {
                                appendRoot(result.x)
                            }
                        }
                    }
                }
            }
            before = previous
            previous = CGPoint(x: x, y: y)
        }
    }

    private mutating func appendRoot(_ x: Double) {
        if nearZeros.count >= 128 { truncated = true; return }
        if let last = nearZeros.last, abs(last - x) <= max(x.ulp * 16, step * 1e-7) { return }
        nearZeros.append(x)
    }

    /// A sign flip can also be a pole or a finite jump. Demand convergence of
    /// *both* residuals. Reject non-finite iterates, including isolated holes.
    private func crossing(from left: CGPoint, to right: CGPoint) -> Double? {
        var a = left, b = right
        let scale = max(abs(a.y), abs(b.y))
        for _ in 0..<64 {
            let x = a.x + (b.x - a.x) / 2
            guard x > a.x && x < b.x else { break }
            guard let y = function.sample(x) else { return nil }
            if y == 0 { return x }
            if y.sign == a.y.sign { a = CGPoint(x: x, y: y) } else { b = CGPoint(x: x, y: y) }
        }
        guard max(abs(a.y), abs(b.y)) <= scale * 1e-7 else { return nil }
        return abs(a.y) < abs(b.y) ? a.x : b.x
    }

    private func refineExtreme(_ from: Double, _ to: Double, minimum: Bool) -> LocalExtremum? {
        var a = from, b = to
        let ratio = 0.6180339887498949
        var c = b - ratio * (b - a), d = a + ratio * (b - a)
        guard var yc = function.sample(c), var yd = function.sample(d) else { return nil }
        for _ in 0..<64 {
            guard a < c && c < d && d < b else { break }
            if yc == yd {
                a = c; b = d
                c = b - ratio * (b - a); d = a + ratio * (b - a)
                guard let p = function.sample(c), let q = function.sample(d) else { return nil }
                yc = p; yd = q
            } else if (yc < yd) == minimum {
                b = d; d = c; yd = yc
                c = b - ratio * (b - a)
                guard let p = function.sample(c) else { return nil }
                yc = p
            } else {
                a = c; c = d; yc = yd
                d = a + ratio * (b - a)
                guard let q = function.sample(d) else { return nil }
                yd = q
            }
        }
        let x = a + (b - a) / 2
        let epsilon = max(x.ulp * 64, step * 0.01)
        guard x - epsilon > from, x + epsilon < to, let y = function.sample(x),
            let left = function.sample(x - epsilon), let right = function.sample(x + epsilon),
            minimum ? (left > y && right > y) : (left < y && right < y)
        else { return nil }
        // Poles approached from one side can mimic extrema in a sample grid.
        let bound = max(abs(left), abs(right), 1) * 1000
        guard abs(y) < bound else { return nil }
        return LocalExtremum(x: x, y: y, kind: minimum ? .minimum : .maximum)
    }
}
