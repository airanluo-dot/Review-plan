import Foundation

enum CanvasArrangement: String, CaseIterable, Sendable {
    case row = "横向排列"
    case column = "纵向排列"
    case grid = "网格排列"
    case left = "左对齐"
    case centerX = "水平居中"
    case right = "右对齐"
    case top = "顶端对齐"
    case centerY = "垂直居中"
    case bottom = "底端对齐"
    case horizontal = "横向等距分布"
    case vertical = "纵向等距分布"
    case front = "移到最前"
    case back = "移到最后"

    var minimumCount: Int {
        switch self {
        case .front, .back: return 1
        case .horizontal, .vertical: return 3
        default: return 2
        }
    }
}

extension CanvasLayout {
    /// Fit a fresh board to the actual detail pane, not the outer window.
    /// Once the user has a saved layout we never reflow their objects.
    mutating func seedGrid(in size: CGSize) {
        guard !nodes.isEmpty, hiddenIDs.isEmpty, nodes.allSatisfy({ $0.privateText == nil }),
            size.width.isFinite, size.height.isFinite
        else { return }
        let gap = CanvasNode.gap
        let available = CGSize(width: size.width - 2 * gap, height: size.height - 2 * gap)
        let capacity = floor((available.width + gap) / (CanvasNode.minSize.width + gap))
        let preferred = Int(ceil(sqrt(Double(nodes.count))))
        let columns = min(preferred, Int(min(4, max(1, capacity))))
        let rows = (nodes.count + columns - 1) / columns
        let width = floor((available.width + gap) / CGFloat(columns)) - gap
        let height = floor((available.height + gap) / CGFloat(rows)) - gap
        let card = CGSize(
            width: min(CanvasNode.cardSize.width, max(CanvasNode.minSize.width, width)),
            height: height >= CanvasNode.minSize.height
                ? min(CanvasNode.cardSize.height, height)
                : CanvasNode.cardSize.height)
        guard CGFloat(rows - 1) * (card.height + gap) <= CanvasViewport.coordinateLimit else { return }
        for i in nodes.indices {
            let origin = CGPoint(
                x: CGFloat(i % columns) * (card.width + gap), y: CGFloat(i / columns) * (card.height + gap))
            nodes[i].frame = CGRect(origin: origin, size: card)
        }
    }

    mutating func arrange(_ action: CanvasArrangement, ids: Set<UUID>) {
        var active = nodes.indices.filter { ids.contains(nodes[$0].id) }
        guard active.count >= action.minimumCount else { return }
        switch action {
        case .front, .back:
            let selected = active.map { nodes[$0] }
            let other = nodes.filter { !ids.contains($0.id) }
            nodes = action == .front ? other + selected : selected + other
            return
        case .row, .horizontal:
            active.sort { (nodes[$0].frame.minX, $0) < (nodes[$1].frame.minX, $1) }
        case .column, .vertical, .grid:
            active.sort {
                (nodes[$0].frame.minY, nodes[$0].frame.minX, $0)
                    < (nodes[$1].frame.minY, nodes[$1].frame.minX, $1)
            }
        default: break
        }
        let selected = active.map { nodes[$0] }
        let bounds = selected.reduce(CGRect.null) { $0.union($1.frame) }
        let totalWidth = selected.reduce(CGFloat.zero) { $0 + $1.frame.width }
        let totalHeight = selected.reduce(CGFloat.zero) { $0 + $1.frame.height }
        let spaces = CGFloat(selected.count - 1)
        let xGap = action == .horizontal ? max(0, bounds.width - totalWidth) / spaces : CanvasNode.gap
        let yGap = action == .vertical ? max(0, bounds.height - totalHeight) / spaces : CanvasNode.gap
        let columns = Int(ceil(sqrt(Double(selected.count))))
        let maxWidth = selected.map(\.frame.width).max() ?? 0
        let maxHeight = selected.map(\.frame.height).max() ?? 0
        var cursor = bounds.origin
        var proposals = selected
        for i in selected.indices {
            let frame = selected[i].frame
            var origin = frame.origin
            switch action {
            case .left: origin.x = bounds.minX
            case .right: origin.x = bounds.maxX - frame.width
            case .top: origin.y = bounds.minY
            case .bottom: origin.y = bounds.maxY - frame.height
            case .centerX: origin.x = bounds.midX - frame.width / 2
            case .centerY: origin.y = bounds.midY - frame.height / 2
            case .row, .horizontal:
                origin.x = cursor.x
                if action == .row { origin.y = bounds.minY }
                cursor.x += frame.width + xGap
            case .column, .vertical:
                origin.y = cursor.y
                if action == .column { origin.x = bounds.minX }
                cursor.y += frame.height + yGap
            case .grid:
                origin.x = bounds.minX + CGFloat(i % columns) * (maxWidth + CanvasNode.gap)
                origin.y = bounds.minY + CGFloat(i / columns) * (maxHeight + CanvasNode.gap)
            case .front, .back: break
            }
            proposals[i].frame.origin = origin
        }
        guard proposals.allSatisfy(\.isValid) else { return }
        for (i, node) in zip(active, proposals) { nodes[i] = node }
    }
}
