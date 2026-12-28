import AppKit
import StudyStore
import SwiftUI

struct DeviceAuthorizationView: View {
    let prompt: CloudDevicePrompt
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在 GitHub 输入设备码").font(.headline)
            HStack(spacing: 12) {
                Text(verbatim: prompt.userCode)
                    .font(.system(size: 23, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled).fixedSize().privacySensitive()
                    .accessibilityIdentifier("cloud.device.code")
                Button(copied ? "已复制" : "复制代码", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.prepareForNewContents(with: .currentHostOnly)
                    pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
                    copied = pasteboard.setString(prompt.userCode, forType: .string)
                }
                .accessibilityIdentifier("cloud.device.copy")
                Spacer()
            }
            HStack {
                Button("在浏览器中打开 GitHub", action: CloudSignIn.openDeviceAuthorization)
                    .buttonStyle(.link)
                    .accessibilityIdentifier("cloud.device.open")
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(prompt.expiresAt.timeIntervalSince(context.date).rounded(.up)))
                    Text(seconds == 0 ? "已过期" : String(format: "%02d:%02d 后过期", seconds / 60, seconds % 60))
                        .monospacedDigit().foregroundStyle(.secondary).font(.callout)
                }
            }
        }
        .onChange(of: prompt.userCode) { _, _ in copied = false }
    }
}
