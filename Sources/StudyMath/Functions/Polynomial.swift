import Foundation

/// Coefficients in ascending order. Degree and every integer operation are
/// bounded, so simplification can decline a proof without degrading to Doubles.
struct Polynomial: Equatable, Sendable {
    private var values: [ExactFraction]
    static let maxDegree = 12
    static let zero = Polynomial([.zero])
    static let one = Polynomial([.one])
    static let x = Polynomial([.zero, .one])
    var degree: Int { values.count - 1 }
    var leading: ExactFraction { values[degree] }
    var isZero: Bool { degree == 0 && leading == .zero }
    subscript(_ i: Int) -> ExactFraction { i >= 0 && i < values.count ? values[i] : .zero }

    init(_ coefficients: [ExactFraction]) {
        values = coefficients.isEmpty ? [.zero] : coefficients
        while values.count > 1 && values.last == .zero { values.removeLast() }
    }

    var negative: Self { Polynomial(values.map(\.negative)) }

    func adding(_ other: Self) -> Self? {
        var coefficients = [ExactFraction]()
        for i in 0...max(degree, other.degree) {
            guard let sum = self[i].adding(other[i]) else { return nil }
            coefficients.append(sum)
        }
        return Polynomial(coefficients)
    }

    func multiplied(by other: Self) -> Self? {
        guard degree + other.degree <= Self.maxDegree else { return nil }
        var coefficients = [ExactFraction](repeating: .zero, count: degree + other.degree + 1)
        for (i, x) in values.enumerated() where x != .zero {
            for (j, y) in other.values.enumerated() where y != .zero {
                guard let product = x.multiplied(by: y), let sum = coefficients[i + j].adding(product) else {
                    return nil
                }
                coefficients[i + j] = sum
            }
        }
        return Polynomial(coefficients)
    }

    func divided(by scalar: ExactFraction) -> Self? {
        guard scalar != .zero else { return nil }
        let result = values.compactMap { $0.divided(by: scalar) }
        return result.count == values.count ? Polynomial(result) : nil
    }

    func raised(to power: Int64) -> Self? {
        guard power >= 0 && power <= Self.maxDegree else { return nil }
        var result = Polynomial.one
        for _ in 0..<power {
            guard let next = result.multiplied(by: self) else { return nil }
            result = next
        }
        return result
    }

    func evaluated(at x: ExactFraction) -> ExactFraction? {
        var result = ExactFraction.zero
        for coefficient in values.reversed() {
            guard let next = result.multiplied(by: x)?.adding(coefficient) else { return nil }
            result = next
        }
        return result
    }

    func sample(_ x: Double) -> Double {
        var y = 0.0
        for c in values.reversed() { y = c.value.addingProduct(y, x) }
        return y
    }

    func derivative() -> Self? {
        let coefficients = values.enumerated().dropFirst().compactMap {
            $0.element.multiplied(by: ExactFraction(Int64($0.offset))!)
        }
        return coefficients.count == degree ? Polynomial(coefficients) : nil
    }

    func dividing(by divisor: Self) -> (quotient: Self, remainder: Self)? {
        guard !divisor.isZero else { return nil }
        var quotient = [ExactFraction](repeating: .zero, count: max(1, degree - divisor.degree + 1))
        var remainder = self
        while !remainder.isZero && remainder.degree >= divisor.degree {
            let i = remainder.degree - divisor.degree
            guard let coefficient = remainder.leading.divided(by: divisor.leading) else { return nil }
            quotient[i] = coefficient
            let monomial = Polynomial(Array(repeating: ExactFraction.zero, count: i) + [coefficient])
            guard let product = monomial.multiplied(by: divisor),
                let next = remainder.adding(product.negative), next.isZero || next.degree < remainder.degree
            else { return nil }
            remainder = next
        }
        return (Polynomial(quotient), remainder)
    }

    func commonDivisor(with other: Self) -> Self? {
        var x = self, y = other
        while !y.isZero {
            guard let next = x.dividing(by: y)?.remainder else { return nil }
            (x, y) = (y, next)
        }
        return x.divided(by: x.leading)
    }

    var text: String {
        var result = ""
        for i in values.indices.reversed() {
            let n = values[i]
            if n == .zero { continue }
            if n.numerator < 0 {
                result += result.isEmpty ? "−" : " − "
            } else if !result.isEmpty {
                result += " + "
            }
            if n.magnitude != .one || i == 0 {
                if i > 0 && n.denominator != 1 {
                    result += "(\(n.magnitude))"
                } else {
                    result += n.magnitude.description
                }
            }
            if i > 0 { result += i > 1 ? "x^\(i)" : "x" }
        }
        return result.isEmpty ? "0" : result
    }
}

struct RationalForm: Sendable {
    let top: Polynomial
    let bottom: Polynomial
    /// Record every original denominator even after reduction or reciprocal.
    /// Both (x²−1)/(x−1) and 1/(1/(x−1)) exclude x=1.
    let restrictions: [Polynomial]
    var empty: Bool { bottom.isZero || restrictions.contains(where: \.isZero) }

    init(_ top: Polynomial, _ bottom: Polynomial = .one, excluding restrictions: [Polynomial] = []) {
        self.top = top
        self.bottom = bottom
        self.restrictions = restrictions
    }

    func reduced() -> Self {
        guard !empty && bottom != .one, let common = top.commonDivisor(with: bottom),
            let a = top.dividing(by: common)?.quotient, let b = bottom.dividing(by: common)?.quotient,
            let numerator = a.divided(by: b.leading), let denominator = b.divided(by: b.leading)
        else { return self }
        return Self(numerator, denominator, excluding: restrictions)
    }

    var text: String {
        if empty { return "定义域为空" }
        if bottom == .one { return top.text }
        return "(\(top.text)) / (\(bottom.text))"
    }

    static func extract(_ node: RealTerm) -> Self? {
        switch node {
        case .x: return Self(.x)
        case .number(let number): return number.exact.map { Self(Polynomial([$0])) }
        case .negative(let term):
            guard let f = extract(term) else { return nil }
            return Self(f.top.negative, f.bottom, excluding: f.restrictions)
        case .binary:
            let spine = node.binarySpine()
            guard var result = extract(spine.base) else { return nil }
            for (op, right) in spine.operations.reversed() {
                guard let next = combine(result, op: op, right: right) else { return nil }
                result = next
            }
            return result
        default: return nil
        }
    }

    private static func combine(_ a: Self, op: RealOperator, right: RealTerm) -> Self? {
        if op == .power {
            guard let n = right.number?.exact, n.denominator == 1,
                let p = a.top.raised(to: abs(n.numerator)), let q = a.bottom.raised(to: abs(n.numerator))
            else { return nil }
            if n.numerator > 0 { return Self(p, q, excluding: a.restrictions) }
            return Self(q, p, excluding: a.restrictions + [a.top])
        }
        guard let b = extract(right) else { return nil }
        let restrictions = a.restrictions + b.restrictions
        switch op {
        case .add, .subtract:
            guard let p = a.top.multiplied(by: b.bottom), let q = b.top.multiplied(by: a.bottom),
                let numerator = p.adding(op == .add ? q : q.negative),
                let denominator = a.bottom.multiplied(by: b.bottom)
            else { return nil }
            return Self(numerator, denominator, excluding: restrictions)
        case .multiply:
            guard let p = a.top.multiplied(by: b.top), let q = a.bottom.multiplied(by: b.bottom) else {
                return nil
            }
            return Self(p, q, excluding: restrictions)
        case .divide:
            guard let p = a.top.multiplied(by: b.bottom), let q = a.bottom.multiplied(by: b.top) else {
                return nil
            }
            return Self(p, q, excluding: restrictions + [b.top])
        default: return nil
        }
    }
}
