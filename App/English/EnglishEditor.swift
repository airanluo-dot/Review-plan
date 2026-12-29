import AppKit
import Observation
import SwiftUI

/// One form, one window. Never redirect a commit or ask a field in a
/// different workspace to end its input method session.
@MainActor @Observable
final class EnglishDraftFocus {
    @ObservationIgnored weak var host: NSView?
    @ObservationIgnored private weak var session: Session?
    private let token = UUID()
    var composing = false {
        didSet {
            guard oldValue != composing else { return }
            if composing { session?.englishEdits.insert(token) } else { session?.englishEdits.remove(token) }
        }
    }

    func attach(_ owner: Session) {
        session = owner
        if composing { owner.englishEdits.insert(token) }
    }

    func detach() {
        session?.englishEdits.remove(token)
        session = nil
    }

    private var field: NSTextView? { host?.window?.firstResponder as? NSTextView }
    var hasMarkedText: Bool { composing || field?.hasMarkedText() == true }

    func observe(_ message: Notification) {
        guard let editor = message.object as? NSTextView, let window = host?.window,
            editor.window === window
        else { return }
        let marked = (window.firstResponder as? NSTextView)?.hasMarkedText() == true
        if composing != marked { composing = marked }
    }

    func finishEditing() -> Bool {
        guard !hasMarkedText else { return false }
        guard let window = host?.window, field != nil else { return true }
        return window.makeFirstResponder(nil)
    }
}

struct EnglishFormHost: NSViewRepresentable {
    let focus: EnglishDraftFocus

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        focus.host = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { focus.host = view }
}

/// Share the course editor's marked-text protection, per-editor undo manager
/// and TextKit behaviour. Composition does not publish a partial draft.
struct EnglishEditor: View {
    @Binding var text: String
    let label: String
    @Environment(EnglishDraftFocus.self) private var focus

    var body: some View {
        NativeEditor(text: $text, label: label, composing: { focus.composing = $0 })
    }
}
