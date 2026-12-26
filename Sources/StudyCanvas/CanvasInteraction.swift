import Foundation

/// Pointer events update preview geometry. Only the end of a drag commits a
/// layout edit, so one native undo step always reverses one gesture.
struct CanvasInteraction {
    private enum Gesture {
        case pan(start: CGPoint, original: CanvasViewport)
        case marquee(start: CGPoint, base: Set<UUID>, previous: Set<UUID>, primary: UUID?)
        case move(start: CGPoint, bounds: CGRect)
        case resize(start: CGPoint, id: UUID, size: CGSize)
    }

    private(set) var layout: CanvasLayout
    private(set) var index: CanvasIndex
    private(set) var selection = Set<UUID>()
    private(set) var primary: UUID?
    private(set) var marquee: CGRect?
    private(set) var guides = CanvasGuides()
    private(set) var offset = CGSize.zero
    private(set) var resizeTarget: (id: UUID, size: CGSize)?
    private var gesture: Gesture?
    var size = CGSize.zero

    init(layout: CanvasLayout, selection: UUID? = nil) {
        self.layout = layout
        index = CanvasIndex(layout.nodes)
        if let focused = selection ?? layout.selectedNoteID { select([focused], primary: focused) }
    }

    var viewport: CanvasViewport { layout.viewport }
    var screen: CGRect { CGRect(origin: .zero, size: size) }
    var visibleArea: CGRect { viewport.world(screen) }
    var isDragging: Bool { gesture != nil }
    var isPanning: Bool {
        if case .pan = gesture { return true }
        return false
    }

    var primaryNode: CanvasNode? { primary.flatMap { node($0) } }

    func node(_ id: UUID) -> CanvasNode? {
        index.index(of: id).map { layout.nodes[$0] }
    }

    func placement(at screenPoint: CGPoint) -> CGPoint {
        let proposed = viewport.world(screenPoint)
        let maxX = CanvasViewport.coordinateLimit - CanvasNode.maxSize.width
        let maxY = CanvasViewport.coordinateLimit - CanvasNode.maxSize.height
        return CGPoint(x: min(maxX, max(-maxX, proposed.x)), y: min(maxY, max(-maxY, proposed.y)))
    }

    /// The toolbar action should not cover the equation the student is using.
    /// Prefer a nearby vacancy and keep both objects in view when legible.
    func notePlacement() -> (center: CGPoint, viewport: CanvasViewport) {
        let center = placement(at: screen.centerPoint)
        let card = CanvasNode.cardSize
        let middle = CGRect(center: center, size: card)
        guard !index.bounds.isNull else { return (center, viewport) }
        let anchor = primaryNode?.frame ?? middle
        let gap = CanvasNode.gap
        let available = visibleArea
        func neighbors(_ rect: CGRect) -> [CGRect] {
            let points = [
                CGPoint(x: rect.maxX + gap, y: anchor.minY),
                CGPoint(x: anchor.minX, y: rect.maxY + gap),
                CGPoint(x: rect.minX - gap - card.width, y: anchor.minY),
                CGPoint(x: anchor.minX, y: rect.minY - gap - card.height),
            ]
            return points.map { CGRect(origin: $0, size: card) }
        }
        func free(_ frame: CGRect) -> Bool {
            abs(frame.origin.x) <= CanvasViewport.coordinateLimit
                && abs(frame.origin.y) <= CanvasViewport.coordinateLimit
                && index.query(frame.insetBy(dx: -gap / 3, dy: -gap / 3)).isEmpty
        }
        let nearby = neighbors(anchor).filter(free)
        let outer = neighbors(index.bounds).sorted {
            hypot($0.midX - anchor.midX, $0.midY - anchor.midY)
                < hypot($1.midX - anchor.midX, $1.midY - anchor.midY)
        }
        let frame =
            nearby.first { available.contains($0) }
            ?? (free(middle) ? middle : nil)
            ?? nearby.first
            ?? outer.first(where: free)
            ?? middle
        var camera = viewport
        if !available.contains(frame) || camera.scale < 0.5 {
            camera.fit(anchor.union(frame), in: size)
            if camera.scale < 0.65 { camera.fit(frame, in: size) }
        }
        return (frame.centerPoint, camera)
    }

    func hit(at point: CGPoint) -> UUID? {
        index.hit(at: viewport.world(point)).map { layout.nodes[$0].id }
    }

    func frame(_ node: CanvasNode) -> CGRect {
        var frame = node.frame
        if let resizeTarget, node.id == resizeTarget.id { frame.size = resizeTarget.size }
        if selection.contains(node.id) { frame = frame.offsetBy(dx: offset.width, dy: offset.height) }
        return viewport.screen(frame)
    }

    var visibleIndices: [Int] {
        var visible = index.visible(in: visibleArea, moving: selection, by: offset)
        if let resizeTarget, let i = index.index(of: resizeTarget.id), !visible.contains(i) {
            visible.append(i)
            visible.sort()
        }
        return visible
    }

    mutating func replace(with newLayout: CanvasLayout) {
        endPreview()
        let wasNote = layout.selectedNoteID
        layout = newLayout
        index = CanvasIndex(newLayout.nodes)
        if let note = newLayout.selectedNoteID {
            select([note], primary: note)
        } else if wasNote != nil {
            select([])
        } else {
            select(selection, primary: primary)
        }
    }

    mutating func editNote(_ id: UUID, text: String) {
        guard let i = index.index(of: id), layout.nodes[i].privateText != nil else { return }
        layout.nodes[i].privateText = text
    }

    mutating func select(_ ids: Set<UUID>, primary preferred: UUID? = nil) {
        selection = ids.filter { index.index(of: $0) != nil }
        if let preferred, selection.contains(preferred) {
            primary = preferred
        } else {
            primary = selection.max { (index.index(of: $0) ?? -1) < (index.index(of: $1) ?? -1) }
        }
        layout.selectedNoteID = selection.count == 1 && primaryNode?.privateText != nil ? primary : nil
    }

    mutating func step(by delta: Int, extend: Bool = false) {
        guard !layout.nodes.isEmpty else { return }
        let count = layout.nodes.count
        let start = primary.flatMap { index.index(of: $0) } ?? (delta > 0 ? -1 : 0)
        let id = layout.nodes[(start + delta % count + count) % count].id
        select(extend ? selection.union([id]) : [id], primary: id)
        reveal(id)
    }

    mutating func reveal(_ id: UUID) {
        guard let object = node(id) else { return }
        let target = viewport.screen(object.frame)
        guard !screen.contains(target) || viewport.scale < 0.5 else { return }
        layout.viewport.fit(object.frame, in: size)
    }

    mutating func fit(selected: Bool) {
        let bounds = selected ? index.bounds(of: selection) : index.bounds
        if !bounds.isNull { layout.viewport.fit(bounds, in: size) }
    }

    mutating func pan(by delta: CGSize) {
        guard !isDragging else { return }
        layout.viewport.pan(by: delta)
    }

    mutating func zoom(factor: CGFloat, at point: CGPoint) {
        guard !isDragging else { return }
        layout.viewport.zoom(factor: factor, at: point)
    }

    mutating func begin(at point: CGPoint, panning: Bool, extending: Bool) {
        endPreview()
        if panning {
            gesture = .pan(start: point, original: viewport)
            return
        }
        if let id = hit(at: point), let node = node(id) {
            let handleVisible = selection.count == 1 && selection.contains(id) && viewport.scale >= 0.38
            if extending {
                select(selection.symmetricDifference([id]), primary: id)
            } else if selection.contains(id) {
                primary = id
            } else {
                select([id], primary: id)
            }
            guard selection.contains(id) else { return }
            let frame = viewport.screen(node.frame)
            if handleVisible, point.x > frame.maxX - 14, point.y > frame.maxY - 14 {
                gesture = .resize(start: point, id: id, size: node.frame.size)
            } else {
                gesture = .move(start: point, bounds: index.bounds(of: selection))
            }
        } else {
            gesture = .marquee(
                start: point, base: extending ? selection : [], previous: selection, primary: primary)
            if !extending { select([]) }
        }
    }

    mutating func drag(to point: CGPoint, snapping: Bool) {
        guard point.x.isFinite, point.y.isFinite else { return }
        switch gesture {
        case let .pan(start, original):
            layout.viewport = original
            layout.viewport.pan(by: CGSize(width: point.x - start.x, height: point.y - start.y))
        case let .marquee(start, base, _, _):
            let rect = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y)
                .standardized
            marquee = rect
            let hits = index.query(viewport.world(rect)).map { layout.nodes[$0].id }
            select(base.union(hits))
        case let .move(start, bounds):
            offset = CGSize(
                width: (point.x - start.x) / viewport.scale,
                height: (point.y - start.y) / viewport.scale)
            let shifted = bounds.offsetBy(dx: offset.width, dy: offset.height)
            guides =
                snapping && viewport.scale >= 0.25
                ? index.snap(shifted, excluding: selection, in: visibleArea, tolerance: 5 / viewport.scale)
                : CanvasGuides()
            offset.width += guides.adjustment.width
            offset.height += guides.adjustment.height
        case let .resize(start, id, size):
            let width = size.width + (point.x - start.x) / viewport.scale
            let height = size.height + (point.y - start.y) / viewport.scale
            resizeTarget = (id, CanvasNode.clamped(CGSize(width: width, height: height)))
        case nil: break
        }
    }

    enum Change: String { case move = "移动画布对象", resize = "调整画布对象大小" }

    @discardableResult
    mutating func finish() -> Change? {
        defer { endPreview() }
        if let resizeTarget {
            layout.resize(resizeTarget.id, to: resizeTarget.size)
            index = CanvasIndex(layout.nodes)
            return .resize
        }
        if offset != .zero {
            layout.move(selection, by: offset)
            index = CanvasIndex(layout.nodes)
            return .move
        }
        return nil
    }

    mutating func cancel() {
        if case let .pan(_, original) = gesture { layout.viewport = original }
        if case let .marquee(_, _, previous, anchor) = gesture { select(previous, primary: anchor) }
        endPreview()
    }

    private mutating func endPreview() {
        offset = .zero
        resizeTarget = nil
        guides = CanvasGuides()
        marquee = nil
        gesture = nil
    }
}
