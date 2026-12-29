import Foundation

/// Only asserted facts belong to the profile. Sampled minima, intersections
/// and local candidates are kept apart, with their scan window and precision.
public struct FunctionProfile: Equatable, Sendable {
    public internal(set) var domain: String?
    public internal(set) var range: String?
    public internal(set) var asymptotes = [String]()
    public internal(set) var breaks = [FunctionBreak]()
    public internal(set) var completeBreaks = false
    public internal(set) var crowded = false
    var period: Double?

    /// Do not invent a low-frequency alias when the regular mesh cannot
    /// resolve even two samples per known period.
    func needsMoreSamples(in interval: ClosedRange<Double>, count: Int) -> Bool {
        if crowded { return true }
        guard let period, period > 0 else { return false }
        return (interval.upperBound - interval.lowerBound) / period * 2 >= Double(count)
    }
}

public struct FunctionBreak: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case pole = "竖直渐近线"
        case hole = "可去间断点"
        case jump = "跳跃间断点"
        case possibleJump = "疑似跳跃"
        case boundary = "分段边界"
    }
    public let x: Double
    public let label: String
    public let kind: Kind
    public let limit: Double?
    public let included: Double?
    public let open: [Double]

    init(
        _ x: Double, label: String? = nil, kind: Kind, limit: Double? = nil, included: Double? = nil,
        open: [Double] = []
    ) {
        self.x = x
        self.label = label ?? "≈ " + MathNumber.format(x)
        self.kind = kind
        self.limit = limit
        self.included = included
        self.open = open
    }
}

extension BoundFunction {
    public func profile(in interval: ClosedRange<Double>) -> FunctionProfile {
        if case .invalid(.domain) = term {
            var result = FunctionProfile()
            result.domain = "∅"
            result.range = "∅"
            result.completeBreaks = true
            return result
        }
        if let value = term.number, value.isSymbolic, let text = value.exactText {
            var result = FunctionProfile()
            result.domain = "ℝ"
            result.range = "{\(text)}"
            result.completeBreaks = true
            return result
        }
        if let rational = RationalForm.extract(term)?.reduced() { return rational.profile }
        if let transform = ElementaryTransform.match(term), let profile = transform.profile(in: interval) {
            return profile
        }
        if let shape = quadraticProfile() { return shape }
        if let pieces = PiecewiseAnalysis(term) { return pieces.profile }
        var result = FunctionProfile()
        if term.continuousOnRealLine {
            result.domain = "ℝ"
            result.completeBreaks = true
            return result
        }
        if case .cases(let branches, _) = term {
            var boundaries = Set<Double>()
            for branch in branches {
                for condition in branch.conditions {
                    let difference = RealTerm.binary(.subtract, condition.left, condition.right)
                    guard let roots = RationalForm.extract(difference)?.reduced().top.roots() else { continue }
                    for root in roots where boundaries.insert(root.value).inserted {
                        let x = root.value
                        let delta = max(1e-7, x.ulp * 32)
                        let a = sample(x - delta), b = sample(x + delta), c = sample(x)
                        var kind = FunctionBreak.Kind.boundary
                        if let a, let b, abs(a - b) > 1e-4 * max(1, abs(a), abs(b)) || c == nil {
                            kind = .possibleJump
                        }
                        result.breaks.append(FunctionBreak(x, label: root.expression, kind: kind))
                    }
                }
            }
            result.breaks.sort { $0.x < $1.x }
        }
        return result
    }
}

private extension RationalForm {
    var profile: FunctionProfile {
        var result = FunctionProfile()
        result.domain = domain
        guard !empty else {
            result.range = "∅"
            result.completeBreaks = true
            return result
        }
        if let exclusions {
            result.completeBreaks = true
            for root in exclusions {
                guard let pole = root.zeros(bottom) else { result.completeBreaks = false; continue }
                let limit = top.sample(root.value) / bottom.sample(root.value)
                let hole = !pole && limit.isFinite ? limit : nil
                result.breaks.append(
                    FunctionBreak(
                        root.value, label: root.expression, kind: pole ? .pole : .hole, limit: hole))
                if pole { result.asymptotes.append("x = \(root.expression)") }
            }
        }
        if bottom.degree > 0, let q = top.dividing(by: bottom), q.quotient.degree <= 1 {
            result.asymptotes.append("y = \(q.quotient.text)")
        }
        result.range = image
        return result
    }

    /// Recognize complete images only. A hidden exclusion changes the range of
    /// a linear function, but need not change that of a quadratic.
    var image: String? {
        if bottom == .one && top.degree == 0 { return "{\(top[0])}" }
        guard let exclusions else { return nil }
        if bottom == .one {
            if top.degree == 1 {
                let removed = exclusions.compactMap { x in x.fraction.flatMap { top.evaluated(at: $0) } }
                guard removed.count == exclusions.count else { return nil }
                if removed.isEmpty { return "ℝ" }
                return "ℝ ∖ {" + removed.map(\.description).joined(separator: ", ") + "}"
            }
            guard exclusions.isEmpty else { return nil }
            if !top.degree.isMultiple(of: 2) { return "ℝ" }
            if top.degree == 2, let y = top.vertexValue {
                return top.leading.numerator > 0 ? "[\(y), +∞)" : "(−∞, \(y)]"
            }
            if (1..<top.degree).allSatisfy({ top[$0] == .zero }) {
                return top.leading.numerator > 0 ? "[\(top[0]), +∞)" : "(−∞, \(top[0])]"
            }
            return nil
        }
        guard exclusions.allSatisfy({ $0.zeros(bottom) == true }) else { return nil }
        if bottom.degree == 1, top.degree <= 1, let value = top[1].divided(by: bottom[1]) {
            guard let p = bottom.multiplied(by: Polynomial([value])), p != top else { return nil }
            return "ℝ ∖ {\(value)}"
        }
        if bottom.degree == 2, top.degree == 0, bottom.leading.numerator > 0,
            let m = bottom.vertexValue, top[0] != .zero
        {
            let positive = top[0].numerator > 0
            if m == .zero { return positive ? "(0, +∞)" : "(−∞, 0)" }
            guard let bound = top[0].divided(by: m) else { return nil }
            if m.numerator > 0 { return positive ? "(0, \(bound)]" : "[\(bound), 0)" }
            return positive ? "(−∞, \(bound)] ∪ (0, +∞)" : "(−∞, 0) ∪ [\(bound), +∞)"
        }
        return nil
    }
}

extension Polynomial {
    var vertexValue: ExactFraction? {
        guard degree == 2, let twice = self[2].multiplied(by: .two), let x = self[1].negative.divided(by: twice)
        else { return nil }
        return evaluated(at: x)
    }
}

/// Recognize a·g(bx+c)+d. Require exact affine coefficients before stating a
/// global domain or range. The source remains available for unrecognized forms.
private struct ElementaryTransform {
    let function: RealFunction
    let b: ExactFraction
    let c: ExactFraction
    var a = ExactFraction.one
    var d = ExactFraction.zero

    static func match(_ term: RealTerm) -> Self? {
        func leaf(_ fn: RealFunction, _ inner: RealTerm) -> Self? {
            guard let form = RationalForm.extract(inner)?.reduced(), form.bottom == .one,
                form.exclusions?.isEmpty == true, form.top.degree == 1
            else { return nil }
            return Self(function: fn, b: form.top[1], c: form.top[0])
        }
        switch term {
        case .function(let function, let input): return leaf(function, input)
        case .negative(let input):
            guard var transform = match(input) else { return nil }
            transform.a = transform.a.negative
            transform.d = transform.d.negative
            return transform
        case .binary(.power, .number(let base), let exponent) where base.value > 0 && base.value != 1:
            return leaf(.exp, exponent)
        case .binary(.logarithm, .number(let base), let argument) where base.value > 0 && base.value != 1:
            return leaf(.log, argument)
        case .binary(let op, let left, let right):
            let onLeft = right.number == nil
            guard let number = (onLeft ? left : right).number?.exact,
                var transform = match(onLeft ? right : left)
            else { return nil }
            switch op {
            case .add, .subtract:
                if op == .subtract && onLeft {
                    transform.a = transform.a.negative
                    transform.d = transform.d.negative
                }
                guard let shift = transform.d.adding(op == .subtract && !onLeft ? number.negative : number) else {
                    return nil
                }
                transform.d = shift
            case .multiply, .divide:
                guard op == .multiply || !onLeft,
                    let factor = op == .multiply ? number : ExactFraction.one.divided(by: number),
                    let scale = transform.a.multiplied(by: factor), let shift = transform.d.multiplied(by: factor)
                else { return nil }
                transform.a = scale
                transform.d = shift
            default: return nil
            }
            return transform
        default: return nil
        }
    }

    func profile(in interval: ClosedRange<Double>) -> FunctionProfile? {
        var result = FunctionProfile()
        result.domain = "ℝ"
        result.completeBreaks = true
        let increasing = a.numerator > 0
        func ray(closed: Bool) -> String {
            if increasing { return (closed ? "[" : "(") + "\(d), +∞)" }
            return "(−∞, \(d)" + (closed ? "]" : ")")
        }
        switch function {
        case .sin, .cos, .sec, .csc:
            guard let low = d.adding(a.magnitude.negative), let high = d.adding(a.magnitude) else { return nil }
            if function == .sin || function == .cos {
                result.range = "[\(low), \(high)]"
            } else {
                result.range = "(−∞, \(low)] ∪ [\(high), +∞)"
            }
        case .tan, .cot, .sinh, .cbrt:
            result.range = "ℝ"
        case .tanh:
            guard let low = d.adding(a.magnitude.negative), let high = d.adding(a.magnitude) else { return nil }
            result.range = "(\(low), \(high))"
            result.asymptotes = ["y = \(low)", "y = \(high)"]
        case .cosh:
            guard let bound = d.adding(a) else { return nil }
            result.range = increasing ? "[\(bound), +∞)" : "(−∞, \(bound)]"
        case .exp:
            result.range = ray(closed: false)
            result.asymptotes = ["y = \(d)"]
        case .abs: result.range = ray(closed: true)
        case .ln, .log, .log2, .sqrt:
            guard let limit = c.negative.divided(by: b) else { return nil }
            let root = function == .sqrt
            if b.numerator > 0 {
                result.domain = (root ? "[" : "(") + "\(limit), +∞)"
            } else {
                result.domain = "(−∞, \(limit)" + (root ? "]" : ")")
            }
            if root {
                result.range = ray(closed: true)
                result.breaks = [
                    FunctionBreak(limit.value, label: limit.description, kind: .boundary, limit: d.value)
                ]
            } else {
                result.range = "ℝ"
                if a != .zero {
                    result.asymptotes = ["x = \(limit)"]
                    result.breaks = [FunctionBreak(limit.value, label: limit.description, kind: .pole)]
                }
            }
        case .asin, .acos, .atan:
            if function != .atan {
                guard let p = ExactFraction.one.negative.adding(c.negative)?.divided(by: b),
                    let q = ExactFraction.one.adding(c.negative)?.divided(by: b)
                else { return nil }
                result.domain = b.numerator > 0 ? "[\(p), \(q)]" : "[\(q), \(p)]"
            }
            guard let half = a.divided(by: .two) else { return nil }
            let lower = function == .acos ? ExactFraction.zero : half.negative
            let upper = function == .acos ? a : half
            func format(_ multiplier: ExactFraction) -> String {
                if multiplier == .zero { return d.description }
                let prefix = d == .zero ? "" : "\(d) + "
                return prefix + "(\(multiplier))π"
            }
            let low = format(increasing ? lower : upper), high = format(increasing ? upper : lower)
            if function == .atan {
                result.range = "(\(low), \(high))"
                result.asymptotes = ["y = \(low)", "y = \(high)"]
            } else {
                result.range = "[\(low), \(high)]"
            }
        case .floor, .ceil:
            result.completeBreaks = false
            result.range = "{\(a)k + \(d) | k ∈ ℤ}"
        }
        if a != .zero && [.sin, .cos, .tan, .cot, .sec, .csc].contains(function) {
            let multiplier = (function == .tan || function == .cot) ? 1.0 : 2.0
            result.period = multiplier * .pi / abs(b.value)
        }
        if [.tan, .cot, .sec, .csc].contains(function) {
            let offset = (function == .tan || function == .sec) ? Double.pi / 2 : 0
            let period = offset == 0 ? "kπ" : "π/2 + kπ"
            let points = "(\(period) − (\(c))) / (\(b))，k ∈ ℤ"
            result.domain = "{x ∈ ℝ | x ≠ " + points + "}"
            result.asymptotes = ["x = " + points]
            let p = (interval.lowerBound * b.value + c.value - offset) / .pi
            let q = (interval.upperBound * b.value + c.value - offset) / .pi
            guard let first = Int(exactly: min(p, q).rounded(.up)),
                let last = Int(exactly: max(p, q).rounded(.down)),
                max(p.magnitude, q.magnitude) < 1e13, last - first <= 512
            else { result.crowded = true; result.completeBreaks = false; return result }
            if first <= last {
                result.breaks = (first...last).map { k in
                    FunctionBreak(
                        (Double(k) * .pi + offset - c.value) / b.value, kind: a == .zero ? .hole : .pole,
                        limit: a == .zero ? d.value : nil)
                }.sorted { $0.x < $1.x }
            }
        }
        if a == .zero { result.range = "{\(d)}"; result.asymptotes = [] }
        return result
    }
}

/// A sufficient condition, never a guess about cancellation or a reformulated
/// denominator. Composition and sums of total continuous functions stay total.
private extension RealTerm {
    var continuousOnRealLine: Bool {
        switch self {
        case .number, .x: return true
        case .parameter, .cases, .invalid: return false
        case .negative(let input): return input.continuousOnRealLine
        case .function(let fn, let input):
            switch fn {
            case .sin, .cos, .sinh, .cosh, .tanh, .atan, .exp, .abs, .cbrt: return input.continuousOnRealLine
            default: return false
            }
        case .binary(let op, let left, let right):
            switch op {
            case .add, .subtract, .multiply, .minimum, .maximum:
                return left.continuousOnRealLine && right.continuousOnRealLine
            case .divide:
                if let denominator = right.number { return denominator.value != 0 && left.continuousOnRealLine }
                if case .function(.exp, let exponent) = right {
                    return left.continuousOnRealLine && exponent.continuousOnRealLine
                }
                return false
            case .power:
                if let base = left.number, base.value > 0 { return right.continuousOnRealLine }
                guard let exponent = right.number?.exact, exponent.numerator > 0,
                    !exponent.denominator.isMultiple(of: 2)
                else { return false }
                return left.continuousOnRealLine
            case .root:
                guard let n = left.number?.exact, n.denominator == 1, (1...63).contains(n.numerator),
                    !n.numerator.isMultiple(of: 2)
                else { return false }
                return right.continuousOnRealLine
            case .logarithm: return false
            }
        }
    }
}
