import StudyMath
import SwiftUI

/// Ordinary text fields occupy the actual numerator, denominator, exponent
/// or matrix cells. Tab and Shift-Tab work in the system's focus order.
struct FormulaStructureEditor: View {
    @State private var pattern: FormulaPattern
    let apply: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(pattern: FormulaPattern, apply: @escaping (String) -> Void) {
        _pattern = State(initialValue: pattern)
        self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("编辑" + pattern.kind.rawValue).font(.title2.weight(.semibold))
                Spacer()
                if [.matrix, .piecewise, .aligned].contains(pattern.kind) {
                    Stepper(
                        "\(pattern.rows) 行",
                        value: Binding(
                            get: { pattern.rows }, set: { pattern.resize(rows: $0, columns: pattern.columns) }),
                        in: 1...8)
                    if pattern.kind == .matrix {
                        Stepper(
                            "\(pattern.columns) 列",
                            value: Binding(
                                get: { pattern.columns }, set: { pattern.resize(rows: pattern.rows, columns: $0) }),
                            in: 1...8)
                    }
                }
            }
            ScrollView([.horizontal, .vertical]) {
                shape.padding(10).frame(minWidth: 496, minHeight: 108)
            }
            .frame(height: pattern.rows > 3 ? 220 : 134)
            Divider()
            let result = Result { try pattern.checkedSource() }
            switch result {
            case .success(let raw):
                ScrollView { MathText("$$\(raw)$$", size: 20).padding(.vertical, 6) }.frame(height: 96)
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).frame(height: 96)
            }
            HStack {
                Text("每个位置均可填写 LaTeX 表达式。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    if case .success(let raw) = result { apply(raw); dismiss() }
                }.keyboardShortcut(.defaultAction).disabled((try? result.get()) == nil)
            }
        }
        .padding(20).frame(width: 560)
    }

    @ViewBuilder private var shape: some View {
        switch pattern.kind {
        case .fraction:
            VStack(spacing: 7) {
                field(0, 0, "分子")
                Rectangle().frame(height: 1)
                field(0, 1, "分母")
            }.frame(width: 245)
        case .squareRoot, .root:
            HStack(alignment: .top, spacing: 2) {
                if pattern.kind == .root { field(0, 0, "根指数").frame(width: 72) }
                Text("√").font(.system(size: 48, design: .serif))
                VStack(spacing: 6) {
                    Rectangle().frame(height: 1)
                    field(0, pattern.kind == .root ? 1 : 0, "被开方数")
                }.padding(.top, 7).frame(width: 225)
            }
        case .power:
            HStack(alignment: .top, spacing: 6) {
                field(0, 0, "底数").padding(.top, 26).frame(width: 180)
                field(0, 1, "指数").frame(width: 128)
            }
        case .logarithm:
            HStack(spacing: 4) {
                Text("log").font(.system(size: 28, design: .serif))
                field(0, 0, "底数").frame(width: 78).offset(y: 16)
                Text("(").font(.title)
                field(0, 1, "真数").frame(width: 182)
                Text(")").font(.title)
            }
        case .matrix, .piecewise, .aligned:
            HStack(spacing: 6) {
                if pattern.kind != .aligned {
                    Text(pattern.kind == .matrix ? "[" : "{").font(.system(size: 35, design: .serif))
                }
                Grid(horizontalSpacing: 10, verticalSpacing: 8) {
                    ForEach(0..<pattern.rows, id: \.self) { row in
                        GridRow {
                            ForEach(0..<pattern.columns, id: \.self) { column in
                                field(row, column, fieldLabel(row, column)).frame(
                                    width: pattern.kind == .matrix ? 92 : 180)
                            }
                        }
                    }
                }
                if pattern.kind == .matrix { Text("]").font(.system(size: 35, design: .serif)) }
            }
        }
    }

    private func fieldLabel(_ row: Int, _ col: Int) -> String {
        let lead = "第 \(row + 1) 行"
        if pattern.kind == .piecewise { return lead + (col == 0 ? "函数值" : "条件") }
        if pattern.kind == .aligned { return lead + (col == 0 ? "左式" : "等号与右式") }
        return lead + "第 \(col + 1) 列"
    }

    private func field(_ row: Int, _ col: Int, _ label: String) -> some View {
        TextField(label, text: Binding(get: { pattern[row, col] }, set: { pattern[row, col] = $0 }))
            .font(.system(.body, design: .monospaced))
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("math.shape.\(row).\(col)")
    }
}
