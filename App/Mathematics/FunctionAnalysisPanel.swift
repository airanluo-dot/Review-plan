import StudyMath
import SwiftUI

private struct MathScanResult: Sendable {
    let primary: FunctionAnalysis
    let comparisons: [Pair]

    struct Pair: Sendable {
        let index: Int
        let result: FunctionAnalysis
    }

    init(series: [PlotSeries], selected: Int, interval: ClosedRange<Double>) throws {
        guard series.indices.contains(selected) else { throw RealFailure.unsupported("请选择可见的函数") }
        let function = series[selected].function
        primary = try FunctionAnalysis.scan(function, in: interval)
        var others = [Pair]()
        for (i, line) in series.enumerated() where i != selected {
            try Task.checkCancellation()
            let result = try FunctionAnalysis.scan(function, against: line.function, in: interval)
            others.append(Pair(index: i, result: result))
        }
        comparisons = others
    }
}

struct FunctionAnalysisPanel: View {
    let series: [PlotSeries]
    let interval: ClosedRange<Double>
    let locate: (Double, Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = 0
    @State private var report: MathScanResult?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("函数分析").font(.title2.weight(.semibold))
                Spacer()
                Picker("分析函数", selection: $selected) {
                    ForEach(series.indices, id: \.self) { i in
                        Text("\(i+1) · \(series[i].function.source)").tag(i)
                    }
                }.frame(maxWidth: 345)
            }
            Text("数值搜索范围  [\(MathNumber.format(interval.lowerBound)), \(MathNumber.format(interval.upperBound))]")
                .font(.callout.monospacedDigit()).textSelection(.enabled)
            Text("解析解覆盖完整实数定义域。带 ≈ 的取样和候选点仅供核对，可能遗漏窄区间、相切或高频变化。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let report, series.indices.contains(selected) {
                        facts(report.primary)
                        Text("零点").font(.headline)
                        solutions(report.primary, intersection: false)
                        Divider()
                        Text("区间内部的极值候选").font(.headline)
                        if report.primary.extrema.isEmpty {
                            Text("本次未检出稳定的内部极值。").foregroundStyle(.secondary)
                        } else {
                            let points = report.primary.extrema
                            ForEach(points.indices, id: \.self) { i in
                                let p = points[i]
                                coordinate(p.kind.rawValue, x: p.x, y: p.y, exact: nil)
                            }
                        }
                        if !report.comparisons.isEmpty {
                            Divider()
                            Text("与其他可见函数的交点").font(.headline)
                            ForEach(report.comparisons, id: \.index) { pair in
                                if series.indices.contains(pair.index) {
                                    HStack {
                                        MathCurveMark(style: series[pair.index].style)
                                        Text(series[pair.index].function.source).font(.body.monospaced())
                                            .textSelection(.enabled)
                                    }
                                    solutions(pair.result, intersection: true)
                                }
                            }
                        }
                    } else if let message {
                        Text(message).foregroundStyle(.secondary)
                    } else {
                        ProgressView("正在分析…").controlSize(.small)
                    }
                }.padding(.trailing, 8)
            }
            Divider()
            HStack {
                Text("点「定位」可回到图像并固定横坐标。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 500, idealWidth: 615, maxWidth: 860, minHeight: 390, idealHeight: 550, maxHeight: 740)
        .task(id: selected) { await analyze() }
    }

    @ViewBuilder private func facts(_ analysis: FunctionAnalysis) -> some View {
        let info = analysis.profile
        MathFact(label: "定义域", detail: info.domain ?? "无法可靠确定完整定义域")
        MathFact(label: "值域", detail: info.range ?? "无法可靠确定完整值域")
        if let range = analysis.observed {
            MathFact(
                label: "采样最小与最大",
                detail: "≈ \(MathNumber.format(range.lowerBound)) 至 \(MathNumber.format(range.upperBound))")
        }
        MathFact(label: "渐近线", detail: info.asymptotes.isEmpty ? "未确定渐近线" : info.asymptotes.joined(separator: "，"))
        let breaks = info.breaks.filter { $0.kind != .boundary }
        if breaks.isEmpty {
            MathFact(label: "间断点", detail: info.completeBreaks ? "范围内未发现间断" : "无法可靠确定完整间断点集")
        } else {
            ForEach(breaks.prefix(64).indices, id: \.self) { i in
                let boundary = breaks[i]
                let suffix = boundary.limit.map { "，极限 ≈ " + MathNumber.format($0) } ?? ""
                MathFact(
                    label: boundary.kind.rawValue,
                    detail: "x " + (boundary.label.hasPrefix("≈") ? "" : "= ") + boundary.label + suffix)
            }
            if breaks.count > 64 { Text("仅列出前 64 处。请缩小范围查看。").foregroundStyle(.secondary) }
        }
        if analysis.truncated { Label("变化过密，已限制搜索结果。", systemImage: "exclamationmark.triangle") }
        Divider()
    }

    @ViewBuilder private func solutions(_ result: FunctionAnalysis, intersection: Bool) -> some View {
        switch result.solutions {
        case .finite(let roots):
            ForEach(roots.indices, id: \.self) { i in
                let root = roots[i]
                let y = intersection ? series[selected].function.sample(root.value) : 0
                coordinate(intersection ? "交点" : "零点", x: root.value, y: y, exact: root.display)
            }
        case .infinite, .none:
            Text(result.solutions.display).textSelection(.enabled)
        case .periodic, .undetermined:
            if case .periodic = result.solutions { Text(result.solutions.display).textSelection(.enabled) }
            if result.nearZeros.isEmpty && result.solutions == .undetermined {
                Text("有限采样未找到可靠候选，无法断言无解。").foregroundStyle(.secondary)
            } else {
                ForEach(result.nearZeros.indices, id: \.self) { i in
                    let x = result.nearZeros[i]
                    coordinate(
                        intersection ? "交点候选" : "零点候选", x: x,
                        y: intersection ? series[selected].function.sample(x) : 0, exact: nil)
                }
            }
        }
    }

    private func coordinate(_ label: String, x: Double, y: Double?, exact: String?) -> some View {
        let left = exact.map { "x = " + $0 } ?? "x ≈ " + MathNumber.format(x)
        let right = y.map { "，y ≈ " + MathNumber.format($0) } ?? "，纵坐标无法可靠确定"
        return HStack {
            MathFact(label: label, detail: left + right)
            Spacer()
            if let y, abs(x) < 1e12 && abs(y) < 1e12 {
                Button("定位") { locate(x, y) }.buttonStyle(.link)
                    .accessibilityLabel("定位到 " + left + right)
            }
        }
    }

    private func analyze() async {
        report = nil
        message = nil
        let input = series, index = selected, span = interval
        let task = Task.detached(priority: .userInitiated) {
            try MathScanResult(series: input, selected: index, interval: span)
        }
        do {
            let computed = try await withTaskCancellationHandler(
                operation: { try await task.value }, onCancel: { task.cancel() })
            try Task.checkCancellation()
            report = computed
        } catch is CancellationError {
        } catch { message = error.localizedDescription }
    }
}
