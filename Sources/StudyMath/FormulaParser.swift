import Foundation

/// Strict subset: malformed and unimplemented syntax are never silently dropped.
/// Limit the raw byte count before constructing a random-access character table.
struct FormulaParser {
    private let source: String
    private let input: [Character]
    private var cursor = 0
    private var depth = 0
    private var remainingAtoms = 2048

    init(_ source: String) throws {
        guard source.utf8.count <= 16_384 else {
            throw MathDiagnostic(line: 1, column: 1, message: "公式超过 16 KiB，请拆分", source: source)
        }
        self.source = source
        input = Array(source)
    }

    mutating func parse() throws -> MathNode {
        try sequence(until: .end)
    }

    private var current: Character? { cursor < input.count ? input[cursor] : nil }

    private func error(_ message: String, at offset: Int? = nil) -> MathDiagnostic {
        var line = 1, column = 1
        for ch in input.prefix(offset ?? cursor) {
            if ch.isNewline { line += 1; column = 1 } else { column += 1 }
        }
        return MathDiagnostic(line: line, column: column, message: message, source: source)
    }

    private mutating func skipSpace() {
        while current?.isWhitespace == true { cursor += 1 }
    }

    private mutating func take(_ value: Character) -> Bool {
        guard current == value else { return false }
        cursor += 1
        return true
    }

    private enum Stop {
        case end, closing(Character), pair(Character), right, grid
    }

    private func reached(_ stop: Stop) -> Bool {
        guard let current else { return true }
        switch stop {
        case .end: return false
        case .closing(let ch): return current == ch
        case .pair: return current == ")" || current == "]"
        case .right: return hasCommand("right")
        case .grid: return current == "&" || hasCommand("\\") || hasCommand("end")
        }
    }

    private mutating func sequence(until stop: Stop) throws -> MathNode {
        skipSpace()
        var nodes: [MathNode] = []
        var commas = [Int]()
        while !reached(stop) {
            // Count only literal separators at this level. Commas in f(a,b),
            // a grouped subexpression or \text{…} cannot validate a mismatched pair.
            if case .pair = stop, current == "," { commas.append(nodes.count) }
            let base = try atom()
            skipSpace()
            var lower: MathNode?, upper: MathNode?
            while current == "^" || current == "_" {
                let isUpper = current == "^"
                if (isUpper ? upper : lower) != nil { throw error(isUpper ? "上标重复" : "下标重复") }
                cursor += 1
                skipSpace()
                guard !reached(stop) else { throw error("缺少上下标内容") }
                let script = try atom()
                if isUpper { upper = script } else { lower = script }
                skipSpace()
            }
            if lower != nil || upper != nil {
                nodes.append(.scripts(base: base, lower: lower, upper: upper))
            } else {
                nodes.append(base)
            }
        }
        guard let first = nodes.first else { throw error("缺少公式内容") }
        let value = nodes.count == 1 ? first : .row(nodes)
        if case .pair(let opening) = stop {
            let expected: Character = opening == "(" ? ")" : "]"
            guard let closing = current else { throw error("缺少 \(expected)") }
            if closing != expected {
                func hasEndpoint(_ part: ArraySlice<MathNode>) -> Bool {
                    part.contains { node in
                        if case .space = node { return false }
                        return ![.binary, .relation, .punctuation].contains(node.kind)
                    }
                }
                guard commas.count == 1, let i = commas.first, nodes[i] == .symbol(",", .punctuation),
                    hasEndpoint(nodes[..<i]), hasEndpoint(nodes[(i + 1)...])
                else { throw error("未配对的 \(closing)，半开区间需要用逗号分隔两个端点") }
            }
            cursor += 1
            return .delimiters(String(opening), value, String(closing))
        }
        return value
    }

    private mutating func atom() throws -> MathNode {
        guard depth < 40 else { throw error("嵌套超过 40 层，请拆分公式") }
        guard remainingAtoms > 0 else { throw error("公式超过 2048 个元素，请拆分") }
        depth += 1
        remainingAtoms -= 1
        defer { depth -= 1 }
        skipSpace()
        guard let ch = current else { throw error("缺少公式内容") }
        let start = cursor
        cursor += 1
        switch ch {
        case "{": return try enclosed(until: "}")
        case "(", "[": return try sequence(until: .pair(ch))
        case "}", ")", "]": throw error("未配对的 \(ch)", at: start)
        case "^", "_": throw error("上下标缺少主体", at: start)
        case "&": throw error("对齐环境外的 & 需要写成 \\&", at: start)
        case "#", "%", "$", "~": throw error("不支持的特殊符号 \(ch)", at: start)
        case "\\": return try command(at: start)
        case "-": return .symbol("−", .binary)
        case "*": return .symbol("∗", .binary)
        case "+", "−", "±", "∓", "⋅", "×", "·", "÷": return .symbol(String(ch), .binary)
        case "=", ">", "<", "≠", "≥", "≤", "≈", "→", "↔", "∈", "∉": return .symbol(String(ch), .relation)
        case ",", ";", ":": return .symbol(String(ch), .punctuation)
        case "∑", "∏", "∐": return .symbol(String(ch), .large)
        case "∫", "∬", "∭", "∮": return .symbol(String(ch), .integral)
        default:
            guard !ch.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw error("公式含控制字符", at: start)
            }
            let variable = (ch.isASCII && ch.isLetter) || ("α"..."ω").contains(ch)
            return .symbol(String(ch), variable ? .variable : .normal)
        }
    }

    private mutating func enclosed(until closing: Character) throws -> MathNode {
        let value = try sequence(until: .closing(closing))
        guard take(closing) else { throw error("缺少 \(closing)") }
        return value
    }

    private mutating func group() throws -> MathNode {
        skipSpace()
        guard take("{") else { throw error("需要用 {…} 包住参数") }
        return try enclosed(until: "}")
    }

    private func hasCommand(_ name: String) -> Bool {
        guard current == "\\" else { return false }
        var i = cursor + 1
        for ch in name {
            guard i < input.count, input[i] == ch else { return false }
            i += 1
        }
        return name == "\\" || i == input.count || !input[i].isASCII || !input[i].isLetter
    }

    private mutating func commandName() throws -> String {
        guard let ch = current else { throw error("反斜杠后缺少命令") }
        let start = cursor
        cursor += 1
        if ch.isASCII && ch.isLetter {
            while let next = current, next.isLetter && next.isASCII { cursor += 1 }
        }
        return String(input[start..<cursor])
    }

    private mutating func command(at start: Int) throws -> MathNode {
        let name = try commandName()
        if let symbol = MathSymbols.named[name] { return symbol }
        if name == "bar" { return .accent(.overline, try group()) }
        if let accent = Accent(rawValue: name) { return .accent(accent, try group()) }
        switch name {
        case "frac": return .fraction(try group(), try group())
        case "sqrt":
            skipSpace()
            let index = try take("[") ? enclosed(until: "]") : nil
            return .root(index: index, radicand: try group())
        case "left":
            let left = try delimiter()
            let body = try sequence(until: .right)
            guard hasCommand("right") else { throw error("缺少 \\right") }
            cursor += 6
            return .delimiters(left, body, try delimiter())
        case "right": throw error("缺少配对的 \\left", at: start)
        case "begin": return try grid()
        case "text", "mathrm", "operatorname":
            return .symbol(try literal(), name == "operatorname" ? .function : .normal)
        case "mathbb":
            let letter = try literal()
            guard let glyph = MathSymbols.blackboard[letter] else { throw error("不支持的黑板粗体字符", at: start) }
            return .symbol(glyph, .normal)
        default: throw error("未知命令 \\" + name, at: start)
        }
    }

    private mutating func delimiter() throws -> String {
        skipSpace()
        guard let ch = current else { throw error("缺少定界符") }
        let start = cursor
        cursor += 1
        let name = (ch == "\\") ? "\\" + (try commandName()) : String(ch)
        guard let value = MathSymbols.fences[name] else { throw error("未知定界符 " + name, at: start) }
        return value
    }

    /// Arguments such as environment names are deliberately not macro-expanded.
    private mutating func literal() throws -> String {
        skipSpace()
        guard take("{") else { throw error("需要用 {…} 包住文字") }
        var text = ""
        while let ch = current {
            if take("}") {
                guard !text.isEmpty else { throw error("缺少文字") }
                return text
            }
            if take("\\") {
                guard let escaped = current, "{}$#_%&\\".contains(escaped) else {
                    throw error("文字内不支持嵌套命令", at: cursor - 1)
                }
                text.append(escaped)
            } else {
                guard ch != "{", !ch.isNewline,
                    !ch.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                else {
                    throw error("文字参数不能包含分组、控制字符或换行")
                }
                text.append(ch)
            }
            cursor += 1
        }
        throw error("缺少 }")
    }

    private mutating func grid() throws -> MathNode {
        let start = cursor
        let name = try literal()
        let kind: MathGridKind
        switch name {
        case "cases": kind = .cases
        case "aligned": kind = .aligned
        default:
            guard MathSymbols.matrixFences[name] != nil else {
                throw error("不支持的环境 " + name, at: start)
            }
            kind = .matrix
        }
        var rows: [[MathNode]] = []
        skipSpace()
        while !hasCommand("end") {
            guard current != nil else { throw error("缺少 \\end{\(name)}") }
            guard rows.count < 64 else { throw error("\(name) 超过 64 行") }
            var row: [MathNode] = []
            repeat {
                guard row.count < 32 else { throw error("\(name) 超过 32 列") }
                if kind == .aligned, !rows.isEmpty, row.isEmpty, current == "&" {
                    // A continuation such as “&=4” still uses the same alignment axis.
                    row.append(.space(0))
                } else {
                    row.append(try sequence(until: .grid))
                }
            } while take("&")
            if kind == .cases, row.count != 2 { throw error("cases 每行需要一个表达式和一个条件，用 & 分隔") }
            if kind == .aligned, !row.count.isMultiple(of: 2) { throw error("aligned 每组左右两侧需要用 & 分隔") }
            if let first = rows.first, row.count != first.count { throw error("\(name) 各行列数不同") }
            rows.append(row)
            if hasCommand("\\") { cursor += 2; skipSpace() }
        }
        guard !rows.isEmpty else { throw error("\(name) 为空") }
        cursor += 4
        guard try literal() == name else { throw error("环境名称不一致，应为 \(name)") }
        let grid = MathNode.grid(kind, rows)
        guard let (left, right) = MathSymbols.matrixFences[name] else { return grid }
        return left.isEmpty ? grid : .delimiters(left, grid, right)
    }
}
