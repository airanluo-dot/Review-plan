import SwiftUI

struct DraftComparison: Identifiable {
    let id = UUID()
    let prior: String
    let draft: String
    let incoming: String
}

struct DraftComparisonSheet: View {
    let comparison: DraftComparison
    let choose: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showOriginal = false
    @State private var discard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("对照正在编辑的内容").font(.title2.weight(.semibold))
            HStack {
                Text("这份草稿尚未替换资料库里的新版本。").foregroundStyle(.secondary)
                Spacer()
                Toggle("查看编辑前版本", isOn: $showOriginal).toggleStyle(.button)
            }
            if showOriginal {
                text("编辑前", comparison.prior)
            } else {
                HSplitView {
                    text("当前窗口的草稿", comparison.draft)
                    text("资料库的新版本", comparison.incoming)
                }
            }
            HStack {
                Button("继续编辑") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("载入资料库版本…") { discard = true }
                    .accessibilityIdentifier("editor.compare.incoming")
                    .confirmationDialog("用资料库的新版本替换此窗口的草稿？", isPresented: $discard) {
                        Button("放弃当前草稿并载入", role: .destructive) { choose(false) }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("需要保留这份草稿时，请先返回编辑窗，选择“另存草稿”。")
                    }
                Button("将草稿保存为新修改") { choose(true) }
                    .accessibilityIdentifier("editor.compare.save")
            }
        }.padding(20).frame(minWidth: 620, minHeight: 365)
    }

    private func text(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ScrollView {
                Text(verbatim: body).textSelection(.enabled).accessibilityIdentifier("editor.version." + title)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
        }.frame(minWidth: 245).padding(6)
    }
}
