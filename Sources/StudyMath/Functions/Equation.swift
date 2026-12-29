import Foundation

public struct RealRoot: Equatable, Sendable {
    /// An exact fraction or an unevaluated symbolic expression.
    public let expression: String
    public let value: Double
    let fraction: ExactFraction?
    /// A non-rational root of a quadratic with rational coefficients has that
    /// quadratic as a minimal polynomial, up to a nonzero scalar.
    let quadratic: Polynomial?

    init(_ fraction: ExactFraction) {
        expression = fraction.description
        value = fraction.value
        self.fraction = fraction
        quadratic = nil
    }

    init(expression: String, value: Double, quadratic: Polynomial? = nil) {
        self.expression = expression
        self.value = value
        self.quadratic = quadratic
        fraction = nil
    }

    public var display: String {
        if fraction != nil { return expression }
        return expression + " ≈ " + MathNumber.format(value)
    }

    func zeros(_ polynomial: Polynomial) -> Bool? {
        if let fraction { return polynomial.evaluated(at: fraction).map { $0 == .zero } }
        if let quadratic { return polynomial.dividing(by: quadratic)?.remainder.isZero }
        return nil
    }
}

public enum RealSolutions: Equatable, Sendable {
    case none
    case finite([RealRoot])
    case infinite(domain: String)
    case periodic([String])
    case undetermined

    public var display: String {
        switch self {
        case .none: return "无实数解"
        case .finite(let values): return values.map { "x = " + $0.display }.joined(separator: "，")
        case .infinite(let domain): return "无穷多解，x ∈ " + domain
        case .periodic(let forms): return forms.map { "x = " + $0 }.joined(separator: " 或 ") + "，k ∈ ℤ"
        case .undetermined: return "无法确定完整实数解集，可在图中检查局部近似结果"
        }
    }
}

extension Polynomial {
    /// nil = no proof of the complete set, [] = proved no real roots.
    func roots() -> [RealRoot]? {
        if degree == 0 { return isZero ? nil : [] }
        if degree == 1 { return self[0].negative.divided(by: self[1]).map { [RealRoot($0)] } }
        if degree == 2 { return quadraticRoots() }
        if valuesHaveOneSignAndEvenPowers { return [] }
        // Keep higher-degree recognition intentionally bounded. A failed
        // factor search is *not* evidence that a polynomial has no roots.
        for i in 0...48 {
            for integer in i == 0 ? [0] : [i, -i] {
                let candidate = ExactFraction(Int64(integer))!
                guard evaluated(at: candidate) == .zero else { continue }
                guard let q = dividing(by: Polynomial([candidate.negative, .one])),
                    q.remainder.isZero, var roots = q.quotient.roots()
                else { return nil }
                if !roots.contains(where: { $0.fraction == candidate }) { roots.append(RealRoot(candidate)) }
                return roots.sorted { $0.value < $1.value }
            }
        }
        return nil
    }

    private var valuesHaveOneSignAndEvenPowers: Bool {
        guard self[0] != .zero else { return false }
        let negative = self[0].numerator < 0
        return (1...degree).allSatisfy { i in
            self[i] == .zero || (i.isMultiple(of: 2) && (self[i].numerator < 0) == negative)
        }
    }

    private func quadraticRoots() -> [RealRoot]? {
        let a = self[2], b = self[1], c = self[0]
        guard let twice = a.multiplied(by: .two), let product = twice.multiplied(by: .two)?.multiplied(by: c),
            let discriminant = b.multiplied(by: b)?.adding(product.negative)
        else { return nil }
        if discriminant.numerator < 0 { return [] }
        if let square = discriminant.root(2) {
            guard let x = b.negative.adding(square)?.divided(by: twice),
                let y = b.negative.adding(square.negative)?.divided(by: twice)
            else { return nil }
            if x == y { return [RealRoot(x)] }
            return [RealRoot(x), RealRoot(y)].sorted { $0.value < $1.value }
        }
        // Avoid catastrophic cancellation in the smaller root. The other
        // value follows from the product of the roots c/a.
        let signed = b.numerator >= 0 ? -sqrt(discriminant.value) : sqrt(discriminant.value)
        let q = (-b.value + signed) / 2
        let x = q / a.value, y = c.value / q
        guard x.isFinite, y.isFinite else { return nil }
        func root(_ estimate: Double, minus: Bool) -> RealRoot {
            let sign = minus ? "−" : "+"
            let expression = "(\(b.negative) \(sign) √(\(discriminant))) / (\(twice))"
            return RealRoot(expression: expression, value: estimate, quadratic: self)
        }
        return [root(x, minus: signed < 0), root(y, minus: signed > 0)].sorted { $0.value < $1.value }
    }
}

extension RationalForm {
    var exclusions: [RealRoot]? {
        guard !empty else { return nil }
        var roots = [RealRoot]()
        for restriction in restrictions where restriction.degree > 0 {
            guard let values = restriction.roots() else { return nil }
            for value in values {
                if let fraction = value.fraction {
                    if !roots.contains(where: { $0.fraction == fraction }) { roots.append(value) }
                } else if !roots.contains(value) {
                    roots.append(value)
                }
            }
        }
        return roots.sorted { $0.value < $1.value }
    }

    var domain: String {
        if empty { return "∅" }
        if let exclusions {
            if exclusions.isEmpty { return "ℝ" }
            return "ℝ ∖ {" + exclusions.map(\.expression).joined(separator: ", ") + "}"
        }
        return "{x ∈ ℝ | " + restrictions.filter { $0.degree > 0 }.map { "\($0.text) ≠ 0" }.joined(separator: "，")
            + "}"
    }

    func solutions() -> RealSolutions {
        if empty { return .none }
        if top.isZero { return .infinite(domain: domain) }
        guard let roots = top.roots() else { return .undetermined }
        var admissible = [RealRoot]()
        for root in roots {
            var valid = true
            for condition in restrictions {
                guard let excluded = root.zeros(condition) else { return .undetermined }
                if excluded { valid = false; break }
            }
            if valid { admissible.append(root) }
        }
        return admissible.isEmpty ? .none : .finite(admissible)
    }
}

extension BoundFunction {
    /// If a denominator cancels, the original excluded values remain visible.
    public var simplified: String? {
        if let number = term.number { return number.exactText }
        guard let rational = RationalForm.extract(term)?.reduced() else { return nil }
        let domain = rational.domain
        return rational.text + (domain == "ℝ" || rational.empty ? "" : "，x ∈ \(domain)")
    }

    public func solve(_ other: BoundFunction? = nil) -> RealSolutions {
        if case .invalid(.domain) = term { return .none }
        if let other, case .invalid(.domain) = other.term { return .none }
        if case .invalid = term { return .undetermined }
        if let other, case .invalid = other.term { return .undetermined }
        let difference = other.map { RealTerm.binary(.subtract, term, $0.term) } ?? term
        if let rational = RationalForm.extract(difference)?.reduced() {
            let result = rational.solutions()
            if result != .undetermined { return result }
        }
        var equation = ElementaryEquation()
        return equation.solve(term, other?.term)
    }
}
