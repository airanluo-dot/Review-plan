import Foundation

/// The horizontal and vertical scales are independent. Normalized view positions
/// start at top left, so pointer, zoom and drawing use the same transform.
public struct GraphWindow: Hashable, Sendable {
    public let minX: Double
    public let maxX: Double
    public let minY: Double
    public let maxY: Double
    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var horizontal: ClosedRange<Double> { minX...maxX }
    public var vertical: ClosedRange<Double> { minY...maxY }
    public static let standard = Self(minX: -8, maxX: 8, minY: -5, maxY: 5)!

    public init?(minX: Double, maxX: Double, minY: Double, maxY: Double) {
        func valid(_ lo: Double, _ hi: Double) -> Bool {
            lo.isFinite && hi.isFinite && max(abs(lo), abs(hi)) <= 1e12
                && hi - lo >= max(1e-10, max(lo.ulp, hi.ulp) * 32_768)
        }
        guard valid(minX, maxX), valid(minY, maxY) else { return nil }
        self.minX = minX
        self.maxX = maxX
        self.minY = minY
        self.maxY = maxY
    }

    public func coordinates(at unit: CGPoint) -> CGPoint {
        CGPoint(x: minX + unit.x * width, y: maxY - unit.y * height)
    }

    public func position(of point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - minX) / width, y: (maxY - point.y) / height)
    }

    public func zoom(x: Double, y: Double, around anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> Self {
        guard x.isFinite, y.isFinite, x > 0, y > 0, anchor.x.isFinite, anchor.y.isFinite else { return self }
        let point = coordinates(at: anchor)
        return Self(
            minX: point.x - width * anchor.x / x, maxX: point.x + width * (1 - anchor.x) / x,
            minY: point.y - height * (1 - anchor.y) / y, maxY: point.y + height * anchor.y / y) ?? self
    }

    public func panned(by unitDelta: CGSize) -> Self {
        let dx = -unitDelta.width * width, dy = unitDelta.height * height
        return Self(minX: minX + dx, maxX: maxX + dx, minY: minY + dy, maxY: maxY + dy) ?? self
    }

    public func centered(at point: CGPoint) -> Self {
        Self(
            minX: point.x - width / 2, maxX: point.x + width / 2, minY: point.y - height / 2,
            maxY: point.y + height / 2) ?? self
    }

    static func ticks(_ interval: ClosedRange<Double>, count: Int) -> [Double] {
        let raw = (interval.upperBound - interval.lowerBound) / Double(max(2, min(40, count)))
        let magnitude = pow(10, floor(log10(raw)))
        let unit = raw / magnitude
        let step = (unit <= 1 ? 1 : unit <= 2 ? 2 : unit <= 5 ? 5 : 10) * magnitude
        guard let start = Int(exactly: ceil(interval.lowerBound / step)),
            let end = Int(exactly: floor(interval.upperBound / step)), start <= end, end - start <= 64
        else { return [] }
        return (start...end).map { Double($0) * step }
    }
}

public enum CurveColor: String, Sendable, CaseIterable {
    case blue, orange, green, purple, pink, teal, red, indigo

    public var name: String {
        switch self {
        case .blue: return "蓝色"
        case .orange: return "橙色"
        case .green: return "绿色"
        case .purple: return "紫色"
        case .pink: return "粉红"
        case .teal: return "青色"
        case .red: return "红色"
        case .indigo: return "靛蓝"
        }
    }
}

public enum CurveStroke: String, Sendable, CaseIterable {
    case solid, dash, dot
    public var name: String {
        switch self {
        case .solid: return "实线"
        case .dash: return "虚线"
        case .dot: return "点线"
        }
    }
}

public struct CurveStyle: Hashable, Sendable {
    public var color: CurveColor
    public var stroke: CurveStroke
    public var thickness: Double
    public var visible: Bool

    public init(
        color: CurveColor = .blue, stroke: CurveStroke = .solid, thickness: Double = 2, visible: Bool = true
    ) {
        self.color = color
        self.stroke = stroke
        self.thickness = thickness
        self.visible = visible
    }
}

public struct GraphCurve: Hashable, Sendable {
    public var source: String
    public var style: CurveStyle
    public init(_ source: String, style: CurveStyle = .init()) {
        self.source = source
        self.style = style
    }
}

public struct PlotSeries: Sendable, Equatable {
    public let function: BoundFunction
    public let style: CurveStyle
    public init(_ function: BoundFunction, style: CurveStyle) {
        self.function = function
        self.style = style
    }
}
