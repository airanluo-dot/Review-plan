import Foundation

/// Editable fields are ordinary LaTeX fragments. The editor can wrap a
/// selection in a new shape, or reopen an existing shape only if converting
/// it back produces exactly the original bytes.
public struct FormulaPattern: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case fraction = "分数"
        case squareRoot = "平方根"
        case root = "根式"
        case power = "指数"
        case logarithm = "对数"
        case matrix = "矩阵"
        case piecewise = "分段"
        case aligned = "推导"
    }

    public let kind: Kind
    public private(set) var rows: Int
    public private(set) var columns: Int
    private var cells: [[String]]

    public init(_ kind: Kind, selection: String = "") {
        self.kind = kind
        let base = selection.isEmpty ? "x" : selection
        switch kind {
        case .fraction: cells = [[base, "2"]]
        case .squareRoot: cells = [[base]]
        case .root: cells = [["3", base]]
        case .power: cells = [[base, "2"]]
        case .logarithm: cells = [["2", base]]
        case .matrix: cells = [[selection.isEmpty ? "1" : selection, "2"], ["3", "4"]]
        case .piecewise: cells = [[base, "x<0"], ["x^2", "x\\geq 0"]]
        case .aligned: cells = [[selection.isEmpty ? "2x" : selection, "=4"], ["x", "=2"]]
        }
        rows = cells.count
        columns = cells[0].count
    }

    public subscript(row: Int, column: Int) -> String {
        get { valid(row, column) ? cells[row][column] : "" }
        set { if valid(row, column) { cells[row][column] = newValue } }
    }

    private func valid(_ row: Int, _ column: Int) -> Bool {
        cells.indices.contains(row) && cells[row].indices.contains(column)
    }

    public mutating func resize(rows: Int, columns: Int) {
        guard [.matrix, .piecewise, .aligned].contains(kind), (1...8).contains(rows),
            (1...8).contains(columns), kind == .matrix || columns == 2
        else { return }
        // A temporary reduction in row count must not erase typed cells.
        while cells.count < rows { cells.append([]) }
        for i in 0..<rows {
            while cells[i].count < columns { cells[i].append(kind == .matrix ? "0" : "") }
        }
        self.rows = rows
        self.columns = columns
    }

    public var source: String {
        switch kind {
        case .fraction: return "\\frac{\(self[0,0])}{\(self[0,1])}"
        case .squareRoot: return "\\sqrt{\(self[0,0])}"
        case .root: return "\\sqrt[\(self[0,0])]{\(self[0,1])}"
        case .power:
            let base = self[0, 0]
            if base.count == 1 || base.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return "{\(base)}^{\(self[0,1])}"
            }
            return "\\left(\(base)\\right)^{\(self[0,1])}"
        case .logarithm: return "\\log_{\(self[0,0])}(\(self[0,1]))"
        case .matrix, .piecewise, .aligned:
            let name = kind == .matrix ? "bmatrix" : kind == .piecewise ? "cases" : "aligned"
            let body = cells.prefix(rows).map { $0.prefix(columns).joined(separator: "&") }.joined(
                separator: "\\\\")
            return "\\begin{\(name)}\(body)\\end{\(name)}"
        }
    }

    public func checkedSource() throws -> String {
        for i in 0..<rows {
            for j in 0..<columns {
                guard !self[i, j].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw RealFailure.syntax(1, "请填写第 \(i+1) 行第 \(j+1) 列")
                }
                _ = try MathSyntax.parse(self[i, j])
            }
        }
        let body = source
        _ = try MathSyntax.parse(body)
        return body
    }

    public init?(editing raw: String) {
        guard raw.utf8.count <= 16_384, (try? MathSyntax.parse(raw)) != nil else { return nil }
        let templates: [(Kind, String, String, String)] = [
            (.fraction, "\\frac{", "}{", "}"), (.squareRoot, "\\sqrt{", "", "}"),
            (.root, "\\sqrt[", "]{", "}"), (.power, "{", "}^{", "}"), (.power, "\\left(", "\\right)^{", "}"),
            (.logarithm, "\\log_{", "}(", ")"),
        ]
        for (kind, prefix, middle, suffix) in templates where raw.hasPrefix(prefix) && raw.hasSuffix(suffix) {
            self.init(kind)
            let inner = raw.dropFirst(prefix.count).dropLast(suffix.count)
            if middle.isEmpty {
                self[0, 0] = String(inner)
            } else {
                // A nested fraction may use the same separator. Only a split
                // with two independently valid groups is safe to edit.
                var depth = 0
                var split: String.Index?
                for i in inner.indices {
                    if depth == 0 && inner[i...].hasPrefix(middle) { split = i; break }
                    if "{[(".contains(inner[i]) { depth += 1 }
                    if "}])".contains(inner[i]) { depth -= 1 }
                }
                guard let split else { return nil }
                self[0, 0] = String(inner[..<split])
                self[0, 1] = String(inner[split...].dropFirst(middle.count))
            }
            guard let checked = try? checkedSource(), checked.utf8.elementsEqual(raw.utf8) else { return nil }
            return
        }
        for (kind, name) in [(Kind.matrix, "bmatrix"), (.piecewise, "cases"), (.aligned, "aligned")] {
            let prefix = "\\begin{\(name)}", suffix = "\\end{\(name)}"
            guard raw.hasPrefix(prefix) && raw.hasSuffix(suffix) else { continue }
            let inner = raw.dropFirst(prefix.count).dropLast(suffix.count)
            guard !inner.contains("\\begin{"), !inner.contains("\\&") else { return nil }
            let parts = String(inner).components(separatedBy: "\\\\").map { $0.components(separatedBy: "&") }
            guard (1...8).contains(parts.count), let width = parts.first?.count, (1...8).contains(width),
                parts.allSatisfy({ $0.count == width }), kind == .matrix || width == 2
            else { return nil }
            self.init(kind)
            self.resize(rows: parts.count, columns: width)
            cells = parts
            guard let checked = try? checkedSource(), checked.utf8.elementsEqual(raw.utf8) else { return nil }
            return
        }
        return nil
    }
}
