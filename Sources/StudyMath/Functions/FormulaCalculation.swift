import Foundation

public enum FormulaCalculation: Equatable, Sendable {
    case expression(RealExpression)
    case equation(RealExpression, RealExpression)
    case matrix(ExactMatrix, determinant: Bool)
    case complex(ComplexCalculation)

    public init(_ latex: String) throws {
        let root = try MathSyntax.parse(latex).root
        if let (cells, determinant) = root.matrixCells {
            guard cells.count <= 8, (cells.first?.count ?? 0) <= 8 else {
                throw RealFailure.unsupported("矩阵计算最多 8 行 8 列，原式仍可排版")
            }
            var entries = [[ExactFraction]]()
            for row in cells {
                let numbers = try row.map { term -> ExactFraction in
                    let expression = try RealExpression(term.arithmeticSource())
                    guard let exact = try expression.evaluate().exact else {
                        throw RealFailure.unsupported("矩阵运算目前需要精确有理数")
                    }
                    return exact
                }
                entries.append(numbers)
            }
            self = .matrix(try ExactMatrix(entries), determinant: determinant)
            return
        }

        let calculation = try root.arithmeticSource()
        if ComplexCalculation.applies(to: calculation) {
            self = .complex(try ComplexCalculation.parse(calculation))
            return
        }

        // Split at the outer equality only. Comparison signs in a case or
        // matrix cannot turn the entire expression into an equation.
        if case .row(let nodes) = root {
            let equal = MathNode.symbol("=", .relation)
            if let split = nodes.firstIndex(of: equal) {
                guard split != nodes.startIndex, split + 1 < nodes.endIndex,
                    !nodes[(split + 1)...].contains(equal)
                else { throw RealFailure.unsupported("一次只计算一个完整等式") }
                let left = try MathNode.row(Array(nodes[..<split])).arithmeticSource()
                let right = try MathNode.row(Array(nodes[(split + 1)...])).arithmeticSource()
                let rhs = try RealExpression(right)
                if left == "y" || left == "f(x)" {
                    self = .expression(rhs)
                } else {
                    self = .equation(try RealExpression(left), rhs)
                }
                return
            }
        }
        self = .expression(try RealExpression(calculation))
    }
}

private extension MathNode {
    var matrixCells: ([[MathNode]], Bool)? {
        switch self {
        case .delimiters(let open, .grid(.matrix, let cells), let close)
        where ["(", "[", "{", "|"].contains(open) && [")", "]", "}", "|"].contains(close):
            return (cells, open == "|" && close == "|")
        case .grid(.matrix, let cells): return (cells, false)
        case .row(let nodes) where nodes.count == 2 && nodes.first == .symbol("det", .function):
            if let (cells, _) = nodes[1].matrixCells { return (cells, true) }
            return nil
        default: return nil
        }
    }

    func arithmeticSource() throws -> String {
        let unsupported = RealFailure.unsupported("原式可排版，可计算实数函数、等式、有理数矩阵及基本复数运算")
        switch self {
        case .symbol(let text, let kind):
            switch kind {
            case .variable, .function: return text
            case .binary where ["+", "−", "±", "∓", "∗", "×", "·", "÷", "⋅"].contains(text): return text
            case .normal where text.count == 1 && ((text.first?.isNumber == true) || text == "." || text == "/"):
                return text
            case .punctuation where text == ",": return ","
            case .relation where ["<", ">", "≤", "≥", "=", "≠"].contains(text): return text
            default: throw unsupported
            }
        case .space: return " "
        case .row(let items):
            var source = ""
            var i = 0
            while i < items.count {
                let element = items[i]
                if case .scripts(.symbol(let name, .function), let lower, let upper) = element {
                    guard i + 1 < items.count, case .delimiters("(", let argument, ")") = items[i + 1] else {
                        throw RealFailure.unsupported("请用圆括号标出函数参数")
                    }
                    let body = try argument.arithmeticSource()
                    let call: String
                    if let lower {
                        guard name == "log" else { throw unsupported }
                        call = "log(\(try lower.arithmeticSource()),\(body))"
                    } else {
                        call = "\(name)(\(body))"
                    }
                    source += try upper.map { "\(call)^(\(try $0.arithmeticSource()))" } ?? call
                    i += 2
                } else {
                    let fragment = try element.arithmeticSource()
                    if case .row = element { source += "(\(fragment))" } else { source += fragment }
                    i += 1
                }
            }
            return source
        case .fraction(let a, let b):
            return "((\(try a.arithmeticSource()))/(\(try b.arithmeticSource())))"
        case .root(let order, let argument):
            let value = try argument.arithmeticSource()
            if let order { return "root(\(try order.arithmeticSource()),\(value))" }
            return "sqrt(\(value))"
        case .delimiters(let open, let body, let close):
            let value = try body.arithmeticSource()
            if open == "|" && close == "|" { return "abs(\(value))" }
            if open == "⌊" && close == "⌋" { return "floor(\(value))" }
            if open == "⌈" && close == "⌉" { return "ceil(\(value))" }
            guard open == "(" && close == ")" else { throw unsupported }
            return "(\(value))"
        case .scripts(let base, nil, let upper?):
            let value = try base.arithmeticSource()
            let exponent = try upper.arithmeticSource()
            if case .row = base { return "(\(value))^(\(exponent))" }
            return "\(value)^(\(exponent))"
        case .grid(.cases, let rows):
            let terms = try rows.map { row in
                guard row.count == 2 else { throw unsupported }
                return try row[1].arithmeticSource() + "," + row[0].arithmeticSource()
            }
            return "cases(" + terms.joined(separator: ",") + ")"
        default: throw unsupported
        }
    }
}

/// Restrict automatic grades to complete, exact answers. A syntactically
/// unsupported but potentially correct answer is referred for self-review.
public enum MathGrading {
    public static func matches(_ answer: String, integers expected: [Int64]) -> Bool? {
        guard !expected.isEmpty, answer.utf8.count <= 4096 else { return nil }
        var source = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.hasPrefix("{") && source.hasSuffix("}") { source = String(source.dropFirst().dropLast()) }
        var values = [Int64]()
        var depth = 0, token = ""
        for ch in source + "," {
            if ch == "(" { depth += 1 }
            if ch == ")" { depth -= 1 }
            if depth < 0 { return nil }
            if depth == 0 && ",，;；、".contains(ch) {
                var text = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.hasPrefix("x=") { text = String(text.dropFirst(2)) }
                guard let calculation = try? RealExpression(text), let result = try? calculation.evaluate(),
                    let fraction = result.exact
                else { return nil }
                if fraction.denominator != 1 { return false }
                values.append(fraction.numerator)
                token = ""
            } else {
                token.append(ch)
            }
        }
        guard depth == 0 && token.isEmpty else { return nil }
        return values.sorted() == expected.sorted()
    }
}
