import StudyStore
import SwiftUI

struct PreviewCacheSection: View {
    let model: CloudModel
    let storage: PreviewCacheSummary
    @State private var confirming = false

    var body: some View {
        Section("尚未连接的仓库") {
            LabeledContent("首次预览缓存", value: cloudBytes(storage.bytes))
            LabeledContent("已下载", value: "\(storage.files) 个文件")
            Button("清理预览缓存…") { confirming = true }
                .disabled(model.busy)
                .accessibilityIdentifier("cloud.previewCache.clear")
                .confirmationDialog("清理未连接仓库的预览缓存？", isPresented: $confirming, titleVisibility: .visible) {
                    Button("清理已核对的预览缓存") {
                        model.run("正在核对预览缓存") { service in
                            let size = try await service.clearPreviewCache(storage)
                            model.feedback = "已清理 \(cloudBytes(size)) 的预览缓存。"
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("清理后需要重新下载预览文件。本机课程、待传修改和未完成的下载都会保留。")
                }
        }
    }
}
