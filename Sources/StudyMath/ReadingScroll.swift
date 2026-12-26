#if os(macOS)
import AppKit

final class ReadingScroll: NSScrollView {
    let reader = ReadingTextView(usingTextLayoutManager: false)
    private var source: String?
    private var start = MathPosition()
    private var query = ""
    private var em: CGFloat = 0
    private var minimumWidth: CGFloat = 0
    private var columns: [ReadingPage.Column] = []
    private var constrainedWidth: CGFloat?
    private var offset: CGFloat = 0
    private var adjustingColumns = false
    private let guide = NSTextField(labelWithString: "")
    private let guideHeight: CGFloat = 24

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

    func update(markdown: String, size: CGFloat, highlight: String = "", origin: MathPosition = .init(), onLink: ((String) -> Void)?) {
        let enabled = onLink != nil
        let changed = (reader.onLink != nil) != enabled
        reader.onLink = onLink
        let needsPage = changed || source != markdown || em != size || start != origin
        if needsPage || query != highlight {
            query = highlight
            if !needsPage { reader.highlight(query) }
        }
        guard needsPage else { return }
        let page = ReadingPage(markdown: markdown, size: size, linksEnabled: enabled, origin: origin)
        let previous = reader.selectedRange()
        let sameText = source == markdown && start == origin
        start = origin
        source = markdown
        em = size
        minimumWidth = page.widestFormula
        columns = page.columns
        constrainedWidth = nil
        reader.setAccessibilityHelp(minimumWidth > 0
            ? "选择公式后按 Command C 复制源文。长公式可用 Option Page Up 和 Option Page Down 横向滚动。"
            : nil)
        reader.links = page.links
        reader.textStorage?.setAttributedString(page.attributed)
        reader.highlight(query)
        if sameText, NSMaxRange(previous) <= page.attributed.length {
            reader.setSelectedRange(previous)
        } else {
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            reader.scroll(.zero)
        }
        reader.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
    }

    func measure(width proposal: CGFloat) -> CGSize {
        let width = proposal.isFinite ? max(1, proposal) : 480
        guard let container = reader.textContainer, let manager = reader.layoutManager else {
            return CGSize(width: width, height: em)
        }
        let fullWidth = max(width, minimumWidth)
        let needsScroll = fullWidth > width
        // An equation is an indivisible attachment. A persistent native
        // horizontal scroller makes its hidden continuation discoverable even
        // on systems where overlay scrollbars disappear between gestures.
        if hasHorizontalScroller != needsScroll {
            if needsScroll {
                scrollerStyle = .legacy
                autohidesScrollers = false
            }
            hasHorizontalScroller = needsScroll
            guide.isHidden = !needsScroll
            reader.setAccessibilityCustomActions(needsScroll ? [
                NSAccessibilityCustomAction(name: "向右查看公式") { [weak reader] in reader?.panFormula(by: 1) ?? false },
                NSAccessibilityCustomAction(name: "向左查看公式") { [weak reader] in reader?.panFormula(by: -1) ?? false }
            ] : nil)
        }
        // Restrict only prose to the viewport. A single wide equation must
        // never force an entire study block into one extremely long line.
        let limit = needsScroll ? width : nil
        if constrainedWidth != limit {
            constrainedWidth = limit
            alignColumns(to: documentVisibleRect.minX)
        }
        if container.containerSize.width != fullWidth {
            container.containerSize = NSSize(width: fullWidth, height: .greatestFiniteMagnitude)
        }
        manager.ensureLayout(for: container)
        let height = ceil(max(em, manager.usedRect(for: container).maxY)) + 1
        let size = NSSize(width: fullWidth, height: height + (needsScroll ? guideHeight : 0))
        if reader.frame.size != size { reader.setFrameSize(size) }
        positionGuide()
        let scrollerHeight = needsScroll ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle) : 0
        return NSSize(width: width, height: size.height + scrollerHeight)
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard constrainedWidth != nil, !adjustingColumns,
              abs(clipView.bounds.minX - offset) > 0.01 else { return }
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
        let progress = extent > 0 ? offset / extent : 0
        storage.beginEditing()
        for column in columns {
            guard let style = column.style.mutableCopy() as? NSMutableParagraphStyle else { continue }
            if let width = constrainedWidth {
                let columnWidth = max(column.minimum, width)
                let shift = (minimumWidth - columnWidth) * progress
                style.firstLineHeadIndent += shift
                style.headIndent += shift
                style.tailIndent = shift + columnWidth
            }
            storage.addAttribute(.paragraphStyle, value: style, range: column.range)
        }
        storage.endEditing()
        if !query.isEmpty { reader.highlight(query) }
        positionGuide()
    }

    private func positionGuide() {
        guard let width = constrainedWidth else { return }
        let direction = offset <= 0.5 ? "→  向右滚动查看完整公式"
            : offset + width >= minimumWidth - 0.5 ? "←  向左滚动返回公式开头" : "↔  横向滚动查看完整公式"
        if guide.stringValue != direction { guide.stringValue = direction }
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
