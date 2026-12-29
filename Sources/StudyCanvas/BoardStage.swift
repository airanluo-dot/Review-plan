#if os(macOS)
import CoreGraphics
import SwiftUI
import StudyMath

struct BoardStage: View {
    @ObservedObject var session: BoardSession

    var body: some View {
        GeometryReader { proxy in
            let state = session.state
            let indices = state.visibleIndices
            ZStack(alignment: .topLeading) {
                BoardGrid(viewport: state.viewport)
                if state.viewport.scale < 0.38 || indices.count > 96 {
                    BoardOverview(state: state, indices: indices, source: session.source)
                    if state.viewport.scale >= 0.38, let node = state.primaryNode,
                        state.screen.intersects(state.frame(node))
                    {
                        card(node, state: state)
                    }
                } else {
                    ForEach(indices.map { state.layout.nodes[$0] }) { node in
                        card(node, state: state)
                    }
                }
                GuideLayer(state: state).allowsHitTesting(false)
                BoardInput(session: session, selectionDescription: selectionDescription)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                if let id = session.editing, let node = state.node(id) {
                    editor(node, state: state)
                } else if indices.isEmpty {
                    emptyState
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .overlay {
                if session.focused || session.isDropTarget {
                    Rectangle().strokeBorder(Color.accentColor, lineWidth: session.isDropTarget ? 3 : 1)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: proxy.size, initial: true) { _, size in session.updateSize(size) }
        }
    }

    private var selectionDescription: String {
        let count = session.state.selection.count
        if count == 0 { return "未选择对象" }
        if count > 1 { return "已选择 \(count) 个对象" }
        if let note = session.state.primaryNode?.privateText { return "个人推演，\(note.prefix(120))" }
        if let item = session.primaryItem { return "\(item.title)，\(item.text.prefix(120))" }
        return "内容引用已失效，可按回车键重新关联"
    }

    private func card(_ node: CanvasNode, state: CanvasInteraction) -> some View {
        let source = node.privateText == nil ? session.source[node.id] : nil
        let frame = state.frame(node)
        let scale = state.viewport.scale
        let active = state.selection.contains(node.id)
        let name = node.privateText != nil ? "个人推演" : source?.title ?? "内容引用已失效"
        let label = String((node.privateText ?? source?.text ?? node.id.uuidString).prefix(800))
        return BoardCard(node: node, item: source, active: active, resizable: active && state.selection.count == 1)
            .frame(width: frame.width / scale, height: frame.height / scale)
            .clipped()
            .scaleEffect(scale)
            .position(frame.centerPoint)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityIdentifier("canvas.object." + node.id.uuidString)
            .accessibilityHidden(session.editing == node.id)
            .accessibilityValue(label)
            .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction {
                session.select(node.id)
                session.perform(.open)
            }
            .accessibilityAction(named: "切换选择") { session.select(node.id, extending: true) }
            .accessibilityAction(named: "回到对象") {
                session.select(node.id)
                session.perform(.center)
            }
    }

    private func editor(_ node: CanvasNode, state: CanvasInteraction) -> some View {
        let frame = state.frame(node)
        return BoardEditor(session: session, id: node.id, fontSize: max(13, 15 * state.viewport.scale))
            .id(node.id)
            .frame(width: max(1, frame.width - 8), height: max(1, frame.height - 8))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2) }
            .position(frame.centerPoint)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            if session.state.layout.nodes.isEmpty {
                Label("画布为空", systemImage: "rectangle.dashed").font(.headline)
                if !session.items.isEmpty {
                    Button("选择课次内容") { session.showsPalette = true }
                }
                Button(BoardAction.note.title) { session.perform(.note) }
            } else {
                Button("回到全部内容") { session.perform(.fit) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BoardGrid: View {
    let viewport: CanvasViewport
    @Environment(\.colorSchemeContrast) private var paletteContrast

    var body: some View {
        Canvas { context, size in
            var spacing = 24 * viewport.scale
            while spacing < 16 { spacing *= 2 }
            while spacing > 42 { spacing /= 2 }
            let x0 = viewport.translation.x.truncatingRemainder(dividingBy: spacing)
            let y0 = viewport.translation.y.truncatingRemainder(dividingBy: spacing)
            var dots = Path()
            for y in stride(from: y0, to: size.height, by: spacing) {
                for x in stride(from: x0, to: size.width, by: spacing) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.4, height: 1.4))
                }
            }
            context.fill(dots, with: .color(Color.secondary.opacity(paletteContrast == .increased ? 0.52 : 0.26)))
        }
        .background {
            Color(nsColor: .textBackgroundColor)
                .overlay(Color.primary.opacity(paletteContrast == .increased ? 0.09 : 0.045))
        }
        .accessibilityHidden(true)
    }
}

private struct BoardCard: View {
    let node: CanvasNode
    let item: CanvasItem?
    let active: Bool
    let resizable: Bool
    @Environment(\.colorSchemeContrast) private var paletteContrast

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if node.privateText != nil {
                    Label("个人推演", systemImage: "square.and.pencil")
                } else if let item {
                    Label(item.title, systemImage: item.attachment == nil ? "text.book.closed" : "paperclip")
                } else {
                    Label("内容引用已失效", systemImage: "exclamationmark.triangle")
                }
                Spacer(minLength: 4)
                if node.privateText == nil { Image(systemName: "chevron.forward") }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            // TextKit reports the full paragraph's intrinsic height. Give it
            // a fixed viewport so the preview cannot displace the card title.
            GeometryReader { available in
                preview(maximumHeight: available.size.height)
                    .frame(width: available.size.width, height: available.size.height, alignment: .topLeading)
                    .clipped()
            }
        }
        .padding(14)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(outline, lineWidth: active ? 2.5 : 1)
        }
        .overlay(alignment: .bottomTrailing) {
            if resizable {
                Image(systemName: "arrow.down.right")
                    .font(.caption2.bold())
                    .foregroundStyle(Color.accentColor)
                    .padding(5)
            }
        }
    }

    private var outline: Color {
        if active { return .accentColor }
        return paletteContrast == .increased ? .secondary : Color(nsColor: .separatorColor)
    }

    @ViewBuilder private func preview(maximumHeight: CGFloat) -> some View {
        if let url = item?.attachment, BoardAsset.supports(url) {
            BoardAsset(url: url, revision: item?.revision ?? "", compact: true, libraryRoot: item?.libraryRoot)
        } else if let text = node.privateText ?? item?.text {
            if text.isEmpty {
                Text(node.privateText == nil ? "暂无内容" : "双击写下推演").foregroundStyle(.secondary)
            } else if text.utf8.count > 2_048 && !(text.utf8.count <= 16_384 && text.hasPrefix("$$\\plot{")) {
                VStack(alignment: .leading) {
                    Text(String(text.prefix(320))).lineLimit(4)
                    Text("长文预览，打开查看全文").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                MathText.preview(
                    text, size: 15, maximumHeight: maximumHeight,
                    overflowHint: node.privateText == nil ? "双击查看全文" : "双击编辑推演源码")
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("原位置已保留。恢复资料后会自动显示，也可双击重新关联。")
                Text(node.id.uuidString).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
    }
}

/// Avoid mounting thousands of text systems when zoomed far out. Selected
/// objects remain visible and operable through hit testing and the keyboard.
private struct BoardOverview: View {
    let state: CanvasInteraction
    let indices: [Int]
    let source: [UUID: CanvasItem]

    var body: some View {
        Canvas { context, _ in
            let camera = state.viewport
            let moving = state.offset != .zero || state.resizeTarget != nil
            let ordinary =
                moving ? indices.filter { !state.selection.contains(state.layout.nodes[$0].id) } : indices
            let dense = indices.count > 1_000 || camera.scale < 0.12
            // At low magnification the natural gap between neighbouring cards
            // can disappear into a single grey slab. Snap the tiny marks to the
            // screen grid and batch the fill instead of stroking every outline.
            let path = CGMutablePath()
            if dense {
                path.addRects(state.index.overviewRects(at: ordinary, viewport: camera))
                context.fill(
                    Path(path), with: .color(Color.secondary.opacity(0.68)), style: FillStyle(antialiased: false))
            } else {
                path.addRects(ordinary.map { state.frame(state.layout.nodes[$0]) })
                context.fill(Path(path), with: .color(Color(nsColor: .textBackgroundColor)))
                context.stroke(Path(path), with: .color(.secondary), lineWidth: 1)
                if camera.scale >= 0.22 && indices.count <= 160 {
                    for i in indices {
                        let node = state.layout.nodes[i]
                        let title = node.privateText != nil ? "个人推演" : source[node.id]?.title ?? "引用失效"
                        let label = Text(String(title.prefix(12))).font(.system(size: 11, weight: .medium))
                        let rect = state.frame(node).insetBy(dx: 6, dy: 6)
                        context.draw(label, in: rect)
                    }
                }
            }
            let highlighted = CGMutablePath()
            if state.selection.count < indices.count {
                highlighted.addRects(state.selection.compactMap { state.node($0).map { state.frame($0) } })
            } else {
                highlighted.addRects(
                    indices.compactMap { i in
                        let node = state.layout.nodes[i]
                        return state.selection.contains(node.id) ? state.frame(node) : nil
                    })
            }
            context.fill(Path(highlighted), with: .color(Color.accentColor.opacity(0.34)))
            if state.selection.count < 1_000 {
                context.stroke(Path(highlighted), with: .color(.accentColor), lineWidth: 2)
            }
        }
        .accessibilityLabel("画布概览，共 \(state.layout.nodes.count) 个对象。选择后可在画布菜单中回到所选对象。")
    }
}

private struct GuideLayer: View {
    let state: CanvasInteraction

    var body: some View {
        Canvas { context, size in
            var lines = Path()
            if let x = state.guides.vertical {
                let dx = state.viewport.screen(CGPoint(x: x, y: 0)).x
                lines.move(to: CGPoint(x: dx, y: 0))
                lines.addLine(to: CGPoint(x: dx, y: size.height))
            }
            if let y = state.guides.horizontal {
                let dy = state.viewport.screen(CGPoint(x: 0, y: y)).y
                lines.move(to: CGPoint(x: 0, y: dy))
                lines.addLine(to: CGPoint(x: size.width, y: dy))
            }
            context.stroke(lines, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            if let rect = state.marquee {
                let path = Path(rect)
                context.fill(path, with: .color(Color.accentColor.opacity(0.13)))
                context.stroke(path, with: .color(.accentColor), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
