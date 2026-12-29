import AppKit
import StudyStore
import SwiftUI

/// Called after every window has flushed to the local journal. Never discard
/// outbox entries, even when a request was accepted but its response was lost.
@MainActor
final class QuitSyncDecision {
    private var sending: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var reply: CheckedContinuation<Bool, Never>?
    private var panel: NSPanel?

    func confirm() async -> Bool {
        var pending = [(CloudModel, UUID)]()
        var eligible = true
        do {
            for model in Array(CloudCenter.shared.models.values) {
                let summary = try await model.library.cloudSummary()
                guard summary.hasPendingChanges, let binding = summary.binding else { continue }
                pending.append((model, binding.id))
                if !model.canRequestSync || !binding.repository.canWrite || binding.paused
                    || binding.disconnected || !summary.conflicts.isEmpty
                {
                    eligible = false
                }
            }
        } catch {
            return keepLocal("无法核对待传队列。已经保存的本机记录将保留。")
        }
        guard !pending.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "\(pending.count) 个资料库有待传修改"
        alert.informativeText =
            eligible
            ? "修改已经保存在本机。完全退出后将停止同步，重新打开时按原账号和同步设置继续。"
            : "部分资料库离线、暂停、已断开或需要处理。退出将保留本机队列，不会更改连接与授权。"
        let sync = alert.addButton(withTitle: "同步后退出")
        let local = alert.addButton(withTitle: "保留在本机并退出")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        sync.isEnabled = eligible
        // A default Return must not override a library's manual-only choice.
        if !eligible || pending.contains(where: { $0.0.binding?.options.automatic != true }) {
            sync.keyEquivalent = ""
            local.keyEquivalent = "\r"
        }
        switch alert.runModal() {
        case .alertFirstButtonReturn where eligible: return await waitForSync(pending)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    private func keepLocal(_ message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "同步尚未完成"
        alert.informativeText = message
        alert.addButton(withTitle: "保留在本机并退出")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func waitForSync(_ pending: [(CloudModel, UUID)]) async -> Bool {
        await withCheckedContinuation { continuation in
            reply = continuation
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 390, height: 140),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "ReviewPlan"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(
                rootView: VStack(spacing: 18) {
                    ProgressView("正在同步待传修改…")
                    HStack {
                        Button("保留在本机并退出") { [weak self] in self?.finish(true) }
                        Button("取消") { [weak self] in self?.finish(false) }.keyboardShortcut(.cancelAction)
                    }
                }.padding(24))
            panel = window
            window.center()
            window.makeKeyAndOrderFront(nil)
            sending = Task {
                do {
                    for (model, id) in pending {
                        try Task.checkCancellation()
                        try await model.sendBeforeQuit(expected: id)
                    }
                    guard !Task.isCancelled else { return }
                    finish(true)
                } catch {
                    guard !Task.isCancelled else { return }
                    incomplete("请在同步概览检查授权、网络或冲突。未确认的修改仍会保留。")
                }
            }
            timeout = Task {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                incomplete("等待已超过 45 秒。尚未确认的批次会在下次同步时重新核对。")
            }
        }
    }

    private func incomplete(_ reason: String) {
        guard reply != nil else { return }
        sending?.cancel()
        timeout?.cancel()
        panel?.orderOut(nil)
        finish(keepLocal(reason))
    }

    private func finish(_ quit: Bool) {
        guard let reply else { return }
        self.reply = nil
        sending?.cancel()
        timeout?.cancel()
        panel?.close()
        panel = nil
        reply.resume(returning: quit)
    }
}
