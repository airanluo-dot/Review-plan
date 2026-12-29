import Foundation

/// Use four-lane Horner evaluation only for an already expanded polynomial.
/// Never expand a translated power, cancel a denominator or erase a hole
/// to reach this path. Exact algebra remains in Polynomial and RealExpression.
struct PolynomialSampler {
    private var coefficients = SIMD4<Double>.zero
    private var fourth = 0.0

    init?(_ expression: RealTerm) {
        var seen = 0
        guard collect(expression, multiplier: 1, seen: &seen) else { return nil }
    }

    private mutating func collect(_ expression: RealTerm, multiplier: Double, seen: inout Int) -> Bool {
        switch expression {
        case .binary(.add, let a, let b):
            return collect(a, multiplier: multiplier, seen: &seen)
                && collect(b, multiplier: multiplier, seen: &seen)
        case .binary(.subtract, let a, let b):
            return collect(a, multiplier: multiplier, seen: &seen)
                && collect(b, multiplier: -multiplier, seen: &seen)
        case .negative(let value): return collect(value, multiplier: -multiplier, seen: &seen)
        default: break
        }
        let degree: Int
        let value: Double
        if case .number(let c) = expression {
            degree = 0
            value = multiplier * c.value
        } else if case .binary(.multiply, .number(let c), let power) = expression,
            let n = Self.degree(power)
        {
            degree = n
            value = multiplier * c.value
        } else if let n = Self.degree(expression) {
            degree = n
            value = multiplier
        } else {
            return false
        }

        let mask = 1 << degree
        guard seen & mask == 0, value == 0 || (1e-40...1e24).contains(abs(value)) else { return false }
        seen |= mask
        if degree == 4 { fourth = value } else { coefficients[degree] = value }
        return true
    }

    private static func degree(_ expression: RealTerm) -> Int? {
        switch expression {
        case .x: return 1
        case .binary(.power, .x, .number(let n)):
            guard let power = n.exact, power.denominator == 1, (1...4).contains(power.numerator) else { return nil }
            return Int(power.numerator)
        default: return nil
        }
    }

    func values(at x: SIMD4<Double>) -> SIMD4<Double> {
        let cubic = x * fourth + coefficients[3]
        let quadratic = cubic * x + coefficients[2]
        let linear = quadratic * x + coefficients[1]
        return linear * x + coefficients[0]
    }
}
