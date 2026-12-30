import Foundation

/// A closed real arithmetic grammar. Formula typesetting is deliberately richer
/// than evaluation. Unsupported notation must never be silently reinterpreted.
public enum RealFailure: LocalizedError, Equatable, Sendable {
    case syntax(Int, String)
    case domain(String)
    case precision(String)
    case missing(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .syntax(let column, let message): return "第 \(column) 列 · " + message
        case .domain(let reason): return "实数范围内无定义 · " + reason
        case .precision(let reason): return "精度不足，无法可靠确定 · " + reason
        case .missing(let name): return "需要指定参数 \(name)"
        case .unsupported(let reason): return "暂时无法计算 · " + reason
        }
    }
}

public struct RealExpression: Equatable, Sendable {
    public let source: String
    public let parameters: [String]
    public let usesX: Bool
    let root: RealTerm

    public init(_ source: String) throws {
        var parser = try RealParser(source)
        self.root = try parser.parse()
        self.source = source
        self.parameters = parser.parameters.sorted()
        self.usesX = parser.usesX
    }

    public func evaluate(at x: Double? = nil, parameters: [String: Double] = [:]) throws -> MathNumber {
        let supplied = try Self.argument(x)
        return try root.evaluate(x: supplied, parameters: values(parameters))
    }

    /// Evaluate an authored rational x without first rounding it to a Double.
    public func evaluate(atExact x: ExactFraction, parameters: [String: Double] = [:]) throws -> MathNumber {
        try root.evaluate(x: MathNumber(x), parameters: values(parameters))
    }

    /// Preserve symbolic multiples of pi and rational constants when a user
    /// types a point, as opposed to hovering at a floating-point coordinate.
    public func evaluate(atNumber x: MathNumber, parameters: [String: Double] = [:]) throws -> MathNumber {
        try root.evaluate(x: x, parameters: values(parameters))
    }

    public func bind(_ parameters: [String: Double] = [:]) throws -> BoundFunction {
        let constants = try values(parameters)
        let term = root.binding(constants)
        return BoundFunction(source: source, term: term)
    }

    private func values(_ supplied: [String: Double]) throws -> [String: MathNumber] {
        var result = [String: MathNumber]()
        for name in parameters {
            guard let number = try Self.argument(supplied[name]) else { throw RealFailure.missing(name) }
            // UI parameter fields and sliders expose short decimal values.
            // Do not promote an arbitrary cursor coordinate to an exact rational.
            if number.exact == nil, let decimal = ExactFraction.decimal(String(number.value)),
                decimal.denominator <= 1_000_000 && decimal.value == number.value
            {
                result[name] = MathNumber(decimal)
            } else {
                result[name] = number
            }
        }
        return result
    }

    private static func argument(_ value: Double?) throws -> MathNumber? {
        guard let value else { return nil }
        guard value.isFinite else { throw RealFailure.precision("输入必须是有限数") }
        if let integer = Int64(exactly: value), let exact = ExactFraction(integer) { return MathNumber(exact) }
        return MathNumber(approximation: value)
    }
}

enum Relation: String, Sendable {
    case less = "<", greater = ">", lessEqual = "<=", greaterEqual = ">=", equal = "=", unequal = "!="

    func holds(_ a: Double, _ b: Double) -> Bool {
        switch self {
        case .less: return a < b
        case .greater: return a > b
        case .lessEqual: return a <= b
        case .greaterEqual: return a >= b
        case .equal: return a == b
        case .unequal: return a != b
        }
    }

    func holds(_ a: MathNumber, _ b: MathNumber) throws -> Bool {
        if let x = a.exact, let y = b.exact { return holds(x == y ? 0 : (x < y ? -1 : 1), 0) }
        if let x = a.piFactor, let y = b.piFactor { return holds(x == y ? 0 : (x < y ? -1 : 1), 0) }
        if let x = a.signedSquare, let y = b.signedSquare { return holds(x == y ? 0 : (x < y ? -1 : 1), 0) }
        if a.euler && b.euler { return holds(1, 1) }
        if abs(a.value - b.value) <= 4 * max(a.value.ulp, b.value.ulp) {
            throw RealFailure.precision("分段条件的两边过于接近")
        }
        return holds(a.value, b.value)
    }
}

struct RealCondition: Equatable, Sendable {
    let left: RealTerm
    let relation: Relation
    let right: RealTerm
}

struct RealBranch: Equatable, Sendable {
    let conditions: [RealCondition]
    let value: RealTerm
}

indirect enum RealTerm: Equatable, Sendable {
    case number(MathNumber), x, parameter(String), invalid(RealFailure)
    case negative(RealTerm)
    case binary(RealOperator, RealTerm, RealTerm)
    case function(RealFunction, RealTerm)
    case cases([RealBranch], otherwise: RealTerm?)

    var number: MathNumber? {
        if case .number(let n) = self { return n }
        return nil
    }

    /// The parser preserves left-associative evaluation, so a flat sum or
    /// product can create a spine of 160 nodes even with a shallow syntactic
    /// nesting depth. Walk the spine explicitly rather than putting every
    /// MathNumber intermediate on a small cooperative-executor stack.
    func binarySpine() -> (base: RealTerm, operations: [(RealOperator, RealTerm)]) {
        var base = self
        var operations: [(RealOperator, RealTerm)] = []
        while case .binary(let op, let left, let right) = base {
            operations.append((op, right))
            base = left
        }
        return (base, operations)
    }

    func evaluate(x: MathNumber?, parameters: [String: MathNumber]) throws -> MathNumber {
        func value(_ term: RealTerm) throws -> MathNumber { try term.evaluate(x: x, parameters: parameters) }
        switch self {
        case .number(let n): return n
        case .invalid(let issue): throw issue
        case .x:
            guard let x else { throw RealFailure.missing("x") }
            return x
        case .parameter(let name):
            guard let number = parameters[name] else { throw RealFailure.missing(name) }
            return number
        case .negative(let term): return try value(term).negative
        case .binary:
            let spine = binarySpine()
            var result = try value(spine.base)
            for (op, right) in spine.operations.reversed() {
                result = try op.apply(result, value(right))
            }
            return result
        case .function(let function, let argument): return try function.apply(value(argument))
        case .cases(let branches, let other):
            for branch in branches {
                var match = true
                for condition in branch.conditions {
                    guard try condition.relation.holds(value(condition.left), value(condition.right)) else {
                        match = false
                        break
                    }
                }
                if match { return try value(branch.value) }
            }
            guard let other else { throw RealFailure.domain("没有满足条件的分支") }
            return try value(other)
        }
    }

    /// Invalid constants remain explicit failures. Inactive branches may
    /// contain one, but a float rounding error cannot revive it as a point.
    private static func folded(_ operation: () throws -> MathNumber) -> RealTerm {
        do { return .number(try operation()) } catch let failure as RealFailure { return .invalid(failure) } catch {
            return .invalid(.precision("无法计算常量"))
        }
    }

    func binding(_ values: [String: MathNumber]) -> RealTerm {
        switch self {
        case .number, .x, .invalid: return self
        case .parameter(let name): return values[name].map(RealTerm.number) ?? self
        case .negative(let term):
            let new = term.binding(values)
            if case .invalid = new { return new }
            if let number = new.number { return .number(number.negative) }
            return .negative(new)
        case .binary:
            let spine = binarySpine()
            var result = spine.base.binding(values)
            for (op, right) in spine.operations.reversed() {
                // Do not fold away an invalid constant or change the original
                // associativity/domain. Every right subtree stays independent.
                result = Self.bindBinary(op, result, right.binding(values))
            }
            return result
        case .function(let function, let term):
            let argument = term.binding(values)
            if case .invalid = argument { return argument }
            if let number = argument.number { return Self.folded { try function.apply(number) } }
            return .function(function, argument)
        case .cases(let branches, let other):
            return .cases(
                branches.map { branch in
                    let conditions = branch.conditions.map {
                        RealCondition(
                            left: $0.left.binding(values), relation: $0.relation, right: $0.right.binding(values))
                    }
                    return RealBranch(conditions: conditions, value: branch.value.binding(values))
                }, otherwise: other?.binding(values))
        }
    }

    private static func bindBinary(_ op: RealOperator, _ left: RealTerm, _ right: RealTerm) -> RealTerm {
        if case .invalid = left { return left }
        if case .invalid = right { return right }
        if let x = left.number, let y = right.number { return Self.folded { try op.apply(x, y) } }
        if op == .root, let index = left.number {
            guard let n = index.exact else { return .invalid(.precision("无法确定根指数是否为整数")) }
            guard n.denominator == 1 && n.numerator > 0 else { return .invalid(.domain("根指数必须是正整数")) }
            if n.numerator > 63 { return .invalid(.unsupported("根指数超过 63")) }
        }
        if op == .divide, left.number != nil, case .function(let f, let input) = right,
            f == .sin || f == .cos
        {
            // Keep the original pole set, even for a zero numerator.
            let reciprocal = RealTerm.function(f == .sin ? .csc : .sec, input)
            return .binary(.multiply, left, reciprocal)
        }
        return .binary(op, left, right)
    }
}

public struct BoundFunction: Equatable, Sendable {
    public let source: String
    let term: RealTerm

    public func evaluate(atNumber x: MathNumber) throws -> MathNumber {
        try term.evaluate(x: x, parameters: [:])
    }

    /// Fast, allocation-free sampling. Never replace an undefined sample by zero.
    public func sample(_ x: Double) -> Double? {
        guard x.isFinite else { return nil }
        let result = term.sample(x)
        return result.isFinite ? result : nil
    }
}

extension RealTerm {
    func sample(_ x: Double) -> Double {
        switch self {
        case .number(let number): return number.value
        case .x: return x
        case .parameter, .invalid: return .nan
        case .negative(let value): return -value.sample(x)
        case .binary(let op, let a, let b):
            let l = a.sample(x), r = b.sample(x)
            guard l.isFinite && r.isFinite else { return .nan }
            if op == .power, l < 0, let exponent = b.number, exponent.exact == nil { return .nan }
            return op.sample(l, r, exponent: op == .power ? b.number?.exact : nil)
        case .function(let function, let value):
            let a = value.sample(x)
            return a.isFinite ? function.sample(a) : .nan
        case .cases(let branches, let other):
            for branch in branches {
                var match = true
                for test in branch.conditions {
                    if let left = test.left.number, let right = test.right.number {
                        guard let valid = try? test.relation.holds(left, right) else { return .nan }
                        if !valid { match = false; break }
                        continue
                    }
                    let a = test.left.sample(x), b = test.right.sample(x)
                    guard a.isFinite && b.isFinite else { return .nan }
                    if !test.relation.holds(a, b) { match = false; break }
                }
                if match { return branch.value.sample(x) }
            }
            return other?.sample(x) ?? .nan
        }
    }
}
