import Foundation

/// Positions are one-based extended grapheme clusters in the supplied source.
public struct MathDiagnostic: Error, LocalizedError, Equatable, Sendable {
    public let line: Int
    public let column: Int
    public let message: String
    /// The complete expression, including delimiters when parsed from Markdown.
    public let source: String

    public var errorDescription: String? { "第 \(line) 行第 \(column) 列 · \(message)" }
}

/// Opaque syntax tree. Keep source verbatim for editing, search and copy.
public struct MathFormula: Equatable, Sendable {
    public let source: String
    let root: MathNode

    public var accessibilityLabel: String { "公式，" + root.speech }
}

public enum MathSyntax {
    /// A single LaTeX expression, without Markdown delimiters.
    public static func parse(_ latex: String) throws -> MathFormula {
        var parser = try FormulaParser(latex)
        return MathFormula(source: latex, root: try parser.parse())
    }

    /// Reuse the Markdown scanner so code samples, escaped currency and link
    /// destinations are never mistaken for a formula a user can import.
    public static func expressions(in markdown: String, limit: Int = 100) -> [String] {
        guard limit > 0 else { return [] }
        var scanner = MathScanner(markdown, cancellable: true)
        var result = [String]()
        while scanner.current != nil && result.count < limit {
            guard let span = scanner.advanceToken() else { continue }
            switch span.resolve(in: markdown) {
            case .formula, .plot: result.append(String(markdown[span.body]))
            case .text, .failure: break
            }
        }
        return result
    }

    public static func diagnostics(in markdown: String) -> [MathDiagnostic] {
        MathDocument.diagnostics(markdown)
    }
}

enum SymbolKind: Equatable, Sendable {
    case normal, variable, binary, relation, punctuation, function, large, integral
}

enum MathGridKind: Equatable, Sendable {
    case matrix, cases, aligned
}

enum Accent: String, Equatable, Sendable {
    case overline, underline, hat, vec, dot

    var description: String {
        switch self {
        case .overline: return "上划线"
        case .underline: return "下划线"
        case .hat: return "帽号"
        case .vec: return "向量"
        case .dot: return "上点"
        }
    }
}

indirect enum MathNode: Equatable, Sendable {
    case symbol(String, SymbolKind)
    case space(Double)
    case row([MathNode])
    case scripts(base: MathNode, lower: MathNode?, upper: MathNode?)
    case fraction(MathNode, MathNode)
    case root(index: MathNode?, radicand: MathNode)
    case delimiters(String, MathNode, String)
    case grid(MathGridKind, [[MathNode]])
    case accent(Accent, MathNode)

    var kind: SymbolKind {
        switch self {
        case .symbol(_, let kind): return kind
        case .scripts(let base, _, _): return base.kind
        default: return .normal
        }
    }

    var speech: String {
        switch self {
        case .symbol(let symbol, _): return Self.spokenSymbols[symbol] ?? symbol
        case .space: return ""
        case .row(let nodes):
            return nodes.map(\.speech).filter { !$0.isEmpty }.joined(separator: " ")
        case .scripts(let base, let lower, let upper):
            var text = base.speech
            let isLimit = [.large, .integral].contains(base.kind)
            if let lower { text += (isLimit ? "，下限 " : "，下标 ") + lower.speech }
            if let upper { text += (isLimit ? "，上限 " : "，上标 ") + upper.speech }
            return text + "，"
        case .fraction(let numerator, let denominator):
            return "分数，分子 \(numerator.speech)，分母 \(denominator.speech)，分数结束"
        case .root(let index, let value):
            return (index.map { $0.speech + " 次" } ?? "") + "根号 \(value.speech)，根号结束"
        case .delimiters(let open, let inner, let close):
            if open == "[", close == ")" { return "左闭右开区间，" + inner.speech + "，区间结束" }
            if open == "(", close == "]" { return "左开右闭区间，" + inner.speech + "，区间结束" }
            let start = open.isEmpty ? "" : (Self.spokenFences[open] ?? open) + "开始，"
            let end = close.isEmpty ? "" : "，" + (Self.spokenFences[close] ?? close) + "结束"
            return start + inner.speech + end
        case .grid(let kind, let rows):
            let text = rows.enumerated().map { i, row in
                let separator = kind == .cases ? "，条件 " : "，"
                return "第 \(i + 1) 行，" + row.map(\.speech).filter { !$0.isEmpty }.joined(separator: separator)
            }.joined(separator: "，")
            switch kind {
            case .matrix: return "\(rows.count) 行 \(rows.first?.count ?? 0) 列矩阵，" + text + "，矩阵结束"
            case .cases: return "分段函数，" + text + "，分段函数结束"
            case .aligned: return "对齐推导，" + text + "，推导结束"
            }
        case .accent(let accent, let value):
            return accent.description + " " + value.speech
        }
    }

    private static let spokenSymbols = [
        "+": "加", "−": "减", "±": "正负", "∓": "负正", "×": "乘", "·": "点乘",
        "÷": "除以", "=": "等于", "≈": "约等于", "≠": "不等于", "≥": "大于等于",
        "≤": "小于等于", ">": "大于", "<": "小于", "∑": "求和", "∏": "求积",
        "∫": "积分", "∬": "二重积分", "∭": "三重积分", "∮": "闭合积分",
        "∞": "无穷", "∈": "属于", "∉": "不属于", "→": "趋向", "∂": "偏微分", "∪": "并集", "∩": "交集",
    ]
    private static let spokenFences = [
        "(": "圆括号", ")": "圆括号", "[": "方括号", "]": "方括号", "{": "大括号",
        "}": "大括号", "|": "竖线", "‖": "双竖线", "⟨": "角括号", "⟩": "角括号",
    ]
}
