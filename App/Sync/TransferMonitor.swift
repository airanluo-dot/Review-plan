import StudyStore
import SwiftUI

/// A nested sheet keeps the editor, source selector or export destination
/// alive while a caller pauses, resumes or cancels one specific transfer.
struct TransferMonitor: View {
    let model: CloudModel
    @State private var showing = false

    var body: some View {
        Button("下载管理…", systemImage: "arrow.down.circle") { showing = true }
            .keyboardShortcut("j", modifiers: [.command, .option])
            .accessibilityIdentifier("cloud.transfer.inspect")
            .sheet(isPresented: $showing) {
                VStack(spacing: 0) {
                    HStack {
                        Label("下载管理", systemImage: "arrow.down.circle").font(.headline)
                        Spacer()
                        Button("完成") { showing = false }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("cloud.transfer.close")
                    }.padding(16)
                    Divider()
                    CloudDownloadSettings(model: model, monitoringOnly: true)
                }.frame(minWidth: 590, idealWidth: 650, minHeight: 380, idealHeight: 515)
            }
    }
}
