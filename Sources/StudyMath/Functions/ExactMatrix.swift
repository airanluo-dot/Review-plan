import Foundation

/// Small classroom matrices with exact, pivoted elimination. The determinant
/// and inverse both use the same row operations and checked rational arithmetic.
public struct ExactMatrix: Equatable, Sendable {
    public let rows: [[ExactFraction]]
    public var height: Int { rows.count }
    public var width: Int { rows[0].count }
    public var isSquare: Bool { width == height }

    public init(_ rows: [[ExactFraction]]) throws {
        guard (1...8).contains(rows.count), let count = rows.first?.count, (1...8).contains(count),
            rows.allSatisfy({ $0.count == count })
        else { throw RealFailure.unsupported("请使用 1 至 8 行、1 至 8 列且各行等长的矩阵") }
        self.rows = rows
    }

    public var latex: String {
        let entries = rows.map { row in
            row.map { n in
                n.denominator == 1 ? n.description : "\\frac{\(n.numerator)}{\(n.denominator)}"
            }.joined(separator: "&")
        }.joined(separator: "\\\\")
        return "\\begin{bmatrix}\(entries)\\end{bmatrix}"
    }

    public func transposed() throws -> ExactMatrix {
        try ExactMatrix((0..<width).map { column in rows.map { $0[column] } })
    }

    public func elimination() throws -> (determinant: ExactFraction, inverse: ExactMatrix?) {
        guard isSquare else { throw RealFailure.unsupported("只有方阵才有行列式") }
        let n = height
        let overflow = RealFailure.precision("中间分数超出精确运算范围")
        var matrix = rows
        for i in 0..<n {
            matrix[i] += (0..<n).map { i == $0 ? ExactFraction.one : ExactFraction.zero }
        }
        var determinant = ExactFraction.one
        for i in 0..<n {
            guard let pivot = (i..<n).first(where: { matrix[$0][i] != .zero }) else { return (.zero, nil) }
            if pivot != i {
                matrix.swapAt(pivot, i)
                determinant = determinant.negative
            }
            let diagonal = matrix[i][i]
            guard let next = determinant.multiplied(by: diagonal) else { throw overflow }
            determinant = next
            for j in i..<(2 * n) {
                guard let scaled = matrix[i][j].divided(by: diagonal) else { throw overflow }
                matrix[i][j] = scaled
            }
            for k in 0..<n where k != i {
                let factor = matrix[k][i]
                if factor == .zero { continue }
                for j in i..<(2 * n) {
                    guard let product = factor.multiplied(by: matrix[i][j]),
                        let entry = matrix[k][j].adding(product.negative)
                    else { throw overflow }
                    matrix[k][j] = entry
                }
            }
        }
        return (determinant, try ExactMatrix(matrix.map { Array($0.dropFirst(n)) }))
    }
}
