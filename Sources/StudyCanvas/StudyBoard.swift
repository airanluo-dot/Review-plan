#if os(macOS)
import SwiftUI

/// A single lesson's private board. Scope its SwiftUI identity to the lesson ID.
/// Course material is supplied by the source snapshot, never read from a path here.
@MainActor
public struct StudyBoard: View {
    private let items: [CanvasItem]
    @Binding private var layout: CanvasLayout
    @Binding private var selection: UUID?
    @Environment(\.undoManager) private var undoManager
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session: BoardSession

    public init(items: [CanvasItem], layout: Binding<CanvasLayout>, selection: Binding<UUID?>) {
        self.items = items
        _layout = layout
        _selection = selection
        _session = StateObject(
            wrappedValue: BoardSession(
                items: items, layout: layout.wrappedValue,
                selection: selection.wrappedValue))
    }

    public var body: some View {
        VStack(spacing: 0) {
            BoardToolbar(session: session)
            if !session.blocked.isEmpty {
                Label("检测到重复 ID，相关内容已暂停关联。请核对资料并重新扫描。", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .padding(8)
            }
            if session.showsPalette { BoardPalette(session: session) }
            BoardStage(session: session)
        }
        .focusedSceneObject(isEnabled ? session : nil)
        .onAppear {
            session.undo = undoManager
            let output = $layout
            let current = $selection
            session.write = { output.wrappedValue = $0 }
            session.choose = { current.wrappedValue = $0 }
            session.receive(items: items, layout: layout, selection: selection)
        }
        .onChange(of: undoManager) { _, newValue in session.undo = newValue }
        .onChange(of: layout) { _, newValue in
            if newValue != session.state.layout {
                session.receive(items: items, layout: newValue, selection: selection)
            }
        }
        .onChange(of: items) { _, newValue in session.receive(items: newValue, layout: layout, selection: selection)
        }
        .onChange(of: selection) { _, id in
            if let id, session.source[id] != nil, session.state.primary != id, session.editing == nil {
                session.select(id, reveal: true)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { session.finishViewport() }
        }
        .onDisappear { session.disconnect() }
        .confirmationDialog("移除所选个人推演？", isPresented: $session.confirmingRemoval, titleVisibility: .visible) {
            Button("从画布移除", role: .destructive) { session.confirmRemoval() }
            Button("取消", role: .cancel) { session.focus() }
        } message: {
            Text("所选个人推演会被删除。课程原文和学习记录仍会保留。")
        }
        .sheet(item: $session.sheet, onDismiss: { session.focus() }) { sheet in
            BoardSheetView(session: session, sheet: sheet)
        }
    }
}

private struct BoardToolbar: View {
    @ObservedObject var session: BoardSession

    var body: some View {
        HStack(spacing: 8) {
            if session.editing != nil {
                Label("个人推演", systemImage: "square.and.pencil")
                    .font(.callout.weight(.medium))
                Spacer()
                Text("仅存于私人画布").font(.caption).foregroundStyle(.secondary)
                Button("完成") {
                    session.focus()
                    session.finishEditing()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("canvas.done")
            } else {
                button(.palette, symbol: "rectangle.stack", id: "canvas.palette")
                button(.note, symbol: "square.and.pencil", id: "canvas.note")
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        button(.zoomOut, symbol: "minus.magnifyingglass", id: "canvas.zoomOut")
                        zoomMenu
                        button(.zoomIn, symbol: "plus.magnifyingglass", id: "canvas.zoomIn")
                        Divider().frame(height: 14)
                        button(.fit, symbol: "arrow.up.left.and.arrow.down.right", id: "canvas.fit")
                        button(.center, symbol: "scope", id: "canvas.center")
                    }
                    zoomMenu
                }
                Menu {
                    BoardMenu(session: session)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("画布操作")
                .accessibilityLabel("画布操作")
                .accessibilityIdentifier("canvas.menu")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var zoomMenu: some View {
        Menu {
            ForEach([BoardAction.zoomIn, .zoomOut, .actual, .fit, .center], id: \.self) { action in
                Button(action.title(showingPalette: session.showsPalette)) { session.perform(action) }
                    .disabled(!session.canPerform(action))
            }
        } label: {
            Text(session.zoomLabel).monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("canvas.zoomValue")
        .accessibilityLabel("画布缩放 \(session.zoomLabel)")
        .accessibilityValue(session.zoomLabel)
        .help("缩放与定位")
    }

    private func button(_ action: BoardAction, symbol: String, id: String) -> some View {
        Button {
            session.perform(action)
        } label: {
            Image(systemName: symbol).frame(width: 20, height: 20)
                .foregroundStyle(action == .palette && session.showsPalette ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.borderless)
        .disabled(!session.canPerform(action))
        .help(action.title(showingPalette: session.showsPalette))
        .accessibilityLabel(action.title(showingPalette: session.showsPalette))
        .accessibilityIdentifier(id)
    }
}

/// Stays inside the board, so dragging from this strip to the canvas works
/// even when the app isn't displaying a reading pane beside it.
private struct BoardPalette: View {
    @ObservedObject var session: BoardSession
    @State private var query = ""

    private var results: [CanvasItem] {
        if query.isEmpty { return session.items }
        return session.items.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.text.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("查找课次内容", text: $query).frame(maxWidth: 220)
                Text("点按定位，拖入放置").font(.caption).foregroundStyle(.secondary)
            }
            let matches = results
            if matches.isEmpty {
                Text(query.isEmpty ? "本课次暂无内容" : "没有匹配的内容")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(matches) { item in
                            Button {
                                if session.state.node(item.id) == nil {
                                    session.drop(item, at: session.state.screen.centerPoint)
                                } else {
                                    session.select(item.id, reveal: true)
                                    session.focus()
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.caption).foregroundStyle(.secondary)
                                    Text(String(item.text.prefix(70))).lineLimit(1)
                                }
                                .frame(width: 164, alignment: .leading)
                                .lineLimit(1)
                                .padding(.vertical, 4)
                            }
                            .accessibilityIdentifier("canvas.source." + item.id.uuidString)
                            .draggable(item.dragValue)
                            .help("\(item.title) · 在画布中显示，或拖到指定位置")
                        }
                    }
                }
                .frame(height: 58)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 7)
    }
}
#endif
