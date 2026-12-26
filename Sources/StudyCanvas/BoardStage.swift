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
                    BoardOverview(state: state, indices: indices)
                } else {
                    ForEach(indices.map { state.layout.nodes[$0] }) { node in
                        card(node, state: state)
                    }
                }
                GuideLayer(state: state).allowsHitTesting(false)
                BoardInput(session: session)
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

    private func card(_ node: CanvasNode, state: CanvasInteraction) -> some View {
        let source = node.privateText == nil ? session.source[node.id] : nil
        let frame = state.frame(node)
        let scale = state.viewport.scale
        let active = state.selection.contains(node.id)
        let name = node.privateText != nil ? "个人推演" : source?.title ?? "内容引用已失效"
        let label = String((node.privateText ?? source?.text ?? node.id.uuidString).prefix(800))
        return BoardCard(node: node, item: source, active: active, resizable: active && state.selection.count == 1)
            .frame(width: frame.width / scale, height: frame.height / scale)
            .scaleEffect(scale)
            .position(frame.centerPoint)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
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
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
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

    @ViewBuilder private var preview: some View {
        if let url = item?.attachment, BoardAsset.supports(url) {
            BoardAsset(url: url, revision: item?.revision ?? "", compact: true, libraryRoot: item?.libraryRoot)
        } else if let text = node.privateText ?? item?.text {
            if text.isEmpty {
                Text(node.privateText == nil ? "暂无内容" : "双击写下推演").foregroundStyle(.secondary)
            } else if text.utf8.count > 2_048 {
                VStack(alignment: .leading) {
                    Text(String(text.prefix(320))).lineLimit(4)
                    Text("长文预览，打开查看全文").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                MathText(text, size: 15)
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

    var body: some View {
        Canvas { context, _ in
            let camera = state.viewport
            let moving = state.offset != .zero || state.resizeTarget != nil
            let ordinary = moving ? indices.filter { !state.selection.contains(state.layout.nodes[$0].id) } : indices
            let rectangles = state.index.rectangles(at: ordinary)
            let dense = indices.count > 1_000 || camera.scale < 0.12
            // Batch all unselected geometry under one transform. In a dense
            // overview a separate anti-aliased outline per item costs more than
            // the detail view and obscures the gaps between adjacent items.
            context.drawLayer { layer in
                layer.translateBy(x: camera.translation.x, y: camera.translation.y)
                layer.scaleBy(x: camera.scale, y: camera.scale)
                let path = CGMutablePath()
                path.addRects(rectangles)
                if dense {
                    layer.fill(Path(path), with: .color(Color.secondary.opacity(0.6)), style: FillStyle(antialiased: false))
                } else {
                    layer.fill(Path(path), with: .color(Color(nsColor: .textBackgroundColor)))
                    layer.stroke(Path(path), with: .color(.secondary), lineWidth: 1 / camera.scale)
                }
            }
            let highlighted = CGMutablePath()
            if state.selection.count < indices.count {
                highlighted.addRects(state.selection.compactMap { state.node($0).map { state.frame($0) } })
            } else {
                highlighted.addRects(indices.compactMap { i in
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
