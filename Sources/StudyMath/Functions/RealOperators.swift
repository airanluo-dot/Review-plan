import Foundation

enum RealOperator: String, Equatable, Sendable {
    case add = "+", subtract = "-", multiply = "*", divide = "/", power = "^"
    case logarithm = "log", root, minimum = "min", maximum = "max"

    func sample(_ a: Double, _ b: Double, exponent: ExactFraction?) -> Double {
        switch self {
        case .add: return a + b
        case .subtract: return a - b
        case .multiply: return Self.nonUnderflow(a * b, a != 0 && b != 0)
        case .divide: return b == 0 ? .nan : Self.nonUnderflow(a / b, a != 0)
        case .power:
            if a == 0 && b <= 0 { return .nan }
            if b == 2 { return Self.nonUnderflow(a * a, a != 0) }
            if a < 0 {
                if let rational = exponent {
                    guard !rational.denominator.isMultiple(of: 2) else { return .nan }
                    let magnitude = Self.nonUnderflow(pow(-a, b), true)
                    return rational.numerator.isMultiple(of: 2) ? magnitude : -magnitude
                }
                guard let integer = Int64(exactly: b), abs(b) < 9_007_199_254_740_992 else { return .nan }
                let magnitude = Self.nonUnderflow(pow(-a, b), true)
                return integer.isMultiple(of: 2) ? magnitude : -magnitude
            }
            return Self.nonUnderflow(pow(a, b), a != 0)
        case .logarithm:
            guard a > 0, a != 1, b > 0 else { return .nan }
            return log(b) / log(a)
        case .root:
            guard let order = Int64(exactly: a), (1...63).contains(order) else { return .nan }
            if b < 0 {
                return order.isMultiple(of: 2) ? .nan : -pow(-b, 1 / a)
            }
            return pow(b, 1 / a)
        case .minimum: return min(a, b)
        case .maximum: return max(a, b)
        }
    }

    private static func nonUnderflow(_ result: Double, _ nonzero: Bool) -> Double {
        nonzero && result == 0 ? .nan : result
    }

    func apply(_ a: MathNumber, _ b: MathNumber) throws -> MathNumber {
        let x = a.value, y = b.value
        switch self {
        case .divide where y == 0:
            throw RealFailure.domain("分母不能为 0")
        case .power where x == 0 && y <= 0:
            throw RealFailure.domain(y == 0 ? "没有约定 0⁰ 的值" : "0 不能取负次幂")
        case .power where x < 0:
            guard let exponent = b.exact else { throw RealFailure.precision("负底数的指数需要可判定的精确分数") }
            guard !exponent.denominator.isMultiple(of: 2) else { throw RealFailure.domain("负数不能开偶次方") }
        case .logarithm where x == 1 && a.exact != .one:
            throw RealFailure.precision("无法判断对数底数是否等于 1")
        case .logarithm where x <= 0 || x == 1 || y <= 0:
            throw RealFailure.domain("对数底数必须正且不等于 1，真数必须为正")
        case .root:
            guard let order = Int64(exactly: x), order > 0 else { throw RealFailure.domain("根指数必须是正整数") }
            if order > 63 { throw RealFailure.unsupported("根指数超过 63") }
            if y < 0 && order.isMultiple(of: 2) { throw RealFailure.domain("负数不能开偶次方") }
        case .minimum: return try Relation.lessEqual.holds(a, b) ? a : b
        case .maximum: return try Relation.greaterEqual.holds(a, b) ? a : b
        default: break
        }

        if self == .power && b.exact == .zero && x != 0 { return MathNumber(.one) }
        if self == .power && b.exact == .one { return a }
        if a.euler && b.euler {
            if self == .subtract { return MathNumber(.zero) }
            if self == .divide || self == .logarithm { return MathNumber(.one) }
        }
        if let left = a.exact, let right = b.exact {
            let result: ExactFraction?
            switch self {
            case .add: result = left.adding(right)
            case .subtract: result = left.adding(right.negative)
            case .multiply: result = left.multiplied(by: right)
            case .divide: result = left.divided(by: right)
            case .power: result = left.root(right.denominator)?.raised(to: right.numerator)
            case .root: result = right.root(left.numerator)
            case .logarithm:
                let n = (log(y) / log(x)).rounded()
                // A logarithm is exact only after an integer-power check.
                if let k = Int64(exactly: n), left.raised(to: k) == right {
                    result = ExactFraction(k)
                } else {
                    result = nil
                }
            case .minimum, .maximum: result = nil
            }
            if let result { return MathNumber(result) }
        }
        if let left = a.piFactor, let right = b.piFactor {
            if self == .divide, let result = left.divided(by: right) { return MathNumber(result) }
            if self == .add, let factor = left.adding(right) { return MathNumber(piFactor: factor) }
            if self == .subtract, let factor = left.adding(right.negative) { return MathNumber(piFactor: factor) }
        }
        if self == .multiply, let left = a.piFactor, let right = b.exact,
            let factor = left.multiplied(by: right)
        {
            return MathNumber(piFactor: factor)
        }
        if self == .multiply, let left = a.exact, let right = b.piFactor,
            let factor = left.multiplied(by: right)
        {
            return MathNumber(piFactor: factor)
        }
        if self == .divide, let left = a.piFactor, let right = b.exact,
            let factor = left.divided(by: right)
        {
            return MathNumber(piFactor: factor)
        }
        let value = sample(x, y, exponent: b.exact)
        guard value.isFinite else { throw RealFailure.precision("结果超出了有限数值范围") }
        if (self == .add || self == .subtract) && value == 0 && !(x == 0 && y == 0) {
            let identical = self == .add ? a == b.negative : a == b
            guard identical && a.exact != nil else {
                throw RealFailure.precision("相减时有效数字可能已丢失")
            }
        }
        return MathNumber(approximation: value)
    }
}

enum RealFunction: String, CaseIterable, Sendable {
    case sin, cos, tan, cot, sec, csc, asin, acos, atan
    case sinh, cosh, tanh, sqrt, cbrt, ln, log, log2, exp, abs, floor, ceil

    static func named(_ name: String) -> Self? {
        switch name {
        case "arcsin": return .asin
        case "arccos": return .acos
        case "arctan": return .atan
        default: return Self(rawValue: name)
        }
    }

    private func stable(_ x: Double, divisor: Double) -> Bool {
        Swift.abs(divisor) > 8 * max(Double.ulpOfOne, x.ulp)
    }

    func sample(_ x: Double) -> Double {
        switch self {
        case .sin: return Swift.abs(x) < 1e14 ? Foundation.sin(x) : .nan
        case .cos: return Swift.abs(x) < 1e14 ? Foundation.cos(x) : .nan
        case .tan, .sec:
            let c = Foundation.cos(x)
            guard stable(x, divisor: c) else { return .nan }
            return self == .sec ? 1 / c : Foundation.sin(x) / c
        case .cot, .csc:
            let s = Foundation.sin(x)
            guard stable(x, divisor: s) else { return .nan }
            return self == .csc ? 1 / s : Foundation.cos(x) / s
        case .asin: return Foundation.asin(x)
        case .acos: return Foundation.acos(x)
        case .atan: return Foundation.atan(x)
        case .sinh: return Foundation.sinh(x)
        case .cosh: return Foundation.cosh(x)
        case .tanh: return Foundation.tanh(x)
        case .sqrt: return Foundation.sqrt(x)
        case .cbrt: return Foundation.cbrt(x)
        case .ln: return x > 0 ? Foundation.log(x) : .nan
        case .log: return x > 0 ? Foundation.log10(x) : .nan
        case .log2: return x > 0 ? Foundation.log2(x) : .nan
        case .exp:
            let y = Foundation.exp(x)
            return y == 0 ? .nan : y
        case .abs: return Swift.abs(x)
        case .floor: return x.rounded(.down)
        case .ceil: return x.rounded(.up)
        }
    }

    func apply(_ n: MathNumber) throws -> MathNumber {
        let x = n.value
        if n.euler && self == .ln { return MathNumber(.one) }
        if n.exact == .one && self == .exp { return .e }
        if [.ln, .log, .log2].contains(self), x <= 0 { throw RealFailure.domain("对数的真数必须为正") }
        if [.asin, .acos].contains(self), Swift.abs(x) > 1 { throw RealFailure.domain("参数必须在 [−1, 1] 中") }
        if self == .sqrt && x < 0 { throw RealFailure.domain("负数不能开平方") }
        if self == .log || self == .log2 {
            return try RealOperator.logarithm.apply(MathNumber(self == .log ? ExactFraction(10)! : .two), n)
        }
        if let fraction = n.exact {
            switch self {
            case .sqrt, .cbrt:
                if let root = fraction.root(self == .sqrt ? 2 : 3) { return MathNumber(root) }
            case .abs: return MathNumber(fraction.magnitude)
            case .floor, .ceil:
                var integer = fraction.numerator / fraction.denominator
                if fraction.denominator > 1 {
                    if self == .floor && x < 0 { integer -= 1 }
                    if self == .ceil && x > 0 { integer += 1 }
                }
                if let result = ExactFraction(integer) { return MathNumber(result) }
            case .ln where fraction == .one: return MathNumber(.zero)
            case .asin, .acos, .atan:
                let sign: Int64 = fraction.numerator < 0 ? -1 : 1
                if fraction == .zero {
                    return self == .acos ? MathNumber(piFactor: ExactFraction(1, 2)!) : MathNumber(.zero)
                }
                if fraction.magnitude == .one {
                    if self == .acos { return sign == 1 ? MathNumber(.zero) : MathNumber(piFactor: .one) }
                    return MathNumber(piFactor: ExactFraction(sign, self == .atan ? 4 : 2)!)
                }
                if fraction.magnitude == ExactFraction(1, 2) && self != .atan {
                    return MathNumber(
                        piFactor: self == .asin ? ExactFraction(sign, 6)! : ExactFraction(sign == 1 ? 1 : 2, 3)!)
                }
            case .exp where fraction == .zero: return MathNumber(.one)
            default: break
            }
        }
        if let factor = n.piFactor ?? (n.exact == .zero ? ExactFraction.zero : nil),
            [.sin, .cos, .tan, .cot, .sec, .csc].contains(self), let answer = try exactAngle(factor)
        {
            return answer
        }
        let result = sample(x)
        guard result.isFinite else { throw RealFailure.precision("接近极点或超出数值范围") }
        return MathNumber(approximation: result)
    }

    private func exactAngle(_ factor: ExactFraction) throws -> MathNumber? {
        // Work modulo a full turn before multiplying. Even a large, exactly
        // authored odd multiple of pi must evaluate to sine zero.
        let d = factor.denominator
        if d == 4 && (self == .tan || self == .cot) {
            let n = (factor.numerator % 4 + 4) % 4
            return MathNumber(n == 1 ? .one : ExactFraction.one.negative)
        }
        guard 6 % d == 0 else { return nil }
        let index = Int(((factor.numerator % (2 * d) + 2 * d) % (2 * d)) * (6 / d))
        let twiceSine: [Int64?] = [0, 1, nil, 2, nil, 1, 0, -1, nil, -2, nil, -1]
        let a = twiceSine[index], b = twiceSine[(index + 3) % 12]
        switch self {
        case .sin: return a.flatMap { ExactFraction($0, 2) }.map { MathNumber($0) }
        case .cos: return b.flatMap { ExactFraction($0, 2) }.map { MathNumber($0) }
        case .tan, .sec:
            guard b != 0 else { throw RealFailure.domain("余弦为零") }
            if self == .sec { return b.flatMap { ExactFraction(2, $0) }.map { MathNumber($0) } }
            if a == 0 { return MathNumber(.zero) }
        case .cot, .csc:
            guard a != 0 else { throw RealFailure.domain("正弦为零") }
            if self == .csc { return a.flatMap { ExactFraction(2, $0) }.map { MathNumber($0) } }
            if b == 0 { return MathNumber(.zero) }
        default: return nil
        }
        return nil
    }
}
