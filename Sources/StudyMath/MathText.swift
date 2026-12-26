#if os(macOS)
import AppKit
import SwiftUI

/// Native, selectable Markdown with inline and display mathematics.
/// Attachments and links never launch a URL automatically. The client must
/// resolve the supplied original target against its own validated manifest.
public struct MathText: View {
    private let markdown: String
    private let size: CGFloat
    private let onLink: ((String) -> Void)?

    public init(_ markdown: String, size: CGFloat = 17, onLink: ((String) -> Void)? = nil) {
        self.markdown = markdown
        self.size = size
        self.onLink = onLink
    }

    public var body: some View {
        ReadingView(markdown: markdown, size: size, onLink: onLink)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReadingView: NSViewRepresentable {
    let markdown: String
    let size: CGFloat
    let onLink: ((String) -> Void)?

    func makeNSView(context: Context) -> ReadingScroll {
        ReadingScroll(frame: .zero)
    }

    func updateNSView(_ nsView: ReadingScroll, context: Context) {
        nsView.update(markdown: markdown, size: size, onLink: onLink)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReadingScroll, context: Context) -> CGSize? {
        nsView.measure(width: proposal.width ?? 480)
    }
}

final class ReadingScroll: NSScrollView {
    let reader = ReadingTextView(usingTextLayoutManager: false)
    private var source: String?
    private var em: CGFloat = 0
    private var minimumWidth: CGFloat = 0
    private var columns: [ReadingPage.Column] = []
    private var constrainedWidth: CGFloat?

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
    }

    required init?(coder: NSCoder) { nil }

    func update(markdown: String, size: CGFloat, onLink: ((String) -> Void)?) {
        let enabled = onLink != nil
        let changed = (reader.onLink != nil) != enabled
        reader.onLink = onLink
        guard changed || source != markdown || em != size else { return }
        let page = ReadingPage(markdown: markdown, size: size, linksEnabled: enabled)
        let previous = reader.selectedRange()
        let sameText = source == markdown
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
        if hasHorizontalScroller != needsScroll { hasHorizontalScroller = needsScroll }
        // Restrict only prose to the viewport. A single wide equation must
        // never force an entire study block into one extremely long line.
        let limit = needsScroll ? width : nil
        if constrainedWidth != limit, let storage = reader.textStorage {
            storage.beginEditing()
            for column in columns {
                guard let style = column.style.mutableCopy() as? NSMutableParagraphStyle else { continue }
                if let limit { style.tailIndent = max(column.minimum, limit) }
                storage.addAttribute(.paragraphStyle, value: style, range: column.range)
            }
            storage.endEditing()
            constrainedWidth = limit
        }
        if container.containerSize.width != fullWidth {
            container.containerSize = NSSize(width: fullWidth, height: .greatestFiniteMagnitude)
        }
        manager.ensureLayout(for: container)
        let height = ceil(max(em, manager.usedRect(for: container).maxY)) + 1
        let size = NSSize(width: fullWidth, height: height)
        if reader.frame.size != size { reader.setFrameSize(size) }
        let scrollerHeight = needsScroll ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle) : 0
        return NSSize(width: width, height: height + scrollerHeight)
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

final class ReadingTextView: NSTextView {
    var links: [String: String] = [:]
    var onLink: ((String) -> Void)?

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let key = link as? String, let target = links[key] { onLink?(target) }
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        selectedRange().length > 0 ? [.string] : []
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let storage = textStorage else { return false }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else { return false }
        return pboard.setString(ranges.map { Self.plainText(storage, in: $0) }.joined(separator: "\n"), forType: .string)
    }

    static func plainText(_ storage: NSAttributedString, in range: NSRange) -> String {
        var text = ""
        storage.enumerateAttributes(in: range) { attrs, span, _ in
            if let source = attrs[.mathSource] as? String { text += source }
            else { text += (storage.string as NSString).substring(with: span) }
        }
        return text
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let position = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if let source = nearestFormula(position) {
            let item = NSMenuItem(title: "复制公式源文", action: #selector(copyFormula(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = source
            menu.insertItem(item, at: 0)
        }
        return menu
    }

    private func nearestFormula(_ index: Int) -> String? {
        guard let storage = textStorage else { return nil }
        for i in [index, index - 1] where i >= 0 && i < storage.length {
            if let source = storage.attribute(.mathSource, at: i, effectiveRange: nil) as? String,
               !source.isEmpty { return source }
        }
        return nil
    }

    @objc private func copyFormula(_ item: NSMenuItem) {
        guard let source = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 116 || event.keyCode == 121), event.modifierFlags.contains(.option),
           let scroll = enclosingScrollView, scroll.hasHorizontalScroller {
            let visible = scroll.documentVisibleRect
            let shift = visible.width * (event.keyCode == 116 ? -0.8 : 0.8)
            let x = min(max(0, frame.width - visible.width), max(0, visible.minX + shift))
            scroll.contentView.scroll(to: NSPoint(x: x, y: visible.minY))
            scroll.reflectScrolledClipView(scroll.contentView)
            return
        }
        let selection = selectedRange()
        if event.keyCode == 36 || event.keyCode == 76,
           let storage = textStorage, selection.location < storage.length {
            if let key = storage.attribute(.link, at: selection.location, effectiveRange: nil) as? String {
                clicked(onLink: key, at: selection.location)
                return
            }
            // Select one whole equation so standard Command-C copies its LaTeX.
            if storage.attribute(.attachment, at: selection.location, effectiveRange: nil) != nil {
                setSelectedRange(NSRange(location: selection.location, length: 1))
                return
            }
        }
        super.keyDown(with: event)
    }
}
#endif
