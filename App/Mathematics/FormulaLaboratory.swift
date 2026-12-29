import StudyMath
import StudyStore
import SwiftUI

struct FormulaLaboratory: View {
    let session: Session
    @Bindable var model: MathematicsState
    @State private var point = "0"
    @State private var parameters = [String: Double]()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(model.savedFormula?.title ?? "数学公式").font(.title2.weight(.semibold)).lineLimit(1)
                    if model.formulaChanged { Text("已修改").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    if let block = model.formulaBlock {
                        Button("回到关联原文") { session.openStudySource(block) }.buttonStyle(.link)
                    }
                }
                FormulaEditor(source: $model.formula, composing: $model.composing)
                if !model.formula.isEmpty && !model.composing {
                    Divider()
                    calculation
                }
            }
            .padding(20)
            .frame(maxWidth: 850, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var calculation: some View {
        let parsed = Result { try FormulaCalculation(model.formula) }
        switch parsed {
        case .failure(let error):
            Label(error.localizedDescription, systemImage: "info.circle")
                .foregroundStyle(.secondary).textSelection(.enabled)
            Text("保留原式供排版。函数参数请用圆括号，三角函数使用弧度。").font(.callout).foregroundStyle(.secondary)
        case .success(.complex(let value)):
            MathFact(label: "复数域", detail: value.display())
            Text("i 是虚数单位。复数表达式不会送入实函数图。").font(.callout).foregroundStyle(.secondary)
        case .success(.matrix(let matrix, let determinant)):
            MathMatrixResults(matrix: matrix, determinant: determinant)
        case .success(.expression(let expression)):
            expressionResults(expression, right: nil)
        case .success(.equation(let left, let right)):
            expressionResults(left, right: right)
        }
    }

    private func expressionResults(_ left: RealExpression, right: RealExpression?) -> some View {
        let all = [left, right].compactMap { $0 }
        let keys = Set(all.flatMap(\.parameters)).sorted()
        let values = Dictionary(uniqueKeysWithValues: keys.map { ($0, parameters[$0] ?? 1) })
        let usesX = all.contains(where: \.usesX)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(right == nil ? "计算与化简" : "实数解").font(.headline)
                Spacer()
                if usesX {
                    Button {
                        addToGraph(all, values: values)
                    } label: {
                        Label(right == nil ? "绘制函数" : "对比等式两边", systemImage: "chart.xyaxis.line")
                    }.accessibilityIdentifier("math.calculate.plot")
                }
            }
            ForEach(keys, id: \.self) { name in
                MathParameterSlider(
                    name: name,
                    value: Binding(
                        get: { parameters[name] ?? 1 }, set: { parameters[name] = $0 }))
            }
            if usesX && right == nil {
                HStack {
                    TextField("代入 x =", text: $point).frame(maxWidth: 205)
                    Text("可输入分数或 π").font(.callout).foregroundStyle(.secondary)
                }
            }
            let rows = evaluate(left, right: right, values: values)
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                MathFact(label: row.0, detail: row.1)
            }
            Text("等号表示精确结果，≈ 表示数值近似。三角函数采用弧度。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func evaluate(_ lhs: RealExpression, right rhs: RealExpression?, values: [String: Double]) -> [(
        String, String
    )] {
        var result = [(String, String)]()
        do {
            let left = try lhs.bind(values)
            if let rhs {
                let right = try rhs.bind(values)
                if !lhs.usesX && !rhs.usesX {
                    let a = try lhs.evaluate(parameters: values), b = try rhs.evaluate(parameters: values)
                    if let x = a.exact, let y = b.exact {
                        result.append(("等式", x == y ? "成立" : "不成立"))
                    } else {
                        result.append(("左侧", a.display))
                        result.append(("右侧", b.display))
                        result.append(("等式", "含近似数，不能仅凭显示值判等"))
                    }
                } else {
                    if let simplified = left.simplified { result.append(("左侧化简", simplified)) }
                    if let simplified = right.simplified { result.append(("右侧化简", simplified)) }
                    let solutions = left.solve(right)
                    result.append(("实数解集", solutions.display))
                    if solutions == .none, let complex = try? ComplexCalculation.polynomialRoots(left, right),
                        case .finite = complex
                    {
                        result.append(("复数解", complex.display(variable: "x")))
                    }
                }
            } else {
                if lhs.usesX {
                    if let simplified = left.simplified { result.append(("化简", simplified)) }
                    let facts = left.profile(in: -8...8)
                    if let domain = facts.domain { result.append(("定义域", domain)) }
                    if let range = facts.range { result.append(("值域", range)) }
                    let x = try RealExpression(point).evaluate()
                    let y = try lhs.evaluate(atNumber: x, parameters: values)
                    result.append(("代入", y.display))
                } else {
                    result.append(("结果", try lhs.evaluate(parameters: values).display))
                }
            }
        } catch { result.append(("计算", error.localizedDescription)) }
        return result
    }

    private func addToGraph(_ parts: [RealExpression], values: [String: Double]) {
        let replace = model.savedGraph == nil && !model.graphChanged && model.graph.plot == MathGraphDraft.initial
        guard replace || model.graph.rows.count + parts.count <= FunctionPlot.limit else {
            session.error = "当前图最多叠加 \(FunctionPlot.limit) 条曲线，请先移除部分函数。"
            return
        }
        if replace {
            model.resetGraph(FunctionPlot(curves: []), block: model.formulaBlock)
        }
        for part in parts { model.graph.add(part.source) }
        model.graph.parameters.merge(values) { _, new in new }
        model.page = .graph
    }
}

private struct MathMatrixResults: View {
    let matrix: ExactMatrix
    let determinant: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(matrix.height) × \(matrix.width) 矩阵").font(.headline)
            if matrix.isSquare {
                let result = Result { try matrix.elimination() }
                switch result {
                case .success(let elimination):
                    MathFact(label: "行列式", detail: "= \(elimination.determinant)")
                    if let inverse = elimination.inverse {
                        Text("逆矩阵").font(.subheadline.weight(.medium))
                        MathText("$$\(inverse.latex)$$")
                    } else {
                        Text("行列式为 0，不存在逆矩阵。").foregroundStyle(.secondary)
                    }
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                }
            } else if determinant {
                Text("非方阵没有行列式，请核对原式。").foregroundStyle(.secondary)
            }
            if let transpose = try? matrix.transposed() {
                Text("转置").font(.subheadline.weight(.medium))
                MathText("$$\(transpose.latex)$$")
            }
        }
    }
}

struct MathParameterSlider: View {
    let name: String
    @Binding var value: Double
    @State private var bound = 10.0

    var body: some View {
        HStack(spacing: 6) {
            Text(name).font(.body.italic()).frame(width: 18)
            let extent = max(bound, abs(value))
            Slider(
                value: Binding(get: { value }, set: { value = ($0 * 100).rounded() / 100 }), in: -extent...extent
            )
            .accessibilityLabel("参数 \(name)").accessibilityValue(MathNumber.format(value))
            TextField(
                name,
                value: Binding(
                    get: { value },
                    set: { n in
                        guard n.isFinite, abs(n) <= 1e6 else { return }
                        value = n
                        bound = max(10, abs(n))
                    }), format: .number.precision(.significantDigits(1...12))
            )
            .labelsHidden().monospacedDigit().frame(width: 72)
            .help("输入参数，可调整滑块范围，绝对值不超过一百万")
        }
    }
}

struct MathFact: View {
    let label: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.callout).foregroundStyle(.secondary).frame(minWidth: 68, alignment: .leading)
            Text(verbatim: detail).monospacedDigit().textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
