import AppKit
import StudyMath
import StudyStore
import SwiftUI

private struct MathGraphCompilation {
    var series = [PlotSeries]()
    var issues = [UUID: String]()
    var parameters = Set<String>()

    init(_ draft: MathGraphDraft) {
        for row in draft.rows {
            do {
                let expression = try row.expression.get()
                parameters.formUnion(expression.parameters)
                var supplied = draft.parameters
                for key in expression.parameters where supplied[key] == nil { supplied[key] = 1 }
                let bound = try expression.bind(supplied)
                if !expression.usesX { _ = try expression.evaluate(parameters: supplied) }
                if row.curve.style.visible { series.append(PlotSeries(bound, style: row.curve.style)) }
            } catch { issues[row.id] = error.localizedDescription }
        }
    }
}

/// Cache only the last compiled input. A viewport change has no effect on
/// its functions and should not repeat parameter binding or symbol lookup.
@MainActor private final class GraphCompilationCache {
    private var rows = [MathCurveRow]()
    private var parameters = [String: Double]()
    private var last: MathGraphCompilation?

    func values(for input: MathGraphDraft) -> MathGraphCompilation {
        if let last, rows == input.rows && parameters == input.parameters { return last }
        let result = MathGraphCompilation(input)
        rows = input.rows
        parameters = input.parameters
        last = result
        return result
    }
}

struct FunctionLaboratory: View {
    let session: Session
    @Bindable var model: MathematicsState
    @State private var cache = GraphCompilationCache()
    @State private var trace = FunctionTrace()
    @State private var analysis = false
    @State private var range = false
    @State private var guide = false

    var body: some View {
        let compilation = cache.values(for: model.graph)
        HSplitView {
            controls(compilation)
                .frame(minWidth: 205, idealWidth: 242, maxWidth: 370, maxHeight: .infinity)
            VStack(spacing: 0) {
                actions(compilation)
                Divider()
                FunctionSurface(window: $model.graph.window, series: compilation.series, trace: trace)
                    .frame(minWidth: 275, maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
                    .overlay {
                        if compilation.series.isEmpty {
                            Text("请检查函数表达式并显示至少一条曲线。")
                                .foregroundStyle(.secondary).padding().allowsHitTesting(false)
                        }
                    }
                Divider()
                GraphTraceBar(trace: trace, window: $model.graph.window, series: compilation.series)
            }
        }
        .sheet(isPresented: $range) { GraphRangeEditor(window: $model.graph.window) }
        .sheet(isPresented: $analysis) {
            FunctionAnalysisPanel(series: compilation.series, interval: model.graph.window.horizontal) { x, y in
                let w = model.graph.window
                let visible = w.horizontal.contains(x) && w.vertical.contains(y)
                if !visible { model.graph.window = w.centered(at: CGPoint(x: x, y: y)) }
                trace.pin(x)
                analysis = false
            }
        }
        .onChange(of: model.graph.rows) { _, _ in model.graph.refreshParameters() }
    }

    private func actions(_ compilation: MathGraphCompilation) -> some View {
        HStack(spacing: 8) {
            Button {
                zoom(0.75)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }.keyboardShortcut("-").help("缩小 ⌘−").accessibilityLabel("缩小函数图")
            Button {
                zoom(1.3333333333333333)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }.keyboardShortcut("+").help("放大 ⌘+").accessibilityLabel("放大函数图")
            Button {
                model.graph.window = .standard
            } label: {
                Image(systemName: "scope")
            }.keyboardShortcut("0").help("恢复初始范围 ⌘0").accessibilityLabel("恢复初始范围")
            Button("范围…") { range = true }.accessibilityIdentifier("math.plot.range")
            Spacer(minLength: 0)
            Button("分析…") { analysis = true }
                .disabled(compilation.series.isEmpty).accessibilityIdentifier("math.plot.analysis")
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func zoom(_ factor: Double) {
        let value = model.graph.window
        model.graph.window = value.zoom(x: factor, y: factor)
    }

    private func controls(_ compilation: MathGraphCompilation) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(model.savedGraph?.title ?? "函数").font(.headline).lineLimit(1)
                    if model.graphChanged { Text("已修改").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button {
                        guide = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                    }
                    .buttonStyle(.borderless).help("函数语法与手势")
                    .popover(isPresented: $guide) { GraphGuide() }
                }
                if let id = model.graphBlock {
                    Button("回到关联原文") { session.openStudySource(id) }.buttonStyle(.link)
                }
                ForEach($model.graph.rows) { $row in
                    let rowID = row.id
                    GraphExpressionField(
                        row: $row, issue: compilation.issues[row.id], removable: model.graph.rows.count > 1
                    ) {
                        model.graph.rows.removeAll { $0.id == rowID }
                    }
                }
                HStack {
                    Button {
                        model.graph.add("x")
                    } label: {
                        Label("添加函数", systemImage: "plus")
                    }
                    .accessibilityIdentifier("math.plot.add")
                    Menu("示例") {
                        ForEach(
                            [
                                "sin(x)", "a*cos(b*x)", "tan(x)", "2^x", "ln(x)", "log(2,x)", "sqrt(x)",
                                "abs(x)", "(x^2-1)/(x-1)", "1/(x-1)", "cases(x<0,x^2,x>=0,sqrt(x))",
                            ], id: \.self
                        ) { text in
                            Button(text) { model.graph.add(text) }
                        }
                    }.fixedSize()
                }.controlSize(.small).disabled(model.graph.rows.count >= FunctionPlot.limit)
                if !compilation.parameters.isEmpty {
                    Divider()
                    Text("参数").font(.headline)
                    ForEach(compilation.parameters.sorted(), id: \.self) { key in
                        MathParameterSlider(
                            name: key,
                            value: Binding(
                                get: { model.graph.parameters[key] ?? 1 },
                                set: { model.graph.parameters[key] = $0 }))
                    }
                    Button("参数恢复为 1") {
                        for name in compilation.parameters { model.graph.parameters[name] = 1 }
                    }.buttonStyle(.link)
                }
                Divider()
                Text("拖动平移，捏合缩放。移动指针追踪，单击固定取点。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct GraphExpressionField: View {
    @Binding var row: MathCurveRow
    let issue: String?
    let removable: Bool
    let remove: () -> Void
    @State private var styleShown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Button {
                    row.curve.style.visible.toggle()
                } label: {
                    Image(systemName: row.curve.style.visible ? "eye" : "eye.slash").frame(width: 17)
                }
                .help(row.curve.style.visible ? "隐藏函数" : "显示函数")
                .accessibilityLabel((row.curve.style.visible ? "隐藏 " : "显示 ") + row.curve.source)
                Button {
                    styleShown = true
                } label: {
                    MathCurveMark(style: row.curve.style)
                }
                .accessibilityLabel("曲线样式，\(row.curve.style.color.name)，\(row.curve.style.stroke.name)")
                .help("更改颜色、线型和粗细")
                .popover(isPresented: $styleShown) { MathCurveStyleEditor(style: $row.curve.style) }
                Text("y =").font(.body.italic()).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .disabled(!removable).help("移除函数").accessibilityLabel("移除 " + row.curve.source)
            }.buttonStyle(.borderless)
            TextField("例如 a*x^2+b", text: $row.curve.source)
                .font(.system(.body, design: .monospaced))
                .accessibilityLabel("函数表达式")
                .accessibilityIdentifier("math.plot.expression")
            if let issue {
                Text(issue).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }
}

struct MathCurveMark: View {
    let style: CurveStyle
    var body: some View {
        Canvas { context, size in
            context.withCGContext { graphics in
                graphics.setStrokeColor(style.color.native.cgColor)
                graphics.setLineWidth(style.thickness)
                graphics.setLineCap(.round)
                style.stroke.apply(to: graphics)
                graphics.move(to: CGPoint(x: 2, y: size.height / 2))
                graphics.addLine(to: CGPoint(x: size.width - 2, y: size.height / 2))
                graphics.strokePath()
            }
        }.frame(width: 34, height: 14)
    }
}

private struct MathCurveStyleEditor: View {
    @Binding var style: CurveStyle
    var body: some View {
        Form {
            Picker("颜色", selection: $style.color) {
                ForEach(CurveColor.allCases, id: \.self) { item in
                    Text(item.name).tag(item)
                }
            }
            Picker("线型", selection: $style.stroke) {
                ForEach(CurveStroke.allCases, id: \.self) { item in
                    Text(item.name).tag(item)
                }
            }
            HStack {
                MathCurveMark(style: style)
                Slider(value: $style.thickness, in: 0.5...5, step: 0.5)
                    .accessibilityLabel("线宽")
            }
        }.padding(16).frame(width: 235)
    }
}

private struct GraphGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("函数图").font(.headline)
            Text("以 x 为自变量，用 ^ 表示幂，乘法可写 2x。底数明确的对数写 log(底数,真数)，log(x) 为常用对数，ln(x) 为自然对数。")
            Text("sin(x) · cos(x) · tan(x) · exp(x) · abs(x) · root(3,x) · if(x<0,-x,x)")
                .font(.callout.monospaced()).textSelection(.enabled)
            Text("三角函数使用弧度。输入 pi 或 π，参数可用 a b c d h k m n p q r s t u v。")
            Text("双指平移，捏合或按住 ⌥ 滚动可缩放。点按图像后，方向键平移，⇧← 和 ⇧→ 追踪，加减键缩放，0 恢复，Esc 取消固定。")
            Text("显示范围与采样精度有限。陡峭、密集或间断处可能漏绘，结果需结合定义域判断。").foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 345)
    }
}
