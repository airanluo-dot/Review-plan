import StudyAtlas
import SwiftUI

@MainActor struct AtlasCommands: Commands {
    @FocusedValue(\.workspace) private var session
    // Keep the menu stable. Only the active surface owns shared zoom keys.
    private var map: AtlasSession? {
        guard session?.ready == true, let atlas = session?.activeAtlas, atlas.ready else { return nil }
        return atlas
    }

    var body: some Commands {
        CommandMenu("资料视图") {
            Button("返回学习") { session?.showReading() }.keyboardShortcut("1")
                .disabled((session?.activeAtlas == nil && session?.studyArea == nil) || session?.ready != true)
            Button("世界树") { session?.atlas?.activate(.tree) }.keyboardShortcut("3")
                .disabled(session?.ready != true || session?.atlas == nil)
            Button("超级时间线") { session?.atlas?.activate(.timeline) }.keyboardShortcut("4")
                .disabled(session?.ready != true || session?.atlas == nil)
            Divider()
            navigation.disabled(map == nil)
            Divider()
            timeline.disabled(map?.mode != .timeline)
            tree.disabled(map?.mode != .tree)
            Divider()
            Button("在课堂资料中整理所选文件…") { map?.learnFromSelection() }
                .disabled(map?.selectedNode?.isFile != true)
            Button("导入所选文件的副本…") { map?.importSelectedCopy() }
                .disabled(map?.selectedNode?.kind != .loose || session?.writable != true)
            Button("设置个人时间…") { map?.editTime() }.disabled(map?.canEditTime != true)
            Button("显示整个资料库") { map?.isolate(AtlasTree.root) }
                .disabled(map == nil || map?.scope == AtlasTree.root)
            Button("资料视图操作说明") { session?.activeAtlas?.showsHelp = true }
                .disabled(session?.activeAtlas == nil || session?.ready != true)
        }
    }

    @ViewBuilder private var navigation: some View {
        Button("放大视图") { map?.zoom(stops: 0.35) }
            .keyboardShortcut(map == nil ? nil : KeyboardShortcut("+"))
            .disabled(map?.camera.exponent == AtlasCamera.precisionRange.upperBound)
        Button("缩小视图") { map?.zoom(stops: -0.35) }
            .keyboardShortcut(map == nil ? nil : KeyboardShortcut("-"))
            .disabled(map?.camera.exponent == AtlasCamera.precisionRange.lowerBound)
        Button("适合窗口") { map?.fit() }
            .keyboardShortcut(map == nil ? nil : KeyboardShortcut("0"))
        Button("定位资料…") { map?.showsNavigator = true }
            .keyboardShortcut("l", modifiers: [.command, .option])
        Button("定位到所选项") { if let map, let id = map.selected { map.reveal(id) } }
            .keyboardShortcut(map == nil ? nil : KeyboardShortcut("9", modifiers: [.command, .option]))
            .disabled(map?.selectedNode == nil)
        Button("上一个节点") { map?.step(-1) }
        Button("下一个节点") { map?.step(1) }
        Button("打开所选项") { if let map, let id = map.selected { map.open(id) } }
            .disabled(map?.selectedNode == nil)
    }

    @ViewBuilder private var timeline: some View {
        Button("反转时间顺序") { map?.reverse() }.keyboardShortcut("r", modifiers: [.option, .command])
        Button("拉长时间轴") { map?.stepTime(by: 0.5) }
            .keyboardShortcut("]", modifiers: [.option, .command]).disabled(map?.time.expansion == 600)
        Button("缩短时间轴") { map?.stepTime(by: -0.5) }
            .keyboardShortcut("[", modifiers: [.option, .command]).disabled(map?.time.expansion == 0)
    }

    @ViewBuilder private var tree: some View {
        let folded = map?.selected.map { map?.folded.contains($0) == true } ?? false
        Button(folded ? "展开所选分支" : "折叠所选分支") {
            if let map, let id = map.selected { map.toggleFold(id) }
        }.disabled(map?.selectedNode?.children.isEmpty != false)
        Button("全部展开") { map?.expandAll() }.disabled(map?.folded.isEmpty != false)
    }
}
