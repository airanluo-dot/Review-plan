import AppKit
import SwiftUI

/// The sheet owns the draft and autosave. TextKit owns selection, composition and undo.
/// Give a new editing target a new SwiftUI identity, even when both strings are identical.
struct NativeEditor: NSViewRepresentable {
    @Binding var text: String
    let label: String

    func makeCoordinator() -> Coordinator { Coordinator(binding: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.backgroundColor = .textBackgroundColor

        let field = DraftTextView(usingTextLayoutManager: true)
        field.frame = scroll.contentView.bounds
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        field.autoresizingMask = [.width]
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.textContainer?.containerSize = NSSize(width: field.bounds.width, height: CGFloat.greatestFiniteMagnitude)
        field.textContainer?.widthTracksTextView = true
        field.textContainerInset = NSSize(width: 10, height: 12)
        field.font = .preferredFont(forTextStyle: .body)
        field.backgroundColor = .textBackgroundColor
        field.textColor = .textColor
        field.insertionPointColor = .textColor
        field.isRichText = false
        field.importsGraphics = false
        field.isSelectable = true
        field.isEditable = true
        field.allowsUndo = true
        field.usesFindBar = true

        // Keep Markdown delimiters, LaTeX commands and UTF-8 punctuation as entered.
        field.smartInsertDeleteEnabled = false
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticLinkDetectionEnabled = false
        field.isAutomaticDataDetectionEnabled = false
        field.string = text
        field.setAccessibilityLabel(label)
        field.setAccessibilityIdentifier("native-editor")
        field.delegate = context.coordinator
        scroll.documentView = field
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? NSTextView else { return }
        field.setAccessibilityLabel(label)
        context.coordinator.update(field, binding: $text)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? NSTextView)?.delegate = nil
        coordinator.undo.removeAllActions()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        fileprivate let undo = UndoManager()
        private var binding: Binding<String>
        private var lastValue: String
        private var applyingModel = false

        init(binding: Binding<String>) {
            self.binding = binding
            lastValue = binding.wrappedValue
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func update(_ field: NSTextView, binding: Binding<String>) {
            self.binding = binding
            let value = binding.wrappedValue
            guard !field.hasMarkedText(), !value.utf8.elementsEqual(lastValue.utf8) else { return }
            lastValue = value
            guard !field.string.utf8.elementsEqual(value.utf8) else { return }
            // Never replay stale edits after a deliberate replacement of the underlying draft.
            applyingModel = true
            defer { applyingModel = false }
            let selection = field.selectedRange()
            field.string = value
            undo.removeAllActions()
            let length = (value as NSString).length
            let start = min(length, selection.location)
            field.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
        }

        func textDidChange(_ notification: Notification) { publish(notification.object as? NSTextView) }
        func textDidEndEditing(_ notification: Notification) { publish(notification.object as? NSTextView) }

        fileprivate func publish(_ field: NSTextView?) {
            guard !applyingModel, let field, !field.hasMarkedText() else { return }
            let value = field.string
            guard !value.utf8.elementsEqual(lastValue.utf8) else { return }
            lastValue = value
            binding.wrappedValue = value
        }
    }
}

private final class DraftTextView: NSTextView {
    private var needsInitialFocus = true

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, needsInitialFocus else { return }
        needsInitialFocus = false
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func unmarkText() {
        super.unmarkText()
        // Some input methods commit without another textDidChange notification.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            (self.delegate as? NativeEditor.Coordinator)?.publish(self)
        }
    }
}
