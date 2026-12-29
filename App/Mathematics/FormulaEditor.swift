import AppKit
import StudyMath
import SwiftUI

/// Used by both lesson and private-note editors. The caller owns the live
/// TextKit selection, so insertion remains part of the current window's undo.
struct FormulaInsertButton: View {
    let insert: (String) -> Void
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Label("插入公式…", systemImage: "function")
        }
        .help("用分数、根式、矩阵或分段模板插入公式")
        .accessibilityIdentifier("math.insert")
        .sheet(isPresented: $showing) {
            FormulaInsertionPanel { value in
                insert(value)
                showing = false
            }
        }
    }
}

private struct FormulaInsertionPanel: View {
    let insert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source = ""
    @State private var display = true
    @State private var composing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("插入数学公式").font(.title2.weight(.semibold))
            FormulaEditor(source: $source, composing: $composing)
            HStack {
                Picker("排版", selection: $display) {
                    Text("行内").tag(false)
                    Text("独立一行").tag(true)
                }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("插入") { insert(display ? "$$\(source)$$" : "$\(source)$") }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        composing || (try? MathSyntax.parse(source)) == nil
                            || (!display && source.contains(where: \.isNewline)))
            }
        }
        .padding(20)
        .frame(width: 580, height: 435)
        .interactiveDismissDisabled(!source.isEmpty)
    }
}

struct FormulaEditor: View {
    @Binding var source: String
    @Binding var composing: Bool
    @State private var selection = NativeEditorSelection()
    @State private var request: FormulaRequest?
    @State private var showHelp = false

    private struct FormulaRequest: Identifiable {
        let id = UUID()
        let pattern: FormulaPattern
        let replaceAll: Bool
    }

    private static let symbols: [[String]] = [
        ["+", "−", "×", "÷", "±", "=", "≠", "≤", "≥", "≈", "∞", "∈", "∪", "∩"],
        ["π", "θ", "α", "β", "γ", "λ", "μ", "σ", "ω", "Δ"],
        ["\\sin(", "\\cos(", "\\tan(", "\\ln(", "\\exp(", "\\left|", "\\right|", "\\sum_", "\\int_"],
    ]

    private func patterns(_ kinds: [FormulaPattern.Kind]) -> some View {
        ForEach(kinds, id: \.self) { kind in
            Button(kind.rawValue) {
                let pattern = FormulaPattern(kind, selection: selection.selectedText)
                request = FormulaRequest(pattern: pattern, replaceAll: false)
            }
            .help("按结构编辑\(kind.rawValue)，可先选中部分源码")
            .accessibilityIdentifier("math.pattern." + kind.rawValue)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu("符号") {
                    ForEach(Self.symbols.indices, id: \.self) { i in
                        if i > 0 { Divider() }
                        ForEach(Self.symbols[i], id: \.self) { symbol in
                            Button(symbol) { selection.insert(symbol) }
                        }
                    }
                }.fixedSize().accessibilityIdentifier("math.symbols")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { patterns(FormulaPattern.Kind.allCases) }.fixedSize()
                    HStack(spacing: 5) {
                        patterns([.fraction, .squareRoot, .power, .logarithm])
                        Menu("更多结构") { patterns([.root, .matrix, .piecewise, .aligned]) }
                    }.fixedSize()
                    Menu("公式结构") { patterns(FormulaPattern.Kind.allCases) }.fixedSize()
                }
                Spacer(minLength: 0)
                Button {
                    let raw = selection.selectedText
                    if let pattern = FormulaPattern(editing: raw.isEmpty ? source : raw) {
                        request = FormulaRequest(pattern: pattern, replaceAll: raw.isEmpty)
                    } else {
                        showHelp = true
                    }
                } label: {
                    Label("编辑结构", systemImage: "square.and.pencil").labelStyle(.iconOnly)
                }
                .help("重新编辑选中的分式、根式、矩阵或整条模板")
                .popover(isPresented: $showHelp) {
                    Text("选中一段完整的模板源码，例如 \\frac{1}{2}，再点编辑结构。其他写法可直接在源码区修改。")
                        .fixedSize(horizontal: false, vertical: true).padding().frame(width: 288)
                }
            }
            .disabled(composing)
            NativeEditor(text: $source, label: "公式源码", composing: { composing = $0 }, insertion: selection)
                .frame(minHeight: 72, idealHeight: 90, maxHeight: 145)
            HStack(spacing: 8) {
                Text("输入 LaTeX，无需加 $。选中一段后点模板可嵌套。").foregroundStyle(.secondary)
                Spacer()
                Button("复制公式") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("$$\(source)$$", forType: .string)
                }
                .buttonStyle(.link).disabled(source.isEmpty || composing)
            }.font(.callout)
            if source.isEmpty {
                VStack(spacing: 10) {
                    Text("从一个算式开始").font(.headline)
                    HStack {
                        Button("二次方程") { selection.insert("x^2-3x+2=0") }
                        Button("复数根") { selection.insert("z^2+2z+5=0") }
                        Button("对数") { selection.insert("\\log_{2}(8)") }
                        Button("三角函数") { selection.insert("\\sin^2(x)+\\cos^2(x)") }
                    }
                }.frame(maxWidth: .infinity, minHeight: 90)
            } else {
                ScrollView { MathText("$$\(source)$$", size: 21).padding(.vertical, 8) }
                    .frame(minHeight: 82, idealHeight: 115, maxHeight: 225)
                    .accessibilityLabel("公式预览")
            }
        }
        .sheet(item: $request) { item in
            FormulaStructureEditor(pattern: item.pattern) { value in
                if item.replaceAll { selection.replaceAll(value) } else { selection.insert(value) }
            }
        }
    }
}
