import Foundation

/// Screen-space label geometry, independent of painting and content access.
/// One continuous outline from the last overview symbol to the full card.
struct AtlasLabels: Sendable {
    static let overviewLimit: CGFloat = 0.42
    static let maximumSummaryWidth: CGFloat = 46
    static let spineReserve: CGFloat = 32
    private static let summaryMargin: CGFloat = 8

    /// A fitted overview must leave room for fixed-size markers even when
    /// the model card is only a fraction of a screen point. Both affine
    /// bounds of the timeline's max(0, reserve - firstColumn*scale) apply.
    static func fitLimit(outerCenter: CGFloat, viewportWidth: CGFloat, timeline: Bool) -> CGFloat {
        let available = max(1, viewportWidth / 2 - maximumSummaryWidth / 2 - summaryMargin)
        let direct = available / max(1, outerCenter)
        guard timeline && outerCenter > Chronology.firstColumn else { return direct }
        let withGutter = max(1, available - spineReserve) / (outerCenter - Chronology.firstColumn)
        return min(direct, withGutter)
    }

    let scale: CGFloat
    let detail: CGFloat
    let iconTravel: CGFloat
    let titleOpacity: CGFloat
    let stampOpacity: CGFloat
    /// Give compact nodes more space for the actual filename, keeping the
    /// entire SF Symbol and disclosure chevron visible.
    var regularInsets: CGFloat { atlasEase(scale, from: 0.66, to: 0.86) }
    var treeGap: CGFloat { (4 + regularInsets) * scale }
    var treeArrow: CGFloat { (18 + 7 * regularInsets) * scale }
    var treeInset: CGFloat { (6 + 2 * regularInsets) * scale }

    init(scale magnification: CGFloat) {
        // The graph keeps scaling. Ease text into a safe native drawing range.
        scale = magnification <= 5 ? magnification : 5 - 8 * expm1(-(magnification - 5) / 8)
        detail = atlasEase(magnification, from: Self.overviewLimit, to: 0.62)
        iconTravel = atlasEase(magnification, from: Self.overviewLimit, to: 0.54)
        titleOpacity = atlasEase(magnification, from: 0.51, to: 0.605)
        stampOpacity = atlasEase(magnification, from: 0.58, to: 0.66)
    }

    func card(at center: CGPoint, dimensions: CGSize) -> CGRect {
        let width = 22 + detail * (dimensions.width * scale - 22)
        let height = 17 + detail * (dimensions.height * scale - 17)
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    /// The final line ends at the current inner card edge. A tiny overview
    /// symbol may cover the connector, but must never make it turn back.
    var timelineInset: CGFloat {
        let width = card(at: .zero, dimensions: Chronology.cardSize).width
        return min(Chronology.cardSize.width * scale, width) * 0.5
    }

    func icon(in area: CGRect, timeline: Bool) -> CGRect {
        let button = timeline ? CGFloat(18) : 17
        let dimension = 12.25 + iconTravel * (button * scale - 12.25)
        let left = area.minX + (timeline ? 14 : 7 + 3 * regularInsets) * scale
        let compact = area.midX - dimension / 2
        return CGRect(
            x: compact + (left - compact) * iconTravel, y: area.midY - dimension / 2, width: dimension,
            height: dimension)
    }

    struct Event: Sendable {
        let card: CGRect
        let icon: CGRect
        let iconBackground: CGRect
        let title: CGRect
        let stamp: CGRect
        let titleSize: CGFloat
    }

    func event(at center: CGPoint) -> Event {
        let area = card(at: center, dimensions: Chronology.cardSize)
        let glyph = icon(in: area, timeline: true)
        let surround = glyph.insetBy(dx: -5 * scale * iconTravel, dy: -5 * scale * iconTravel)
        let textX = surround.maxX + 8 * scale
        let width = max(0, area.maxX - textX - 8 * scale)
        let baseline = max(6.5, 9.5 * scale)
        let lift = atlasEase(scale, from: 0.50, to: 0.58)
        let size = max(11.25, 13.5 * scale)
        let stampSize = max(9.5, 11.25 * scale)
        let title = CGRect(x: textX, y: center.y - baseline * lift - size / 2, width: width, height: size)
        let stamp = CGRect(x: textX, y: center.y + baseline - stampSize / 2, width: width, height: stampSize)
        return Event(card: area, icon: glyph, iconBackground: surround, title: title, stamp: stamp, titleSize: size)
    }
}
