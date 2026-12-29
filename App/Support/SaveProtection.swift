import AppKit
import SwiftUI

/// Route closing through system confirmation without replacing the
/// delegate of a SwiftUI-owned window or intercept application-wide keystrokes.
struct SaveProtection: ViewModifier {
    let session: Session

    @ViewBuilder func body(content: Content) -> some View {
        content.dismissalConfirmationDialog("此窗口有尚未保存的修改", shouldPresent: session.needsCloseProtection) {
            Button("返回窗口并重试", role: .cancel) {
                Task { _ = await session.flush() }
            }
        } message: {
            Text("请等保存完成，或按窗口提示先将有冲突的版本另存。")
        }
    }
}

extension Session {
    var needsCloseProtection: Bool {
        if !englishEdits.isEmpty || mathematics.hasUnsavedChanges || classroom.hasUnfinishedWork { return true }
        if case .edit(let draft) = panel, draft.dirty || draft.isComposing { return true }
        return boardSessions.values.contains { $0.dirty }
    }

    /// Preserve a failed draft even when the system has already closed the window.
    /// The user chooses a new destination. Never replace existing files.
    func finishClosing() async {
        if let operation { await operation.value }
        if await flush() { return }
        var drafts = [(String, Data)]()
        drafts += mathematics.recoveryFiles
        if case .edit(let draft) = panel, draft.dirty {
            drafts.append(("私人草稿-\(draft.id).txt", Data(draft.text.utf8)))
        }
        for board in boardSessions.values where board.dirty {
            if let data = try? JSONEncoder().encode(board.layout) {
                drafts.append(("私人画布-\(board.lesson).json", data))
            }
        }
        for (name, data) in drafts {
            var saved = false
            while !saved {
                let save = NSSavePanel()
                save.message = "原位置无法保存。请另存未保存的私人修改。"
                save.nameFieldStringValue = name
                if save.runModal() == .OK, let url = save.url {
                    do { try data.write(to: url, options: .withoutOverwriting); saved = true } catch {
                        NSAlert(error: error).runModal()
                    }
                } else {
                    let alert = NSAlert()
                    alert.messageText = "放弃这份尚未保存的修改？"
                    alert.addButton(withTitle: "继续另存")
                    alert.addButton(withTitle: "放弃修改")
                    if alert.runModal() == .alertSecondButtonReturn { break }
                }
            }
        }
    }
}
