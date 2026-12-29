import AppKit
import StudyStore
import SwiftUI

struct DeviceAuthorizationView: View {
    let prompt: CloudDevicePrompt
    @State private var copyGeneration: Int?
    @State private var cannotOpen = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            let remaining = max(0, min(3600, prompt.expiresAt.timeIntervalSince(clock.date).rounded(.up)))
            let seconds = Int(remaining)
            VStack(alignment: .leading, spacing: 10) {
                Text("在 GitHub 输入设备码").font(.headline)
                HStack(spacing: 12) {
                    Text(verbatim: seconds > 0 ? prompt.userCode : "••••-••••")
                        .font(.system(size: 23, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled).fixedSize().privacySensitive()
                        .accessibilityIdentifier("cloud.device.code")
                    Button(
                        copyGeneration == nil ? "复制代码" : "已复制",
                        systemImage: copyGeneration == nil ? "doc.on.doc" : "checkmark"
                    ) { copy() }
                    .disabled(seconds == 0)
                    .help("只复制到这台 Mac。验证结束或到期后清除仍在剪贴板中的设备码。")
                    .accessibilityIdentifier("cloud.device.copy")
                    Spacer()
                    Text(seconds == 0 ? "已过期" : String(format: "%02d:%02d 后过期", seconds / 60, seconds % 60))
                        .monospacedDigit().foregroundStyle(.secondary).font(.callout)
                }
                HStack {
                    Button("在浏览器中打开 GitHub") {
                        guard prompt.expiresAt > Date() else { return }
                        cannotOpen = !CloudSignIn.openDeviceAuthorization()
                    }
                    .buttonStyle(.link).disabled(seconds == 0).accessibilityIdentifier("cloud.device.open")
                    Text(cannotOpen ? "请手动打开 github.com/login/device" : "仅在 github.com/login/device 输入")
                        .textSelection(.enabled).font(.callout).foregroundStyle(.secondary)
                }
            }
            .onChange(of: seconds) { _, value in
                if value == 0 { clearOwnedCopy() }
            }
        }
        .onChange(of: prompt) { _, _ in
            clearOwnedCopy(); cannotOpen = false
        }
        .onDisappear { clearOwnedCopy() }
    }

    private func copy() {
        guard prompt.expiresAt > Date() else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        copyGeneration = pasteboard.setString(prompt.userCode, forType: .string) ? pasteboard.changeCount : nil
    }

    private func clearOwnedCopy() {
        guard let owned = copyGeneration else { return }
        copyGeneration = nil
        let pasteboard = NSPasteboard.general
        // Never read clipboard data and never clear a subsequent copy.
        if pasteboard.changeCount == owned { pasteboard.clearContents() }
    }
}
