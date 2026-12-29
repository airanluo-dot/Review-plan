import Foundation

/// Cartesian classroom arithmetic with exact rational coefficients. Neither
/// the real plot sampler nor the automatic integer grader accepts complex inputs.
public struct ExactComplex: Equatable, Sendable, CustomStringConvertible {
    public let real: ExactFraction
    public let imaginary: ExactFraction
    public var description: String {
        if imaginary == .zero { return real.description }
        let coefficient: String
        if imaginary.magnitude == .one {
            coefficient = ""
        } else if imaginary.denominator == 1 {
            coefficient = imaginary.magnitude.description
        } else {
            coefficient = "(\(imaginary.magnitude))"
        }
        let term = coefficient + "i"
        if real == .zero { return (imaginary < .zero ? "−" : "") + term }
        return real.description + (imaginary < .zero ? " − " : " + ") + term
    }

    static let zero = ExactComplex(real: .zero, imaginary: .zero)
    static let one = ExactComplex(real: .one, imaginary: .zero)
    static let i = ExactComplex(real: .zero, imaginary: .one)
    static let overflow = RealFailure.precision("复数中间值超过精确分数范围")
    static let unsupported = RealFailure.unsupported("支持复数 i 的有理数四则运算与 z 的实系数一次、二次方程")

    var negative: Self { Self(real: real.negative, imaginary: imaginary.negative) }
    var conjugate: Self { Self(real: real, imaginary: imaginary.negative) }

    func adding(_ other: Self) throws -> Self {
        guard let a = real.adding(other.real), let b = imaginary.adding(other.imaginary) else {
            throw Self.overflow
        }
        return Self(real: a, imaginary: b)
    }

    func multiplied(by other: Self) throws -> Self {
        guard let ac = real.multiplied(by: other.real), let bd = imaginary.multiplied(by: other.imaginary),
            let ad = real.multiplied(by: other.imaginary), let bc = imaginary.multiplied(by: other.real),
            let a = ac.adding(bd.negative), let b = ad.adding(bc)
        else { throw Self.overflow }
        return Self(real: a, imaginary: b)
    }

    func divided(by other: Self) throws -> Self {
        guard other != .zero else { throw RealFailure.unsupported("复数分母不能为零") }
        let d = try other.multiplied(by: other.conjugate).real
        let n = try multiplied(by: other.conjugate)
        guard let a = n.real.divided(by: d), let b = n.imaginary.divided(by: d) else { throw Self.overflow }
        return Self(real: a, imaginary: b)
    }
}

struct ComplexPolynomial: Equatable {
    let coefficients: [ExactComplex]
    var degree: Int { coefficients.count - 1 }
    var constant: ExactComplex { coefficients[0] }
    var negative: Self { Self(coefficients.map(\.negative)) }
    private static let unit = Self([.one])
    static let zero = Self([.zero])

    private init(_ input: [ExactComplex]) {
        var values = input
        while values.count > 1 && values.last == .zero { values.removeLast() }
        coefficients = values
    }

    func adding(_ other: Self) throws -> Self {
        let values = try (0...max(degree, other.degree)).map { i in
            let a = i <= degree ? coefficients[i] : .zero
            return try a.adding(i <= other.degree ? other.coefficients[i] : .zero)
        }
        return Self(values)
    }

    private func multiplied(by other: Self) throws -> Self {
        guard degree + other.degree <= 2 else { throw ExactComplex.unsupported }
        var values = [ExactComplex](repeating: .zero, count: degree + other.degree + 1)
        for (i, a) in coefficients.enumerated() {
            for (j, b) in other.coefficients.enumerated() {
                values[i + j] = try values[i + j].adding(a.multiplied(by: b))
            }
        }
        return Self(values)
    }

    private func power(_ n: Int64) throws -> Self {
        // A nonconstant base to a nonpositive power could have exclusions.
        // Never simplify such a polynomial and lose its original domain.
        guard (-64...64).contains(n), degree == 0 || n > 0, n > 0 || self != .zero else {
            throw ExactComplex.unsupported
        }
        let factor = n < 0 ? try Self([ExactComplex.one.divided(by: constant)]) : self
        var result = Self.unit
        for _ in 0..<abs(n) { result = try result.multiplied(by: factor) }
        return result
    }

    static func parse(_ term: RealTerm) throws -> Self {
        switch term {
        case .number(let n):
            guard let f = n.exact else { throw ExactComplex.unsupported }
            return Self([ExactComplex(real: f, imaginary: .zero)])
        case .parameter("i"): return Self([.i])
        case .x: return Self([.zero, .one])
        case .negative(let input): return try parse(input).negative
        case .binary(let operation, let left, let right):
            let a = try parse(left), b = try parse(right)
            switch operation {
            case .add: return try a.adding(b)
            case .subtract: return try a.adding(b.negative)
            case .multiply: return try a.multiplied(by: b)
            case .divide:
                guard b.degree == 0 else { throw ExactComplex.unsupported }
                return try Self(a.coefficients.map { try $0.divided(by: b.constant) })
            case .power:
                guard b.degree == 0, b.constant.imaginary == .zero, b.constant.real.denominator == 1 else {
                    throw ExactComplex.unsupported
                }
                return try a.power(b.constant.real.numerator)
            default: throw ExactComplex.unsupported
            }
        case .function(.sqrt, let argument):
            let z = try parse(argument)
            guard z.degree == 0, z.constant.imaginary == .zero,
                let s = z.constant.real.magnitude.root(2)
            else { throw ExactComplex.unsupported }
            return Self([
                z.constant.real < .zero
                    ? ExactComplex(real: .zero, imaginary: s)
                    : ExactComplex(real: s, imaginary: .zero)
            ])
        default: throw ExactComplex.unsupported
        }
    }
}
