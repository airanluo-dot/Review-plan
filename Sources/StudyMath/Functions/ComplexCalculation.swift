import Foundation

public struct ComplexRoot: Equatable, Sendable {
    public let exact: ExactComplex?
    public let real: Double
    public let imaginary: Double
    public let expression: String

    init(_ number: ExactComplex) {
        exact = number
        expression = number.description
        real = number.real.value
        imaginary = number.imaginary.value
    }

    init(real: Double, imaginary: Double, expression: String) {
        exact = nil
        self.real = real
        self.imaginary = imaginary
        self.expression = expression
    }

    public var display: String {
        if exact != nil { return expression }
        var estimate = MathNumber.format(real)
        if imaginary != 0 {
            estimate += (imaginary < 0 ? " − " : " + ") + MathNumber.format(abs(imaginary)) + "i"
        }
        return expression + " ≈ " + estimate
    }
}

public enum ComplexCalculation: Equatable, Sendable {
    case number(ExactComplex)
    case assertion(Bool)
    case finite([ComplexRoot])
    case all, none

    public func display(variable: String = "z") -> String {
        switch self {
        case .number(let value): return value.description
        case .assertion(let equal): return equal ? "等式成立" : "等式不成立"
        case .finite(let roots): return roots.map { "\(variable) = " + $0.display }.joined(separator: " 或 ")
        case .all: return "任意复数均满足等式"
        case .none: return "无复数解"
        }
    }

    /// Only complete i and z tokens select this domain. For example, sin(x),
    /// pi and ordinary real radicals must retain real evaluation semantics.
    static func applies(to source: String) -> Bool {
        source.split(whereSeparator: { !$0.isASCII || !$0.isLetter }).contains { $0 == "i" || $0 == "z" }
    }

    static func parse(_ source: String) throws -> Self {
        let signs = source.filter { $0 == "±" || $0 == "∓" }
        if signs.isEmpty { return try solveChain(source) }
        guard signs.count == 1, let sign = signs.first else { throw ExactComplex.unsupported }
        let first = try solveChain(source.replacingOccurrences(of: String(sign), with: "+"))
        let second = try solveChain(source.replacingOccurrences(of: String(sign), with: "-"))
        guard case .finite(var roots) = first, case .finite(let others) = second else {
            throw ExactComplex.unsupported
        }
        for root in others where !roots.contains(root) { roots.append(root) }
        return .finite(roots)
    }

    /// Accept a chain such as (z+1)^2 = z^2+2z+1 = -4 only after proving
    /// the intervening identity. Never extract an arbitrary equation from it.
    private static func solveChain(_ source: String) throws -> Self {
        let expressions = source.split(separator: "=", omittingEmptySubsequences: false)
        guard (1...8).contains(expressions.count) else { throw ExactComplex.unsupported }
        var variable = false
        let parts = try expressions.map { part -> ComplexPolynomial in
            var parser = try RealParser(String(part), complex: true)
            let result = try ComplexPolynomial.parse(parser.parse())
            if parser.usesX { variable = true }
            return result
        }
        guard let first = parts.first else { throw ExactComplex.unsupported }
        if !variable {
            if parts.count == 1 { return .number(first.constant) }
            return .assertion(parts.dropFirst().allSatisfy { $0 == first })
        }
        guard parts.count > 1 else { throw RealFailure.unsupported("请用等号写完整的 z 方程") }
        var residual = ComplexPolynomial.zero
        for (left, right) in zip(parts, parts.dropFirst()) {
            let difference = try left.adding(right.negative)
            if difference == .zero { continue }
            guard residual == .zero || residual == difference || residual == difference.negative else {
                throw RealFailure.unsupported("连续等式含有多个独立条件，请分别求解")
            }
            residual = difference
        }
        return try roots(residual)
    }

    /// Optional second explanation after a real polynomial has no real roots.
    /// Restrict the alternative to polynomials already defined on all reals.
    public static func polynomialRoots(_ left: BoundFunction, _ right: BoundFunction) throws -> Self {
        guard let form = RationalForm.extract(.binary(.subtract, left.term, right.term)),
            form.restrictions.allSatisfy({ $0.degree == 0 && !$0.isZero }), form.top.degree <= 2
        else { throw ExactComplex.unsupported }
        return try roots(ComplexPolynomial.parse(.binary(.subtract, left.term, right.term)))
    }

    private static func roots(_ residual: ComplexPolynomial) throws -> Self {
        if residual.degree == 0 { return residual.constant == .zero ? .all : .none }
        if residual.degree == 1 {
            let value = try residual.constant.negative.divided(by: residual.coefficients[1])
            return .finite([ComplexRoot(value)])
        }
        guard residual.coefficients.allSatisfy({ $0.imaginary == .zero }) else { throw ExactComplex.unsupported }
        let polynomial = Polynomial(residual.coefficients.map(\.real))
        guard let roots = polynomial.roots() else { throw ExactComplex.overflow }
        if !roots.isEmpty {
            return .finite(
                roots.map { root in
                    if let value = root.fraction { return ComplexRoot(ExactComplex(real: value, imaginary: .zero)) }
                    return ComplexRoot(real: root.value, imaginary: 0, expression: root.expression)
                })
        }
        let c = polynomial[0], b = polynomial[1], a = polynomial[2]
        guard let twice = a.multiplied(by: .two), let center = b.negative.divided(by: twice),
            let product = twice.multiplied(by: .two)?.multiplied(by: c),
            let square = b.multiplied(by: b), let magnitude = product.adding(square.negative), magnitude > .zero
        else { throw ExactComplex.overflow }
        if let radius = magnitude.root(2)?.divided(by: twice.magnitude) {
            let z = ExactComplex(real: center, imaginary: radius)
            return .finite([ComplexRoot(z.conjugate), ComplexRoot(z)])
        }
        let radius = sqrt(magnitude.value) / twice.magnitude.value
        guard radius.isFinite, radius > 0 else { throw ExactComplex.overflow }
        let radical = "(√(\(magnitude))/(\(twice.magnitude)))i"
        return .finite([
            ComplexRoot(real: center.value, imaginary: -radius, expression: "\(center) − \(radical)"),
            ComplexRoot(real: center.value, imaginary: radius, expression: "\(center) + \(radical)"),
        ])
    }
}
