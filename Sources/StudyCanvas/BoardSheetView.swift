#if os(macOS)
import SwiftUI
import StudyMath

struct BoardSheetView: View {
    @ObservedObject var session: BoardSession
    let sheet: BoardSheet
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var replacement: UUID?

    private var missing: UUID? {
        switch sheet {
        case .detail(let id), .relink(let id):
            return session.source[id] == nil && !session.blocked.contains(id) ? id : nil
        case .help: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch sheet {
            case let .detail(id):
                if let item = session.source[id] { detail(item) } else { relink(id) }
            case let .relink(id): relink(id)
            case .help: guide
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if let replacement, let item = session.source[replacement], let id = missing {
                    Button("重新关联") { session.relink(id, to: item) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 420, idealWidth: 620, maxWidth: 760, minHeight: 320, idealHeight: 500, maxHeight: 720)
    }

    private func detail(_ item: CanvasItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(item.title).font(.title2.weight(.semibold)).lineLimit(2)
                    .textSelection(.enabled).help(item.title)
                Spacer()
                Button("拷贝原文") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.text, forType: .string)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    MathText(item.text)
                    if let url = item.attachment, BoardAsset.supports(url) {
                        BoardAsset(url: url, revision: item.revision, compact: false, libraryRoot: item.libraryRoot)
                            .frame(height: 360)
                    }
                }
                .padding(.trailing, 8)
            }
        }
    }

    @ViewBuilder private func relink(_ id: UUID) -> some View {
        Text("重新关联内容").font(.title2.weight(.semibold))
        Text(id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
        if session.blocked.contains(id) {
            Text("有多个对象使用这个 ID。请核对资料并重新扫描，原位置与个人记录已保留。")
        } else if session.source[id] != nil {
            Text("原内容已经恢复。关闭后即可继续学习。")
        } else {
            Text("恢复原文件后会自动找回。也可选择其他内容移到这里，替换失效的位置。个人记录仍归属于原内容。")
            TextField("查找替代内容", text: $search)
                .onChange(of: search) { _, _ in replacement = nil }
            let matches = session.items.filter {
                search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)
                    || $0.text.localizedCaseInsensitiveContains(search)
            }
            if matches.isEmpty {
                Text("没有匹配的内容。原位置已保留。").foregroundStyle(.secondary)
            } else {
                List(matches, selection: $replacement) { item in
                    VStack(alignment: .leading) {
                        Text(item.title).font(.headline).lineLimit(1)
                        Text(String(item.text.prefix(140))).lineLimit(2).foregroundStyle(.secondary)
                    }
                    .tag(item.id)
                }
            }
        }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("画布操作").font(.title2.weight(.semibold))
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 10) {
                    row("平移", "双指滚动、鼠标中键拖动，或按住空格拖动。未选择对象时也可按方向键。")
                    row("缩放", "双指捏合、⌘⌥ 加滚轮，或 ⌘+、⌘−。")
                    row("定位", "⌘⌥0 适合窗口，⌘⌥9 回到所选对象。")
                    row("选择", "拖动空白处框选，按住 ⇧ 或 ⌘ 点按可切换选择。⌘A 全选，Esc 清空。")
                    row("遍历", "选中对象后按 Tab 或 ⇧Tab，按住 ⌥ 可扩展选择。按 Esc 再按 Tab 离开画布。")
                    row("移动", "拖动或按方向键微调。按住 ⇧ 每次移动 10 点，拖动时按 ⌥ 关闭吸附。")
                    row("调整大小", "拖动所选对象右下角，或用画布菜单增大、缩小对象。")
                    row("推演", "双击或按回车打开内容、编辑个人推演。⌘ 回车完成输入。")
                    row("放置", "展开课次内容，拖入放置或点按定位。删除键只从画布移除课程引用。")
                    row("撤销", "⌘Z 撤销，⇧⌘Z 重做。")
                }
            }
        }
    }

    private func row(_ title: String, _ text: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title).fontWeight(.medium)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
