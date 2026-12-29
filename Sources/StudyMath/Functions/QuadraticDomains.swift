import Foundation

extension BoundFunction {
    /// Intersect a quadratic with the allowed input of a square root or a
    /// logarithm. In particular, an isolated point is still a real domain.
    func quadraticProfile() -> FunctionProfile? {
        let input: RealTerm
        let root: Bool
        var base: ExactFraction?
        switch term {
        case .function(let operation, let argument):
            input = argument
            root = operation == .sqrt
            switch operation {
            case .sqrt, .ln: break
            case .log: base = ExactFraction(10)
            case .log2: base = .two
            default: return nil
            }
        case .binary(.logarithm, .number(let number), let argument):
            guard let exact = number.exact, exact.numerator > 0, exact != .one else { return nil }
            base = exact
            input = argument
            root = false
        default: return nil
        }
        guard let form = RationalForm.extract(input)?.reduced(), form.bottom == .one,
            form.exclusions?.isEmpty == true, form.top.degree == 2,
            let roots = form.top.roots(), let extreme = form.top.vertexValue
        else { return nil }
        var result = FunctionProfile()
        result.completeBreaks = true
        let positive = form.top.leading.numerator > 0
        let reversed = base.map { $0.numerator < $0.denominator } == true
        let empty = !positive && (roots.isEmpty || (!root && roots.count == 1))
        if empty { result.domain = "∅"; result.range = "∅"; return result }
        if roots.count == 2 {
            let a = roots[0].expression, b = roots[1].expression
            if positive {
                result.domain = root ? "(−∞, \(a)] ∪ [\(b), +∞)" : "(−∞, \(a)) ∪ (\(b), +∞)"
            } else {
                result.domain = root ? "[\(a), \(b)]" : "(\(a), \(b))"
            }
        } else if let zero = roots.first {
            if !positive {
                result.domain = "{\(zero.expression)}"
            } else {
                result.domain = root ? "ℝ" : "ℝ ∖ {\(zero.expression)}"
            }
        } else {
            result.domain = "ℝ"
        }

        if root {
            let endpoint = extreme.root(2)?.description ?? "√(\(extreme))"
            if positive {
                result.range = roots.isEmpty ? "[\(endpoint), +∞)" : "[0, +∞)"
            } else {
                result.range = extreme == .zero ? "{0}" : "[0, \(endpoint)]"
            }
            if roots.count == 2 || !positive {
                result.breaks = roots.map {
                    FunctionBreak($0.value, label: $0.expression, kind: .boundary, limit: 0)
                }
            }
        } else {
            result.breaks = roots.map { FunctionBreak($0.value, label: $0.expression, kind: .pole) }
            result.asymptotes = roots.map { "x = " + $0.expression }
            if positive && !roots.isEmpty {
                result.range = "ℝ"
            } else {
                let endpoint: String
                if extreme == .one {
                    endpoint = "0"
                } else if let base {
                    let number = try? RealOperator.logarithm.apply(MathNumber(base), MathNumber(extreme))
                    endpoint = number?.exactText ?? "log(\(base),\(extreme))"
                } else {
                    endpoint = "ln(\(extreme))"
                }
                result.range = positive != reversed ? "[\(endpoint), +∞)" : "(−∞, \(endpoint)]"
            }
        }
        return result
    }
}
