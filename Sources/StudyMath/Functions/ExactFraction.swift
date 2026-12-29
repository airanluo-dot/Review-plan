import Foundation

/// Small exact rationals for school algebra. Overflow has a distinct path:
/// it can discard the *claim of exactness*, never wrap and return a false answer.
public struct ExactFraction: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let numerator: Int64
    public let denominator: Int64

    public init?(_ a: Int64, _ b: Int64 = 1) {
        guard a != .min, b != .min, b != 0 else { return nil }
        let g = Self.gcd(a, b)
        numerator = b < 0 ? -(a / g) : a / g
        denominator = abs(b) / g
    }

    static let zero = ExactFraction(0)!
    static let one = ExactFraction(1)!
    static let two = ExactFraction(2)!
    public var value: Double { Double(numerator) / Double(denominator) }
    public var description: String { denominator == 1 ? "\(numerator)" : "\(numerator)/\(denominator)" }
    var negative: Self { Self(-numerator, denominator)! }
    var magnitude: Self { numerator < 0 ? negative : self }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var m = abs(a), n = abs(b)
        while n > 0 { (m, n) = (n, m % n) }
        return m
    }

    private static func product(_ a: Int64, _ b: Int64) -> Int64? {
        let (n, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow || n == .min ? nil : n
    }

    /// A literal is read from decimal digits, not from a rounded binary Double.
    static func decimal(_ text: String) -> Self? {
        let parts = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "e" || $0 == "E" })
        guard (1...2).contains(parts.count), let exponent = parts.count == 2 ? Int(parts[1]) : 0,
            (-512...512).contains(exponent)
        else { return nil }
        let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard mantissa.count <= 2 else { return nil }
        var digits = mantissa.joined()
        var shift = exponent - (mantissa.count == 2 ? mantissa[1].count : 0)
        while shift < 0, digits.last == "0", digits.count > 1 {
            digits.removeLast()
            shift += 1
        }
        guard var n = Int64(digits), n != .min else { return nil }
        if n == 0 { return .zero }
        guard abs(shift) <= 18 else { return nil }
        var scale: Int64 = 1
        for _ in 0..<abs(shift) { scale *= 10 }
        if shift < 0 { return Self(n, scale) }
        guard let scaled = product(n, scale) else { return nil }
        n = scaled
        return Self(n)
    }

    func adding(_ other: Self) -> Self? {
        let g = Self.gcd(denominator, other.denominator)
        let a = other.denominator / g, b = denominator / g
        guard let left = Self.product(numerator, a), let right = Self.product(other.numerator, b),
            let d = Self.product(denominator, a)
        else { return nil }
        let (sum, overflow) = left.addingReportingOverflow(right)
        guard !overflow else { return nil }
        return Self(sum, d)
    }

    func multiplied(by other: Self) -> Self? {
        let g = Self.gcd(numerator, other.denominator), h = Self.gcd(other.numerator, denominator)
        guard let n = Self.product(numerator / g, other.numerator / h),
            let d = Self.product(denominator / h, other.denominator / g)
        else { return nil }
        return Self(n, d)
    }

    func divided(by other: Self) -> Self? {
        Self(other.denominator, other.numerator).flatMap { multiplied(by: $0) }
    }

    func raised(to exponent: Int64) -> Self? {
        guard exponent != .min, !(numerator == 0 && exponent <= 0) else { return nil }
        var answer = Self.one, base = self, power = abs(exponent)
        if exponent < 0, let reciprocal = Self(denominator, numerator) { base = reciprocal }
        while power > 0 {
            if !power.isMultiple(of: 2) {
                guard let product = answer.multiplied(by: base) else { return nil }
                answer = product
            }
            power /= 2
            if power > 0 {
                guard let square = base.multiplied(by: base) else { return nil }
                base = square
            }
        }
        return answer
    }

    func root(_ n: Int64) -> Self? {
        guard (1...63).contains(n), numerator >= 0 || !n.isMultiple(of: 2) else { return nil }
        if n == 1 { return self }
        func integerRoot(_ target: Int64) -> Int64? {
            if target <= 1 { return target }
            var lo: Int64 = 1, hi = target
            while lo <= hi {
                let mid = lo + (hi - lo) / 2
                guard let power = Self(mid)?.raised(to: n)?.numerator, power <= target else {
                    hi = mid - 1
                    continue
                }
                if power == target { return mid }
                lo = mid + 1
            }
            return nil
        }
        guard let a = integerRoot(abs(numerator)), let b = integerRoot(denominator) else { return nil }
        return Self(numerator < 0 ? -a : a, b)
    }
}

extension ExactFraction: Comparable {
    /// Compare the full products. Distinct rational endpoints must not merge
    /// simply because they round to the same display coordinate.
    public static func < (lhs: Self, rhs: Self) -> Bool {
        let x = lhs.numerator.multipliedFullWidth(by: rhs.denominator)
        let y = rhs.numerator.multipliedFullWidth(by: lhs.denominator)
        return x.high != y.high ? x.high < y.high : x.low < y.low
    }
}

public struct MathNumber: Equatable, Sendable {
    public let value: Double
    public let exact: ExactFraction?
    let piFactor: ExactFraction?
    private(set) var euler = false
    /// A signed square represents ±√|n|. It never holds a negative radicand.
    private(set) var signedSquare: ExactFraction?

    static func squareRoot(_ radicand: ExactFraction, negative: Bool = false) -> Self? {
        guard radicand >= .zero else { return nil }
        if let value = radicand.root(2) { return Self(negative ? value.negative : value) }
        var number = Self(approximation: (negative ? -1 : 1) * sqrt(radicand.value))
        number.signedSquare = negative ? radicand.negative : radicand
        return number
    }

    var square: ExactFraction? {
        if let signedSquare { return signedSquare.magnitude }
        if let exact { return exact.multiplied(by: exact) }
        return nil
    }

    static let e: Self = {
        var n = Self(approximation: exp(1.0))
        n.euler = true
        return n
    }()

    init(_ exact: ExactFraction) {
        self.exact = exact
        value = exact.value
        piFactor = nil
    }

    init(approximation: Double) {
        value = approximation
        exact = nil
        piFactor = nil
    }

    init(piFactor: ExactFraction) {
        value = piFactor.value * .pi
        self.piFactor = piFactor
        exact = piFactor == .zero ? .zero : nil
    }

    var negative: MathNumber {
        if let exact { return MathNumber(exact.negative) }
        if let piFactor { return MathNumber(piFactor: piFactor.negative) }
        if let signedSquare {
            var result = Self(approximation: -value)
            result.signedSquare = signedSquare.negative
            return result
        }
        return MathNumber(approximation: -value)
    }

    public func exactlyEquals(_ other: Self) -> Bool? {
        if let a = exact, let b = other.exact { return a == b }
        if let a = signedSquare, let b = other.signedSquare { return a == b }
        if let a = piFactor, let b = other.piFactor { return a == b }
        if euler && other.euler { return true }
        if exact != nil && other.isSymbolic || isSymbolic && other.exact != nil { return false }
        return nil
    }

    var isSymbolic: Bool {
        exact == nil && (euler || signedSquare != nil || piFactor != nil)
    }

    public var exactText: String? {
        if euler { return "e" }
        if let signedSquare { return Self.rootText(signedSquare) }
        if let exact { return exact.description }
        guard let piFactor else { return nil }
        let n = piFactor.numerator
        let prefix = n == 1 ? "" : (n == -1 ? "−" : "\(n)")
        return prefix + "π" + (piFactor.denominator == 1 ? "" : "/\(piFactor.denominator)")
    }

    private static func rootText(_ signed: ExactFraction) -> String {
        // Extract common small square factors only. A large remainder is
        // printed verbatim, never rounded into a claimed simplification.
        func extract(_ value: Int64) -> (factor: Int64, rest: Int64) {
            var rest = value, factor: Int64 = 1, k: Int64 = 2
            while k <= 128 && k * k <= rest {
                while rest.isMultiple(of: k * k) { rest /= k * k; factor *= k }
                k += 1
            }
            return (factor, rest)
        }
        let p = extract(abs(signed.numerator)), q = extract(signed.denominator)
        let outside = ExactFraction(p.factor, q.factor)!
        let inside = ExactFraction(p.rest, q.rest)!
        let prefix = signed < .zero ? "−" : ""
        let coefficient = outside == .one ? "" : outside.denominator == 1 ? "\(outside)" : "(\(outside))"
        return prefix + coefficient + "√(\(inside))"
    }

    /// Numeric formatting never changes the underlying sampled value.
    public static func format(_ value: Double, precision: Int = 12) -> String {
        guard value.isFinite else { return "无法确定" }
        if value == 0 { return "0" }
        return String(format: "%.*g", locale: Locale(identifier: "en_US_POSIX"), min(17, max(1, precision)), value)
    }

    public var display: String {
        if let exactText {
            if exact?.denominator == 1 { return "= " + exactText }
            return "= " + exactText + "  ≈ " + Self.format(value)
        }
        return "≈ " + Self.format(value)
    }
}
