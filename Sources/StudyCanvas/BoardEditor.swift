#if os(macOS)
import AppKit
import SwiftUI

/// A real text-system client keeps marked Chinese input, selection and typing
/// undo separate from the board's object undo stack.
struct BoardEditor: NSViewRepresentable {
    let session: BoardSession
    let id: UUID
    let fontSize: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(session, id: id) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 120))
        editor.delegate = context.coordinator
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.size = NSSize(width: 280, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.font = .systemFont(ofSize: fontSize)
        editor.textColor = .labelColor
        editor.string = session.state.node(id)?.privateText ?? ""
        editor.setAccessibilityLabel("编辑个人推演")
        editor.setAccessibilityIdentifier("canvas.editor")
        scroll.documentView = editor
        DispatchQueue.main.async { [weak editor] in
            guard let editor else { return }
            editor.window?.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        // Reuse the field while typing. Replacing its string would cancel IME composition.
        guard let editor = view.documentView as? NSTextView, !editor.hasMarkedText(),
            editor.font?.pointSize != fontSize
        else { return }
        editor.font = .systemFont(ofSize: fontSize)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        (view.documentView as? NSTextView)?.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var session: BoardSession?
        let id: UUID
        private let typingUndo = UndoManager()

        init(_ session: BoardSession, id: UUID) {
            self.session = session
            self.id = id
        }

        func undoManager(for view: NSTextView) -> UndoManager? { typingUndo }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, !editor.hasMarkedText() else { return }
            session?.changedText(editor.string, id: id)
        }

        func textDidEndEditing(_ notification: Notification) {
            guard session?.editing == id else { return }
            textDidChange(notification)
            session?.finishEditing()
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText(), session?.editing == id else { return false }
            let commandReturn =
                commandSelector == #selector(NSResponder.insertNewline(_:))
                && NSApp.currentEvent?.modifierFlags.contains(.command) == true
            guard commandReturn || commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
                return false
            }
            session?.changedText(textView.string, id: id)
            session?.finishEditing()
            session?.focus()
            return true
        }
    }
}
#endif
