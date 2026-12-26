import StudyAtlas
import SwiftUI

@MainActor struct AtlasCommands: Commands {
    @FocusedValue(\.workspace) private var session
    var body: some Commands {
        CommandMenu("资料视图") {
            Button("返回学习") { session?.atlas?.close() }.keyboardShortcut("1")
                .disabled(session?.activeAtlas == nil)
            Button("世界树") { session?.atlas?.activate(.tree) }.keyboardShortcut("3")
                .disabled(session?.ready != true)
            Button("超级时间线") { session?.atlas?.activate(.timeline) }.keyboardShortcut("4")
                .disabled(session?.ready != true)
            if let map = session?.activeAtlas, map.ready, session?.ready == true {
                Divider()
                Button("放大视图") { map.zoom(stops: 0.35) }.keyboardShortcut("+")
                Button("缩小视图") { map.zoom(stops: -0.35) }.keyboardShortcut("-")
                Button("适合窗口") { map.fit() }.keyboardShortcut("0")
                Button("定位资料…") { map.showsNavigator = true }.keyboardShortcut("l", modifiers: [.command, .option])
                Button("定位到所选项") { if let id = map.selected { map.reveal(id) } }
                    .keyboardShortcut("9", modifiers: [.command, .option]).disabled(map.selected == nil)
                Button("上一个节点") { map.step(-1) }
                Button("下一个节点") { map.step(1) }
                Button("打开所选项") { if let id = map.selected { map.open(id) } }
                    .disabled(map.selected == nil)
                Divider()
                if map.mode == .timeline {
                    Button("反转时间顺序") { map.reverse() }.keyboardShortcut("r", modifiers: [.option, .command])
                    Button("拉长时间轴") { map.stretch(to: map.time.expansion + 0.5) }.keyboardShortcut(
                        "]", modifiers: [.option, .command])
                    Button("缩短时间轴") { map.stretch(to: map.time.expansion - 0.5) }.keyboardShortcut(
                        "[", modifiers: [.option, .command]
                    )
                    .disabled(map.time.expansion == 0)
                } else {
                    Button("展开或折叠所选分支") { if let id = map.selected { map.toggleFold(id) } }
                        .disabled(map.selectedNode?.children.isEmpty != false)
                    Button("全部展开") { map.expandAll() }.disabled(map.folded.isEmpty)
                }
                if map.selectedNode?.kind == .loose {
                    Button("导入所选文件的副本…") { map.importSelectedCopy() }.disabled(session?.writable != true)
                }
                Button("设置个人时间…") { map.editTime() }.disabled(map.event?.canOverride != true)
                Button("显示整个资料库") { map.isolate("library") }
                Button("资料视图操作说明") { map.showsHelp = true }
            }
        }
    }
}
