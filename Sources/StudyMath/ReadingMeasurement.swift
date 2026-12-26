#if os(macOS)
import AppKit

/// SwiftUI may propose zero, infinite and several finite widths in one pass.
/// Probe a detached text system. Resizing a *visible* scroll view, changing its
/// scrollers, or editing its text while SwiftUI asks for a size creates another
/// layout invalidation and can prevent the window's event loop from going idle.
@MainActor
final class ReadingMeasurement {
    struct Metrics {
        let total: CGSize
        let document: CGSize
        let container: CGSize
        let showsGuide: Bool
        let scrolls: Bool
    }

    static let guideHeight: CGFloat = 24
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)
    private var cached: [CGFloat: Metrics] = [:]
    private var limit: CGFloat?
    private var columns: [ReadingPage.Column] = []
    private var maximumWidth: CGFloat = 0

    init() {
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    func replace(with page: ReadingPage) {
        limit = nil
        columns = page.columns
        maximumWidth = page.widestFormula
        storage.setAttributedString(page.attributed)
        invalidate()
    }

    func invalidate() { cached.removeAll(keepingCapacity: true) }

    func size(width: CGFloat, em: CGFloat, maximumHeight: CGFloat?, preview: Bool) -> Metrics {
        if let result = cached[width] { return result }
        let fullWidth = max(width, maximumWidth)
        let overflows = fullWidth > width
        let constraint = overflows ? width : nil
        if limit != constraint {
            limit = constraint
            applyMargins(to: storage, limit: limit, offset: 0)
        }
        let limitHeight = max(1, maximumHeight ?? .greatestFiniteMagnitude)
        let available = CGSize(width: fullWidth, height: limitHeight)
        if container.size != available { container.size = available }
        manager.ensureLayout(for: container)
        let height = ceil(max(em, manager.usedRect(for: container).maxY)) + 1
        let cut =
            maximumHeight != nil
            && (height > limitHeight || NSMaxRange(manager.glyphRange(for: container)) < manager.numberOfGlyphs)
        let showsGuide = (overflows || cut) && limitHeight > Self.guideHeight
        let reserve: CGFloat = showsGuide ? Self.guideHeight : 0
        let document = CGSize(width: fullWidth, height: cut ? limitHeight : min(height + reserve, limitHeight))
        let scrolls = overflows && !preview
        let bar = scrolls ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let metrics = Metrics(
            total: CGSize(width: width, height: document.height + bar),
            document: document,
            container: CGSize(width: fullWidth, height: limitHeight - reserve),
            showsGuide: showsGuide, scrolls: scrolls
        )
        if cached.count >= 4 { invalidate() }
        cached[width] = metrics
        return metrics
    }

    /// Keep the same margins in the detached probe and the committed view.
    func applyMargins(to target: NSTextStorage, limit: CGFloat?, offset: CGFloat) {
        let extent = maximumWidth - (limit ?? maximumWidth)
        let progress = extent > 0 ? offset / extent : 0
        target.beginEditing()
        defer { target.endEditing() }
        for column in columns {
            guard let style = column.style.mutableCopy() as? NSMutableParagraphStyle else { continue }
            if let limit {
                let width = max(column.minimum, limit)
                let shift = (maximumWidth - width) * progress
                style.firstLineHeadIndent += shift
                style.headIndent += shift
                style.tailIndent = shift + width
            }
            target.addAttribute(.paragraphStyle, value: style, range: column.range)
        }
    }
}
#endif
