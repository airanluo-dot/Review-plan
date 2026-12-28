import SwiftUI

struct DownloadNotices: View {
    private enum License: String, CaseIterable, Identifiable {
        case attribution = "DropSpace-NOTICE"
        case dropSpace = "DropSpace-LICENSE"
        case novaClip = "NovaClip-LICENSE"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .attribution: "项目声明"
            case .dropSpace: "DropSpace · Apache 2.0"
            case .novaClip: "NovaClip · MIT"
            }
        }
    }
    @State private var selection = License.attribution
    @State private var content = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("下载器的开源许可").font(.headline)
            Text("ReviewPlan 的下载器改编自 DropSpace 和 NovaClip。移植版本接入了资料库、GitHub 和 Git LFS，并使用 macOS 原生界面及网络框架。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("查看", selection: $selection) {
                ForEach(License.allCases) { item in Text(item.title).tag(item) }
            }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("cloud.license.choice")
            ScrollView {
                Text(verbatim: content).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.id(selection).background(.background, in: RoundedRectangle(cornerRadius: 9))
        }.padding(22)
            .onChange(of: selection, initial: true) { _, chosen in
                guard
                    let url = Bundle.main.url(
                        forResource: chosen.rawValue, withExtension: "txt", subdirectory: "ThirdParty"),
                    let text = try? String(contentsOf: url, encoding: .utf8)
                else {
                    content = "未找到许可声明，请检查应用是否完整。"
                    return
                }
                content = text
            }
    }
}
