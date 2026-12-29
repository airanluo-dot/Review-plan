import Foundation

/// A portable display item, independent of file names, private drafts, URLs
/// and device scale. Examples: \plot{sin(x);cos(x)} or the fully styled form.
public struct FunctionPlot: Equatable, Sendable {
    public static let limit = 8
    public var window: GraphWindow
    public var curves: [GraphCurve]
    public var parameters: [String: Double]

    public init(window: GraphWindow = .standard, curves: [GraphCurve], parameters: [String: Double] = [:]) {
        self.window = window
        self.curves = curves
        self.parameters = parameters
    }

    public init(source: String) throws {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = RealFailure.syntax(1, "请检查函数图的范围、参数或样式")
        guard text.utf8.count <= 16_384, text.hasPrefix("\\plot{"), text.hasSuffix("}") else { throw invalid }
        var window: GraphWindow?
        var curves = [GraphCurve]()
        var parameters = [String: Double]()
        let body = text.dropFirst(6).dropLast()
        for part in body.split(separator: ";", omittingEmptySubsequences: false) {
            let item = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if item.hasPrefix("view=") {
                let fields = item.dropFirst(5).split(separator: ",", omittingEmptySubsequences: false)
                let values = fields.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                guard fields.count == 4, values.count == 4, window == nil,
                    let value = GraphWindow(minX: values[0], maxX: values[1], minY: values[2], maxY: values[3])
                else { throw invalid }
                window = value
            } else if item.hasPrefix("param ") {
                let fields = item.dropFirst(6).split(separator: "=", omittingEmptySubsequences: false)
                guard fields.count == 2, let v = Double(fields[1]), v.isFinite, abs(v) <= 1e6,
                    parameters.updateValue(v, forKey: String(fields[0])) == nil
                else { throw invalid }
            } else {
                guard curves.count < Self.limit else { throw RealFailure.syntax(1, "同一函数图最多 8 条曲线") }
                var style = CurveStyle(color: CurveColor.allCases[curves.count])
                var expression = item
                if let index = item.firstIndex(of: ":") {
                    let fields = item[..<index].split(separator: ",", omittingEmptySubsequences: false).map(
                        String.init)
                    guard fields.count == 4, let color = CurveColor(rawValue: fields[0]),
                        let stroke = CurveStroke(rawValue: fields[1]), let thickness = Double(fields[2]),
                        ["0", "1"].contains(fields[3])
                    else { throw invalid }
                    style = CurveStyle(
                        color: color, stroke: stroke, thickness: thickness, visible: fields[3] == "1")
                    expression = String(item[item.index(after: index)...])
                }
                curves.append(GraphCurve(expression, style: style))
            }
        }
        self.init(window: window ?? .standard, curves: curves, parameters: parameters)
        _ = try series()
    }

    public func series() throws -> [PlotSeries] {
        guard (1...Self.limit).contains(curves.count) else { throw RealFailure.syntax(1, "请保留 1 至 8 条曲线") }
        var result = [PlotSeries]()
        var used = Set<String>()
        for curve in curves {
            guard (0.5...5).contains(curve.style.thickness), curve.source.utf8.count <= 1024,
                !curve.source.contains(where: \.isNewline)
            else { throw RealFailure.syntax(1, "单条函数应在一行内，最长 1024 字节，线宽为 0.5 至 5") }
            let expression = try RealExpression(curve.source)
            used.formUnion(expression.parameters)
            result.append(PlotSeries(try expression.bind(parameters), style: curve.style))
        }
        guard used == Set(parameters.keys), parameters.values.allSatisfy({ $0.isFinite && abs($0) <= 1e6 }) else {
            throw RealFailure.syntax(1, "请核对未使用或超出范围的参数")
        }
        return result
    }

    /// Saving a private draft can retain hidden curves. Sharing and clipboard
    /// exclude them and any parameters unique to them by default.
    public func source(includingHidden: Bool = false) throws -> String {
        let selected = curves.filter { includingHidden || $0.style.visible }
        guard !selected.isEmpty else { throw RealFailure.syntax(1, "请先显示至少一条曲线") }
        let keys = try Set(selected.flatMap { try RealExpression($0.source).parameters })
        let active = parameters.filter { keys.contains($0.key) }
        _ = try FunctionPlot(window: window, curves: selected, parameters: active).series()
        var fields = ["view=\(window.minX),\(window.maxX),\(window.minY),\(window.maxY)"]
        for key in keys.sorted() {
            if let value = active[key] { fields.append("param \(key)=\(value)") }
        }
        for curve in selected {
            let s = curve.style
            fields.append(
                "\(s.color.rawValue),\(s.stroke.rawValue),\(s.thickness),\(s.visible ? 1 : 0):\(curve.source)")
        }
        return "\\plot{" + fields.joined(separator: ";") + "}"
    }

    var visibleParameterLabels: [String] {
        guard !parameters.isEmpty else { return [] }
        let names = Set(
            curves.filter(\.style.visible).flatMap { (try? RealExpression($0.source).parameters) ?? [] })
        return names.sorted().compactMap { name in
            parameters[name].map { "\(name) = \(MathNumber.format($0, precision: 15))" }
        }
    }

    public var accessibilityLabel: String {
        let lines = curves.filter(\.style.visible).map {
            $0.style.color.name + $0.style.stroke.name + "，y = " + $0.source
        }
        let parameters = visibleParameterLabels
        return
            (["函数图", "横坐标 \(window.minX) 至 \(window.maxX)", "纵坐标 \(window.minY) 至 \(window.maxY)"]
            + lines + parameters).joined(separator: "，")
    }
}

/// A long expression can wrap on the following TextKit lines, including
/// across a PDF page boundary. Only short labels belong inside the chart.
struct PlotLegend {
    let labels: [String]
    let parameters: [String]
    let captions: [String]

    init(plot: FunctionPlot, frame: PlotFrame, preview: Bool) {
        guard !preview else { labels = []; parameters = []; captions = []; return }
        let maximum = max(8, Int((frame.size.width - 44) / 7))
        var captions = [String]()
        self.labels = frame.layers.enumerated().map { index, line -> String in
            let source = line.series.function.source
            if source.count <= maximum { return source }
            let name = "f\(index+1)"
            captions.append(name + " = " + source)
            return name + " · " + source.prefix(max(1, maximum - 9)) + "…"
        }
        var parameterRows = [String]()
        for value in plot.visibleParameterLabels {
            if let last = parameterRows.last, last.count + value.count + 4 <= maximum {
                parameterRows[parameterRows.count - 1] = last + "    " + value
            } else {
                parameterRows.append(value)
            }
        }
        if frame.layers.contains(where: \.incomplete) {
            captions.append("取样不足，部分曲线未绘制。请在函数图中缩小范围核对。")
        }
        parameters = parameterRows
        self.captions = captions
    }
}
