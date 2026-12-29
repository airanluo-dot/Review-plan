import AppKit
import StudyMath
import SwiftUI

struct GraphTraceBar: View {
    @Bindable var trace: FunctionTrace
    @Binding var window: GraphWindow
    let series: [PlotSeries]
    @State private var entered = ""
    @State private var error: String?

    var body: some View {
        let x = trace.x ?? window.minX + window.width / 2
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("输入 x 或 π", text: $entered).frame(width: 98)
                    .onSubmit { locate() }
                    .accessibilityIdentifier("math.plot.x")
                Button("取点") { locate() }.disabled(entered.isEmpty)
                Button {
                    if trace.pinned { trace.pinned = false; trace.x = nil } else { trace.pin(x) }
                } label: {
                    Image(systemName: trace.pinned ? "pin.fill" : "pin")
                }.help(trace.pinned ? "解除固定" : "固定横坐标")
                Spacer(minLength: 2)
                Button {
                    copy(x)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("复制当前取点的数值")
            }.controlSize(.small)
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    Text(verbatim: "x " + (trace.typedPoint?.display ?? "≈ " + MathNumber.format(x, precision: 9)))
                    ForEach(series.indices, id: \.self) { i in
                        HStack(spacing: 4) {
                            let item = series[i]
                            MathCurveMark(style: item.style)
                            Text(verbatim: display(item.function, at: x))
                        }
                        .help(series[i].function.source)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(series[i].function.source + "，" + display(series[i].function, at: x))
                    }
                }.font(.callout.monospacedDigit()).padding(.bottom, 2)
            }.scrollIndicators(.hidden)
            if let issue = error ?? trace.problem {
                Text(issue).font(.callout).foregroundStyle(.secondary)
            } else if trace.limited {
                Label("取样不足，部分曲线未绘制。请缩小横坐标范围。", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if trace.outside {
                Text("当前范围未采到可见点，请检查定义域或调整坐标范围。").font(.callout).foregroundStyle(.secondary)
            }
        }.padding(10)
    }

    private func display(_ function: BoundFunction, at x: Double) -> String {
        if let exact = trace.typedPoint {
            return (try? function.evaluate(atNumber: exact).display) ?? "无定义或超出精度"
        }
        return function.sample(x).map { "≈ " + MathNumber.format($0, precision: 9) } ?? "无定义或超出精度"
    }

    private func locate() {
        do {
            let point = try RealExpression(entered).evaluate()
            let x = point.value
            if !window.horizontal.contains(x) {
                let candidate = window.centered(at: CGPoint(x: x, y: window.minY + window.height / 2))
                guard candidate.horizontal.contains(x) else { throw RealFailure.precision("该点超出可显示范围") }
                window = candidate
            }
            trace.pin(point)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func copy(_ x: Double) {
        let lines = series.map { item in
            let y = display(item.function, at: x)
            return item.function.source + "  " + y
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            (["x " + (trace.typedPoint?.display ?? "≈ " + MathNumber.format(x))] + lines).joined(separator: "\n"),
            forType: .string)
    }
}

struct GraphRangeEditor: View {
    @Binding var window: GraphWindow
    @State private var limits: [String]
    @State private var message: String?
    @Environment(\.dismiss) private var dismiss

    init(window: Binding<GraphWindow>) {
        _window = window
        let w = window.wrappedValue
        _limits = State(initialValue: [w.minX, w.maxX, w.minY, w.maxY].map { String($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("坐标范围").font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(["x", "y"].indices, id: \.self) { i in
                    GridRow {
                        let name = i == 0 ? "x" : "y"
                        Text(name).font(.body.italic())
                        TextField("最小值", text: $limits[i * 2]).accessibilityLabel("\(name) 最小值")
                        Text("至")
                        TextField("最大值", text: $limits[i * 2 + 1]).accessibilityLabel("\(name) 最大值")
                    }
                }
            }
            if let message { Text(message).foregroundStyle(.red) }
            HStack {
                Text("可输入 −π、2π 或分数").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    do {
                        let values = try limits.map { try RealExpression($0).evaluate().value }
                        guard
                            let result = GraphWindow(
                                minX: values[0], maxX: values[1], minY: values[2], maxY: values[3])
                        else { throw RealFailure.domain("最大值应大于最小值，范围需在可显示精度内") }
                        window = result
                        dismiss()
                    } catch { message = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 382).padding(20)
    }
}
