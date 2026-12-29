import Foundation

/// A short, bounded recursive-descent parser. Exponentiation is right-associative
/// and binds more tightly than the leading minus in -x^2. No code evaluation.
struct RealParser {
    private enum Token: Equatable {
        case number(MathNumber), name(String), symbol(Character), relation(Relation), end
    }

    private var tokens = [(Token, Int)]()
    private let complex: Bool
    private var index = 0
    private var depth = 0
    private var operations = 0
    private(set) var parameters = Set<String>()
    private(set) var usesX = false
    private var token: Token { tokens[index].0 }
    private var column: Int { tokens[index].1 }
    private static let allowed = Set("abcdhkmnpqrstuvx")

    init(_ text: String, complex: Bool = false) throws {
        self.complex = complex
        guard text.utf8.count <= 16_384 else { throw RealFailure.syntax(1, "单个表达式超过 16 KiB") }
        try lex(Array(text))
    }

    private mutating func lex(_ input: [Character]) throws {
        var i = 0
        func digit(_ j: Int) -> Bool { j < input.count && input[j].isASCII && input[j].isNumber }
        while i < input.count {
            let start = i, ch = input[i]
            i += 1
            if ch.isWhitespace { continue }
            guard tokens.count < 1024 else { throw RealFailure.syntax(i, "表达式太长，请拆分") }
            if ch.isASCII && ch.isNumber || ch == "." {
                while digit(i) { i += 1 }
                if ch != ".", i < input.count, input[i] == "." {
                    i += 1
                    while digit(i) { i += 1 }
                }
                let nonzero = input[start..<i].contains { $0 != "0" && $0 != "." }
                if i < input.count && (input[i] == "E" || input[i] == "e") {
                    var j = i + 1
                    if j < input.count && (input[j] == "+" || input[j] == "-") { j += 1 }
                    if digit(j) {
                        i = j
                        while digit(i) { i += 1 }
                    }
                }
                guard i - start <= 256 else { throw RealFailure.precision("数字位数过多，请使用科学计数法") }
                let literal = String(input[start..<i])
                guard let value = Double(literal) else { throw RealFailure.syntax(start + 1, "数字格式不正确") }
                guard value.isFinite && (value != 0 || !nonzero) else {
                    throw RealFailure.precision("数值超出计算范围")
                }
                let number: MathNumber
                if let exact = ExactFraction.decimal(literal) {
                    number = MathNumber(exact)
                } else {
                    number = MathNumber(approximation: value)
                }
                tokens.append((.number(number), start + 1))
            } else if ch.isASCII && ch.isLetter {
                while i < input.count && input[i].isASCII && input[i].isLetter { i += 1 }
                let name = String(input[start..<i])
                if name == "log", i < input.count, input[i] == "2", !digit(i + 1) {
                    tokens.append((.name("log2"), start + 1))
                    i += 1
                } else if name.count == 2, name.allSatisfy(Self.allowed.contains) {
                    for (offset, letter) in name.enumerated() {
                        tokens.append((.name(String(letter)), start + 1 + offset))
                    }
                } else {
                    tokens.append((.name(name), start + 1))
                }
            } else if "<>!=".contains(ch) {
                var op = String(ch)
                if i < input.count && input[i] == "=" { i += 1; op += "=" }
                if op == "==" { op = "=" }
                guard let relation = Relation(rawValue: op) else { throw RealFailure.syntax(i, "未知比较符") }
                tokens.append((.relation(relation), start + 1))
            } else {
                let next: Token
                switch ch {
                case "π": next = .name("pi")
                case "−", "–": next = .symbol("-")
                case "×", "·", "⋅", "∗": next = .symbol("*")
                case "÷": next = .symbol("/")
                case "≤": next = .relation(.lessEqual)
                case "≥": next = .relation(.greaterEqual)
                case "≠": next = .relation(.unequal)
                case "+", "-", "*", "/", "^", "(", ")", ",": next = .symbol(ch)
                default: throw RealFailure.syntax(i, "无法识别的符号 “\(ch)”")
                }
                tokens.append((next, i))
            }
        }
        tokens.append((.end, input.count + 1))
    }

    mutating func parse() throws -> RealTerm {
        if token == .name("y"), tokens[index + 1].0 == .relation(.equal) {
            index += 2
        } else if tokens.prefix(5).map(\.0) == [
            .name("f"), .symbol("("), .name("x"), .symbol(")"), .relation(.equal),
        ] {
            index += 5
        }
        let result = try sum()
        guard token == .end else { throw RealFailure.syntax(column, "请检查运算符、括号或小数点") }
        return result
    }

    private mutating func take(_ ch: Character) -> Bool {
        guard token == .symbol(ch) else { return false }
        index += 1
        return true
    }

    private mutating func require(_ ch: Character) throws {
        guard take(ch) else { throw RealFailure.syntax(column, "缺少 \(ch)") }
    }

    private mutating func countOperation() throws {
        operations += 1
        guard operations <= 160 else { throw RealFailure.syntax(column, "运算过多，请将表达式分开") }
    }

    private mutating func sum() throws -> RealTerm {
        var result = try product()
        while token == .symbol("+") || token == .symbol("-") {
            let op: RealOperator = token == .symbol("+") ? .add : .subtract
            index += 1
            try countOperation()
            result = .binary(op, result, try product())
        }
        return result
    }

    private mutating func product() throws -> RealTerm {
        var result = try unary()
        while true {
            let op: RealOperator
            if take("*") {
                op = .multiply
            } else if take("/") {
                op = .divide
            } else if token == .symbol("(") {
                op = .multiply
            } else if case .name = token {
                op = .multiply
            } else {
                return result
            }
            try countOperation()
            result = .binary(op, result, try unary())
        }
    }

    private mutating func unary() throws -> RealTerm {
        guard depth < 36 else { throw RealFailure.syntax(column, "嵌套超过 36 层") }
        depth += 1
        defer { depth -= 1 }
        if take("-") { try countOperation(); return .negative(try unary()) }
        if take("+") { return try unary() }
        let base = try atom()
        if take("^") {
            try countOperation()
            return .binary(.power, base, try unary())
        }
        return base
    }

    private mutating func atom() throws -> RealTerm {
        if take("(") {
            let body = try sum()
            try require(")")
            return body
        }
        let start = column
        switch token {
        case .number(let number):
            index += 1
            return .number(number)
        case .name(let name):
            index += 1
            if complex {
                if name == "i" { return .parameter("i") }
                if name == "z" { usesX = true; return .x }
                if name == "x" { throw ExactComplex.unsupported }
            }
            switch name {
            case "x": usesX = true; return .x
            case "pi": return .number(MathNumber(piFactor: .one))
            case "e": return .number(.e)
            case "if", "cases":
                try countOperation()
                return try piecewise(simple: name == "if")
            default:
                if name.count == 1, let first = name.first, Self.allowed.contains(first) {
                    parameters.insert(name)
                    return .parameter(name)
                }
                let function = RealFunction.named(name)
                guard function != nil || ["root", "min", "max"].contains(name) else {
                    throw RealFailure.syntax(start, "未知函数或参数 “\(name)”")
                }
                try countOperation()
                try require("(")
                let first = try sum()
                if take(",") {
                    let op: RealOperator
                    switch name {
                    case "log": op = .logarithm
                    case "root": op = .root
                    case "min": op = .minimum
                    case "max": op = .maximum
                    default: throw RealFailure.syntax(start, "\(name) 只接受一个参数")
                    }
                    let second = try sum()
                    try require(")")
                    return .binary(op, first, second)
                }
                guard let function else {
                    throw RealFailure.syntax(start, "\(name) 需要两个参数")
                }
                try require(")")
                return .function(function, first)
            }
        default: throw RealFailure.syntax(start, "需要数字、变量或函数")
        }
    }

    private mutating func piecewise(simple: Bool) throws -> RealTerm {
        try require("(")
        var branches = [RealBranch]()
        var other: RealTerm?
        repeat {
            if !branches.isEmpty && (simple || token == .name("else")) {
                if !simple { index += 1; try require(",") }
                other = try sum()
                break
            }
            guard branches.count < 16 else { throw RealFailure.syntax(column, "分段函数最多 16 个分支") }
            var left = try sum()
            var conditions = [RealCondition]()
            while case .relation(let relation) = token {
                index += 1
                try countOperation()
                let right = try sum()
                conditions.append(RealCondition(left: left, relation: relation, right: right))
                left = right
            }
            guard !conditions.isEmpty else { throw RealFailure.syntax(column, "分支需要比较条件，例如 x<0") }
            try require(",")
            branches.append(RealBranch(conditions: conditions, value: try sum()))
        } while take(",")
        if simple && other == nil { throw RealFailure.syntax(column, "if 缺少条件不成立时的结果") }
        try require(")")
        return .cases(branches, otherwise: other)
    }
}
