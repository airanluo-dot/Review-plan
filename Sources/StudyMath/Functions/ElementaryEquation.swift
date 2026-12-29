import Foundation

/// Isolate a single real-valued operation at a time. Only invert operations
/// on a known domain. A failed proof always leaves a numerical scan available.
struct ElementaryEquation {
    private var budget = 96

    mutating func solve(_ left: RealTerm, _ right: RealTerm?) -> RealSolutions {
        guard let right else {
            if left.number?.isSymbolic == true { return .none }
            return isolate(left, at: .zero)
        }
        if let a = left.number, let b = right.number, let equal = a.exactlyEquals(b) {
            return equal ? .infinite(domain: "ℝ") : .none
        }
        if let value = right.number, value.isSymbolic {
            return isolateSymbolic(left, at: value)
        }
        if let value = left.number, value.isSymbolic {
            return isolateSymbolic(right, at: value)
        }
        if let value = right.number?.exact { return isolate(left, at: value) }
        if let value = left.number?.exact { return isolate(right, at: value) }
        if case .function(let operation, let input) = left, [.sqrt, .abs].contains(operation) {
            return squared(input, equals: right, absoluteValue: operation == .abs)
        }
        if case .function(let operation, let input) = right, [.sqrt, .abs].contains(operation) {
            return squared(input, equals: left, absoluteValue: operation == .abs)
        }
        return .undetermined
    }

    private mutating func isolateSymbolic(_ expression: RealTerm, at value: MathNumber) -> RealSolutions {
        if case .function(.sqrt, let term) = expression, let square = value.signedSquare {
            guard square >= .zero else { return .none }
            return isolate(term, at: square)
        }
        guard let text = value.exactText else { return .undetermined }
        return shifted(expression, expression: text, estimate: value.value)
    }

    private func squared(_ input: RealTerm, equals right: RealTerm, absoluteValue: Bool) -> RealSolutions {
        let power = RealTerm.number(MathNumber(.two))
        let left = absoluteValue ? .binary(.power, input, power) : input
        let difference = RealTerm.binary(.subtract, left, .binary(.power, right, power))
        guard let form = RationalForm.extract(difference)?.reduced() else { return .undetermined }
        let candidates = form.solutions()
        if candidates == .none { return .none }
        guard case .finite(let roots) = candidates else { return .undetermined }
        var accepted = [RealRoot]()
        for x in roots {
            guard let value = x.fraction,
                let result = try? right.evaluate(x: MathNumber(value), parameters: [:]),
                let exact = result.exact
            else { return .undetermined }
            // Squaring can introduce a negative right-hand side.
            if exact.numerator >= 0 { accepted.append(x) }
        }
        return accepted.isEmpty ? .none : .finite(accepted)
    }

    private mutating func isolate(_ term: RealTerm, at value: ExactFraction) -> RealSolutions {
        guard budget > 0 else { return .undetermined }
        budget -= 1
        if let piecewise = PiecewiseAnalysis(term) { return piecewise.solve(value) }
        let equation = RealTerm.binary(.subtract, term, .number(MathNumber(value)))
        if let known = RationalForm.extract(equation)?.reduced().solutions(), known != .undetermined {
            return known
        }
        switch term {
        case .negative(let input): return isolate(input, at: value.negative)
        case .function(let function, let argument):
            return invert(function, argument: argument, value: value)
        case .binary(.root, .number(let order), let input):
            guard let n = order.exact, n.denominator == 1, (1...63).contains(n.numerator) else {
                return .undetermined
            }
            if n.numerator.isMultiple(of: 2) && value.numerator < 0 { return .none }
            guard let y = value.raised(to: n.numerator) else { return .undetermined }
            return isolate(input, at: y)
        case .binary(.logarithm, .number(let base), let input):
            return logarithm(base.euler ? nil : base, argument: input, value: value)
        case .binary(.power, .number(let base), let exponent) where base.value > 0 && base.value != 1:
            return exponential(base.euler ? nil : base, argument: exponent, value: value)
        case .binary(.power, let input, .number(let exponent)):
            guard let n = exponent.exact, n.denominator == 1, (1...63).contains(n.numerator) else {
                return .undetermined
            }
            if n.numerator.isMultiple(of: 2) && value.numerator < 0 { return .none }
            guard let y = value.root(n.numerator) else { return .undetermined }
            return n.numerator.isMultiple(of: 2) ? absolute(input, value: y) : isolate(input, at: y)
        case .binary(let op, let left, let right):
            let onLeft = right.number == nil
            guard let number = (onLeft ? left : right).number?.exact else { return .undetermined }
            let input = onLeft ? right : left
            let target: ExactFraction?
            switch op {
            case .add: target = value.adding(number.negative)
            case .subtract: target = onLeft ? number.adding(value.negative) : value.adding(number)
            case .multiply:
                if number == .zero { return value == .zero ? .undetermined : .none }
                target = value.divided(by: number)
            case .divide:
                if number == .zero { return onLeft && value == .zero ? .undetermined : .none }
                if onLeft && value == .zero { return .none }
                target = onLeft ? number.divided(by: value) : value.multiplied(by: number)
            default: return .undetermined
            }
            guard let target else { return .undetermined }
            return isolate(input, at: target)
        default: return .undetermined
        }
    }

    private mutating func absolute(_ input: RealTerm, value: ExactFraction) -> RealSolutions {
        if value.numerator < 0 { return .none }
        if value == .zero { return isolate(input, at: .zero) }
        let left = isolate(input, at: value), right = isolate(input, at: value.negative)
        if left == .none { return right }
        if right == .none { return left }
        if case .finite(let a) = left, case .finite(let b) = right {
            return .finite((a + b).sorted { $0.value < $1.value })
        }
        return .undetermined
    }

    private mutating func invert(_ op: RealFunction, argument input: RealTerm, value: ExactFraction)
        -> RealSolutions
    {
        switch op {
        case .abs: return absolute(input, value: value)
        case .sqrt:
            if value.numerator < 0 { return .none }
            guard let squared = value.multiplied(by: value) else { return .undetermined }
            return isolate(input, at: squared)
        case .cbrt:
            guard let cubed = value.raised(to: 3) else { return .undetermined }
            return isolate(input, at: cubed)
        case .exp: return exponential(nil, argument: input, value: value)
        case .ln: return logarithm(nil, argument: input, value: value)
        case .log: return logarithm(MathNumber(ExactFraction(10)!), argument: input, value: value)
        case .log2: return logarithm(MathNumber(.two), argument: input, value: value)
        case .sin, .cos, .tan, .cot, .sec, .csc:
            return periodic(op, argument: input, value: value)
        case .acos, .cosh:
            if op == .acos && value == .zero { return isolate(input, at: .one) }
            if op == .cosh {
                if value.numerator < value.denominator { return .none }
                if value == .one { return isolate(input, at: .zero) }
            }
            return .undetermined
        case .asin, .atan, .sinh, .tanh:
            if op == .tanh && abs(value.numerator) >= value.denominator { return .none }
            return value == .zero ? isolate(input, at: .zero) : .undetermined
        case .floor, .ceil: return value.denominator == 1 ? .undetermined : .none
        }
    }

    private mutating func logarithm(_ base: MathNumber?, argument: RealTerm, value: ExactFraction) -> RealSolutions
    {
        if let base, base.value == 1 && base.exact != .one { return .undetermined }
        if let base, base.value <= 0 || base.value == 1 { return .none }
        if value == .zero { return isolate(argument, at: .one) }
        if let fraction = base?.exact, value.denominator == 1, let target = fraction.raised(to: value.numerator) {
            return isolate(argument, at: target)
        }
        guard base == nil || base?.exact != nil else { return .undetermined }
        let estimate = pow(base?.value ?? exp(1), value.value)
        guard estimate.isFinite && estimate > 0 else { return .undetermined }
        let text = base?.exact.map { "(\($0))^(\(value))" } ?? "exp(\(value))"
        return shifted(argument, expression: text, estimate: estimate)
    }

    private mutating func exponential(_ base: MathNumber?, argument: RealTerm, value: ExactFraction)
        -> RealSolutions
    {
        if value.numerator <= 0 { return .none }
        if value == .one { return isolate(argument, at: .zero) }
        if let base, let result = try? RealOperator.logarithm.apply(base, MathNumber(value)),
            let exponent = result.exact
        {
            return isolate(argument, at: exponent)
        }
        guard base == nil || base?.exact != nil else { return .undetermined }
        let estimate = log(value.value) / log(base?.value ?? exp(1))
        let text = base?.exact.map { "log(\($0), \(value))" } ?? "ln(\(value))"
        return shifted(argument, expression: text, estimate: estimate)
    }

    private func affine(_ argument: RealTerm) -> Polynomial? {
        guard let form = RationalForm.extract(argument)?.reduced(), form.exclusions?.isEmpty == true,
            form.bottom == .one && form.top.degree == 1
        else { return nil }
        return form.top
    }

    private func shifted(_ argument: RealTerm, expression: String, estimate: Double) -> RealSolutions {
        guard let p = affine(argument) else { return .undetermined }
        let x = (estimate - p[0].value) / p[1].value
        guard x.isFinite, abs(estimate - p[0].value) > max(estimate.ulp, p[0].value.ulp) * 8 else {
            return .undetermined
        }
        let source = p == .x ? expression : "(\(expression) − (\(p[0]))) / (\(p[1]))"
        return .finite([RealRoot(expression: source, value: x)])
    }

    private func periodic(_ op: RealFunction, argument: RealTerm, value: ExactFraction) -> RealSolutions {
        var operation = op
        var target = value
        if op == .sec || op == .csc {
            guard let inverse = ExactFraction.one.divided(by: target) else { return .none }
            operation = op == .sec ? .cos : .sin
            target = inverse
        }
        if [.sin, .cos].contains(operation) && abs(target.numerator) > target.denominator { return .none }
        guard let p = affine(argument) else { return .undetermined }
        let offsets: [String]
        switch operation {
        case .sin:
            if target == .zero {
                offsets = ["kπ"]
            } else if target.magnitude == .one {
                offsets = [target == .one ? "π/2 + 2kπ" : "−π/2 + 2kπ"]
            } else {
                offsets = ["asin(\(target)) + 2kπ", "π − asin(\(target)) + 2kπ"]
            }
        case .cos:
            if target == .zero {
                offsets = ["π/2 + kπ"]
            } else if target.magnitude == .one {
                offsets = [target == .one ? "2kπ" : "π + 2kπ"]
            } else {
                offsets = ["±acos(\(target)) + 2kπ"]
            }
        case .tan: offsets = [target == .zero ? "kπ" : "atan(\(target)) + kπ"]
        case .cot: offsets = [target == .zero ? "π/2 + kπ" : "π/2 − atan(\(target)) + kπ"]
        default: return .undetermined
        }
        return .periodic(offsets.map { p == .x ? $0 : "(\($0) − (\(p[0]))) / (\(p[1]))" })
    }
}
