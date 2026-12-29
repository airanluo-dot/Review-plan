import AppKit
import SwiftUI

/// Window-local insertion target. Replacing a selection goes through TextKit
/// so input methods, native undo and the existing draft writer stay in sync.
@MainActor final class NativeEditorSelection {
    fileprivate weak var editor: NSTextView?

    var selectedText: String {
        guard let editor, let range = Range(editor.selectedRange(), in: editor.string) else { return "" }
        return String(editor.string[range])
    }

    func replaceAll(_ text: String) {
        guard let editor, editor.isEditable, !editor.hasMarkedText() else { return }
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        insert(text)
    }

    func insert(_ text: String, selecting range: NSRange? = nil) {
        guard let editor, let window = editor.window, !editor.hasMarkedText(), editor.isEditable else {
            NSSound.beep()
            return
        }
        let selection = editor.selectedRange()
        window.makeFirstResponder(editor)
        editor.insertText(text, replacementRange: selection)
        if let range, range.location >= 0, range.length >= 0, range.location <= text.utf16.count,
            range.length <= text.utf16.count - range.location
        {
            editor.setSelectedRange(NSRange(location: selection.location + range.location, length: range.length))
        }
        editor.scrollRangeToVisible(editor.selectedRange())
    }
}

/// The sheet owns the draft and autosave. TextKit owns selection, composition and undo.
/// Give a new editing target a new SwiftUI identity, even when both strings are identical.
struct NativeEditor: NSViewRepresentable {
    @Binding var text: String
    let label: String
    let composing: @MainActor (Bool) -> Void
    var insertion: NativeEditorSelection? = nil
    var focusesInitially = true

    func makeCoordinator() -> Coordinator { Coordinator(binding: $text, composing: composing) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.backgroundColor = .textBackgroundColor

        let field = DraftTextView(usingTextLayoutManager: true)
        field.needsInitialFocus = focusesInitially
        field.frame = scroll.contentView.bounds
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        field.autoresizingMask = [.width]
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.textContainer?.size = NSSize(width: field.bounds.width, height: CGFloat.greatestFiniteMagnitude)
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
        insertion?.editor = field
        context.coordinator.observeHistory(of: field)
        scroll.documentView = field
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? NSTextView else { return }
        field.setAccessibilityLabel(label)
        insertion?.editor = field
        context.coordinator.update(field, binding: $text)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stopObservingHistory()
        (scroll.documentView as? NSTextView)?.delegate = nil
        coordinator.undo.removeAllActions()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        fileprivate let undo = UndoManager()
        private var binding: Binding<String>
        private var lastValue: String
        private var applyingModel = false
        private weak var editor: NSTextView?
        private let composing: @MainActor (Bool) -> Void

        init(binding: Binding<String>, composing: @escaping @MainActor (Bool) -> Void) {
            self.composing = composing
            self.binding = binding
            lastValue = binding.wrappedValue
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        // A TextKit history action can change the editor without a final
        // textDidChange callback. Synchronize the draft before autosave sees
        // it, but never commit marked input or another window's undo event.
        fileprivate func observeHistory(of field: NSTextView) {
            stopObservingHistory()
            editor = field
            for event in [
                Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange,
            ] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(historyChanged(_:)),
                    name: event, object: undo)
            }
        }

        fileprivate func stopObservingHistory() {
            NotificationCenter.default.removeObserver(self, name: nil, object: undo)
            editor = nil
        }

        @objc private func historyChanged(_ note: Notification) {
            guard let editor, editor.delegate === self else { return }
            publish(editor)
        }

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
            guard !applyingModel, let field else { return }
            let marked = field.hasMarkedText()
            composing(marked)
            guard !marked else { return }
            let value = field.string
            guard !value.utf8.elementsEqual(lastValue.utf8) else { return }
            lastValue = value
            binding.wrappedValue = value
        }
    }
}

private final class DraftTextView: NSTextView {
    var needsInitialFocus = true

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, needsInitialFocus else { return }
        needsInitialFocus = false
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        (delegate as? NativeEditor.Coordinator)?.publish(self)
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
