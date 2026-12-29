import SwiftUI

/// Share the course editor's marked-text protection, per-editor undo manager
/// and TextKit behaviour. Composition does not publish a partial draft.
struct EnglishEditor: View {
    @Binding var text: String
    let label: String
    @Environment(StudyFormFocus.self) private var focus

    var body: some View {
        NativeEditor(text: $text, label: label, composing: { focus.composing = $0 })
    }
}
