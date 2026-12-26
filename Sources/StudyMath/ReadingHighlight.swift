#if os(macOS)
import AppKit

extension ReadingTextView {
    /// Temporary TextKit attributes preserve the selection, layout, clipboard
    /// and underlying lesson. A source match highlights the whole expression.
    func highlight(_ query: String) {
        guard let storage = textStorage, let manager = layoutManager, storage.length > 0 else { return }
        let all = NSRange(location: 0, length: storage.length)
        manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        guard !term.isEmpty, !term.folding(options: options, locale: nil).isEmpty else { return }

        let color = NSColor.findHighlightColor.withAlphaComponent(0.38)
        func mark(_ range: NSRange) {
            manager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range)
        }
        let string = storage.string as NSString
        var cursor = 0
        while cursor < string.length {
            let rest = NSRange(location: cursor, length: string.length - cursor)
            let match = string.range(of: term, options: options, range: rest)
            guard match.location != NSNotFound, match.length > 0 else { break }
            if storage.attribute(.mathSource, at: match.location, effectiveRange: nil) == nil {
                mark(match)
            }
            cursor = NSMaxRange(match)
        }
        storage.enumerateAttributes(in: all) { [links] attributes, range, _ in
            let linkTarget = (attributes[.link] as? String).flatMap { links[$0] }
            if let original = (attributes[.mathSource] as? String) ?? linkTarget,
                !original.isEmpty, original.range(of: term, options: options) != nil
            {
                mark(range)
            }
        }
    }
}
#endif
