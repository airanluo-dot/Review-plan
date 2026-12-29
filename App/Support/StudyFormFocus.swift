import AppKit
import Observation
import SwiftUI

/// One form, one window. Never redirect a commit or ask a field in a
/// different workspace to end its input method session.
@MainActor @Observable
final class StudyFormFocus {
    @ObservationIgnored weak var host: NSView?
    @ObservationIgnored private weak var session: Session?
    private let token = UUID()
    var composing = false {
        didSet {
            guard oldValue != composing else { return }
            if composing { session?.unsavedForms.insert(token) } else { session?.unsavedForms.remove(token) }
        }
    }

    func attach(_ owner: Session) {
        session = owner
        if composing { owner.unsavedForms.insert(token) }
    }

    func detach() {
        session?.unsavedForms.remove(token)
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

struct StudyFormHost: NSViewRepresentable {
    let focus: StudyFormFocus

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        focus.host = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { focus.host = view }
}

private struct StudyDraftProtection: ViewModifier {
    let focus: StudyFormFocus
    let session: Session
    let dirty: Bool
    @State private var draftID = UUID()

    func body(content: Content) -> some View {
        content
            .environment(focus)
            .background(StudyFormHost(focus: focus).frame(width: 0, height: 0))
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) {
                focus.observe($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) {
                focus.observe($0)
            }
            .onAppear { focus.attach(session) }
            .onChange(of: dirty, initial: true) { _, changed in
                if changed { session.unsavedForms.insert(draftID) } else { session.unsavedForms.remove(draftID) }
            }
            .onDisappear {
                focus.detach()
                session.unsavedForms.remove(draftID)
            }
    }
}

extension View {
    func protectStudyForm(_ focus: StudyFormFocus, in session: Session, dirty: Bool) -> some View {
        modifier(StudyDraftProtection(focus: focus, session: session, dirty: dirty))
    }
}
