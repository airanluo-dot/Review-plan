#if os(macOS)
import AppKit

final class ReadingScroll: NSScrollView {
    let reader = ReadingTextView(usingTextLayoutManager: false)
    var overflowHint: String? {
        didSet { if overflowHint != oldValue { invalidateMeasurement() } }
    }
    var maximumHeight: CGFloat? {
        didSet { if maximumHeight != oldValue { invalidateMeasurement() } }
    }
    private let probe = ReadingMeasurement()
    private var committedWidth: CGFloat?
    private var committing = false
    private var source: String?
    private var start = MathPosition()
    private var query = ""
    private var em: CGFloat = 0
    private var plotPreviewHeight: CGFloat?
    private var minimumWidth: CGFloat = 0
    private var constrainedWidth: CGFloat?
    private var offset: CGFloat = 0
    private var adjustingColumns = false
    private let guide = NSTextField(labelWithString: "")
    private let guideHeight = ReadingMeasurement.guideHeight

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        borderType = .noBorder
        drawsBackground = false
        hasVerticalScroller = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        reader.drawsBackground = false
        reader.isEditable = false
        reader.isSelectable = true
        reader.isRichText = true
        reader.isVerticallyResizable = false
        reader.isHorizontallyResizable = false
        reader.isAutomaticLinkDetectionEnabled = false
        reader.textContainerInset = .zero
        reader.textContainer?.lineFragmentPadding = 0
        reader.textContainer?.widthTracksTextView = false
        reader.textContainer?.heightTracksTextView = false
        reader.setAccessibilityLabel("学习正文")
        documentView = reader
        guide.isHidden = true
        guide.font = .systemFont(ofSize: 12, weight: .medium)
        guide.textColor = .secondaryLabelColor
        guide.alignment = .center
        guide.lineBreakMode = .byTruncatingTail
        reader.addSubview(guide)
    }

    required init?(coder: NSCoder) { nil }

    func update(
        markdown: String, size: CGFloat, highlight: String = "", origin: MathPosition = .init(),
        onLink: ((String) -> Void)?
    ) {
        let enabled = onLink != nil
        let changed = (reader.onLink != nil) != enabled
        reader.onLink = onLink
        let plotHeight = maximumHeight.flatMap { markdown.contains("\\plot{") ? $0.rounded(.down) : nil }
        let needsPage =
            changed || source != markdown || em != size || start != origin || plotHeight != plotPreviewHeight
        if needsPage || query != highlight {
            query = highlight
            if !needsPage { reader.highlight(query) }
        }
        guard needsPage else { return }
        plotPreviewHeight = plotHeight
        let page = ReadingPage(
            markdown: markdown, size: size, linksEnabled: enabled, origin: origin, previewHeight: plotHeight)
        let previous = reader.selectedRange()
        let sameText = source == markdown && start == origin
        start = origin
        source = markdown
        em = size
        minimumWidth = page.widestFormula
        probe.replace(with: page)
        committedWidth = nil
        constrainedWidth = nil
        reader.setAccessibilityHelp(
            overflowHint
                ?? (minimumWidth > 0
                    ? "选择公式后按 Command C 复制源文。长公式可用 Option Page Up 和 Option Page Down 横向滚动。"
                    : nil))
        reader.links = page.links
        reader.textStorage?.setAttributedString(page.attributed)
        reader.highlight(query)
        if sameText, NSMaxRange(previous) <= page.attributed.length {
            reader.setSelectedRange(previous)
        } else {
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            reader.scroll(.zero)
        }
        invalidateMeasurement()
    }

    private func invalidateMeasurement() {
        probe.invalidate()
        committedWidth = nil
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    func preferredSize(width proposal: CGFloat?) -> CGSize {
        guard let width = proposal, width.isFinite, width <= 1_000_000 else {
            return preferredSize(width: 480)
        }
        guard width > 1 else {
            return CGSize(width: max(0, width), height: min(maximumHeight ?? .greatestFiniteMagnitude, em + 1))
        }
        return probe.size(width: width, em: em, maximumHeight: maximumHeight, preview: overflowHint != nil).total
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        guard source != nil, !committing, width.isFinite, width > 1, committedWidth != width else { return }
        _ = measure(width: width)
    }

    /// Commit the final width only. Tests can also stage a real AppKit frame
    /// by calling this after obtaining a detached size proposal.
    @discardableResult
    func measure(width: CGFloat) -> CGSize {
        guard !committing, width.isFinite, width > 1, let container = reader.textContainer else {
            return preferredSize(width: width)
        }
        let metrics = probe.size(width: width, em: em, maximumHeight: maximumHeight, preview: overflowHint != nil)
        guard committedWidth != width else { return metrics.total }
        committing = true
        defer { committing = false }
        committedWidth = width
        let overflows = metrics.document.width > width
        let needsScroll = metrics.scrolls
        // An equation is an indivisible attachment. A persistent native
        // horizontal scroller makes its hidden continuation discoverable even
        // on systems where overlay scrollbars disappear between gestures.
        if hasHorizontalScroller != needsScroll {
            if needsScroll {
                scrollerStyle = .legacy
                autohidesScrollers = false
            }
            hasHorizontalScroller = needsScroll
            reader.setAccessibilityCustomActions(
                needsScroll
                    ? [
                        NSAccessibilityCustomAction(name: "向右查看公式") { [weak reader] in
                            reader?.panFormula(by: 1) ?? false
                        },
                        NSAccessibilityCustomAction(name: "向左查看公式") { [weak reader] in
                            reader?.panFormula(by: -1) ?? false
                        },
                    ] : nil)
        }
        // Restrict only prose to the viewport. A single wide equation must
        // never force an entire study block into one extremely long line.
        let limit = overflows ? width : nil
        if constrainedWidth != limit {
            constrainedWidth = limit
            alignColumns(to: documentVisibleRect.minX)
        }
        guide.isHidden = !metrics.showsGuide
        if container.size != metrics.container { container.size = metrics.container }
        if reader.frame.size != metrics.document { reader.setFrameSize(metrics.document) }
        positionGuide()
        return metrics.total
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard constrainedWidth != nil, !adjustingColumns,
            abs(clipView.bounds.minX - offset) > 0.01
        else { return }
        alignColumns(to: clipView.bounds.minX)
    }

    // All paragraphs share one selectable TextKit document. Shift margins
    // with the clip view so only overwide equations actually move. A narrower
    // equation travels proportionally and reaches its last glyph at the end.
    private func alignColumns(to proposed: CGFloat) {
        guard !adjustingColumns, let storage = reader.textStorage else { return }
        adjustingColumns = true
        defer { adjustingColumns = false }
        let extent = minimumWidth - (constrainedWidth ?? minimumWidth)
        offset = min(max(0, proposed), extent)
        probe.applyMargins(to: storage, limit: constrainedWidth, offset: offset)
        if !query.isEmpty { reader.highlight(query) }
        positionGuide()
    }

    private func positionGuide() {
        guard !guide.isHidden else { return }
        let width = constrainedWidth ?? reader.bounds.width
        let direction =
            offset <= 0.5
            ? "→  向右滚动查看完整公式"
            : offset + width >= minimumWidth - 0.5 ? "←  向左滚动返回公式开头" : "↔  横向滚动查看完整公式"
        let message = overflowHint ?? direction
        if guide.stringValue != message { guide.stringValue = message }
        let top = reader.isFlipped ? reader.bounds.maxY - guideHeight : 0
        guide.frame = NSRect(x: offset, y: top + 3, width: width, height: guideHeight - 4)
    }

    // Only consume a horizontal gesture when an equation actually overflows.
    override func scrollWheel(with event: NSEvent) {
        if hasHorizontalScroller && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}
#endif
