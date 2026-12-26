import Foundation

/// Positions use a flipped coordinate system (the top left of the view is zero).
/// Screen = world × scale + translation, all quantities expressed in points.
public struct CanvasViewport: Equatable, Codable, Sendable {
    public private(set) var scale: CGFloat = 1
    public private(set) var translation = CGPoint(x: 24, y: 24)
    static let scaleRange: ClosedRange<CGFloat> = 0.0000001...8
    static let manualMinimum: CGFloat = 0.02
    static let coordinateLimit: CGFloat = 100_000_000

    public init() {}

    public func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - translation.x) / scale, y: (point.y - translation.y) / scale)
    }

    public func screen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scale + translation.x, y: point.y * scale + translation.y)
    }

    public func world(_ rect: CGRect) -> CGRect {
        CGRect(origin: world(rect.origin), size: CGSize(width: rect.width / scale, height: rect.height / scale))
    }

    public func screen(_ rect: CGRect) -> CGRect {
        CGRect(origin: screen(rect.origin), size: CGSize(width: rect.width * scale, height: rect.height * scale))
    }

    public mutating func pan(by delta: CGSize) {
        setTranslation(CGPoint(x: translation.x + delta.width, y: translation.y + delta.height))
    }

    public mutating func zoom(factor: CGFloat, at point: CGPoint) {
        guard factor.isFinite, factor > 0, point.x.isFinite, point.y.isFinite else { return }
        let anchor = world(point)
        let minimum = min(scale, Self.manualMinimum)
        scale = min(Self.scaleRange.upperBound, max(minimum, scale * factor))
        setTranslation(CGPoint(x: point.x - anchor.x * scale, y: point.y - anchor.y * scale))
    }

    /// Very small scales are useful here for finding widely separated objects.
    public mutating func fit(_ rect: CGRect, in size: CGSize, margin: CGFloat = 24, maximum: CGFloat = 1) {
        guard rect.width > 0, rect.height > 0, size.width > 0, size.height > 0,
            rect.midX.isFinite, rect.midY.isFinite, size.width.isFinite, size.height.isFinite,
            maximum > 0, margin.isFinite
        else { return }
        let availableWidth = max(1, size.width - margin * 2)
        let availableHeight = max(1, size.height - margin * 2)
        let ratio = min(availableWidth / rect.width, availableHeight / rect.height)
        scale = min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, min(ratio, maximum)))
        setTranslation(CGPoint(x: size.width / 2 - rect.midX * scale, y: size.height / 2 - rect.midY * scale))
    }

    private mutating func setTranslation(_ target: CGPoint) {
        guard target.x.isFinite, target.y.isFinite else { return }
        let limit = Self.coordinateLimit * Self.scaleRange.upperBound + 100_000
        translation = CGPoint(x: min(limit, max(-limit, target.x)), y: min(limit, max(-limit, target.y)))
    }

    public init(from decoder: Decoder) throws {
        try decoder.checkCanvasFields(["scale", "translation"])
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let scale = try box.decode(CGFloat.self, forKey: .scale)
        let translation = try box.decode(CGPoint.self, forKey: .translation)
        setTranslation(translation)
        guard Self.scaleRange.contains(scale), self.translation == translation else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "画布视口或缩放比例无效。"))
        }
        self.scale = scale
    }
}
