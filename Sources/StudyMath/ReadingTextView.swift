#if os(macOS)
import AppKit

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
        return pboard.setString(
            ranges.map { Self.plainText(storage, in: $0) }.joined(separator: "\n"), forType: .string)
    }

    static func plainText(_ storage: NSAttributedString, in range: NSRange) -> String {
        var text = ""
        storage.enumerateAttributes(in: range) { attrs, span, _ in
            if let source = attrs[.mathSource] as? String {
                text += source
            } else {
                text += (storage.string as NSString).substring(with: span)
            }
        }
        return text
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let position = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if let source = nearestFormula(position) {
            let item = NSMenuItem(
                title: source.contains("\\plot{") ? "复制函数图源文" : "复制公式源文", action: #selector(copyFormula(_:)),
                keyEquivalent: "")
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
                !source.isEmpty
            {
                return source
            }
        }
        return nil
    }

    @objc private func copyFormula(_ item: NSMenuItem) {
        guard let source = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
    }

    @discardableResult
    func panFormula(by direction: CGFloat) -> Bool {
        guard let scroll = enclosingScrollView, scroll.hasHorizontalScroller else { return false }
        let visible = scroll.documentVisibleRect
        let shift = visible.width * 0.8 * direction
        let x = min(max(0, frame.width - visible.width), max(0, visible.minX + shift))
        guard abs(visible.minX - x) > 0.01 else { return false }
        scroll.contentView.scroll(to: NSPoint(x: x, y: visible.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 116 || event.keyCode == 121), event.modifierFlags.contains(.option),
            enclosingScrollView?.hasHorizontalScroller == true
        {
            panFormula(by: event.keyCode == 116 ? -1 : 1)
            return
        }
        let selection = selectedRange()
        if event.keyCode == 36 || event.keyCode == 76,
            let storage = textStorage, selection.location < storage.length
        {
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
