#if os(macOS)
import AppKit
import SwiftUI

/// One instance per lesson per window. Neither the undo target nor the input
/// responder is shared with another window.
@MainActor
final class BoardSession: ObservableObject {
    @Published private(set) var state: CanvasInteraction
    @Published private(set) var items: [CanvasItem]
    private(set) var source: [UUID: CanvasItem]
    @Published var showsPalette = false
    @Published var sheet: BoardSheet?
    @Published var isDropTarget = false
    @Published var focused = false
    @Published private(set) var editing: UUID?
    private var originalText = ""
    private var pendingViewport: Task<Void, Never>?
    private var hasInitialSize = false
    private let revealOnOpen: Bool

    weak var surface: NSView?
    weak var undo: UndoManager?
    var write: ((CanvasLayout) -> Void)?
    var choose: ((UUID) -> Void)?

    init(items: [CanvasItem], layout: CanvasLayout, selection: UUID?) {
        self.items = items
        source = Self.sources(items)
        revealOnOpen = layout.nodes.isEmpty
        var prepared = layout
        prepared.include(items)
        state = CanvasInteraction(layout: prepared, selection: selection)
    }

    private static func sources(_ items: [CanvasItem]) -> [UUID: CanvasItem] {
        Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var primaryItem: CanvasItem? {
        guard let node = state.primaryNode, node.privateText == nil else { return nil }
        return source[node.id]
    }

    var zoomLabel: String {
        let percent = state.viewport.scale * 100
        return percent < 1 ? "< 1%" : "\(Int(percent.rounded()))%"
    }

    func receive(items: [CanvasItem], layout: CanvasLayout, selection: UUID?) {
        let itemsChanged = items != self.items
        if itemsChanged {
            self.items = items
            source = Self.sources(items)
        }
        var incoming = layout
        if itemsChanged || incoming != state.layout { incoming.include(items) }
        if incoming != state.layout {
            pendingViewport?.cancel()
            // Invalidate stale undo operations before adopting another window's edits.
            undo?.removeAllActions(withTarget: self)
            editing = nil
            state.replace(with: incoming)
        }
        if let selection, source[selection] != nil, state.primary != selection {
            state.select([selection])
        }
    }

    func updateSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != state.size else { return }
        state.size = size
        if !hasInitialSize {
            hasInitialSize = true
            if revealOnOpen, let id = state.primary { state.reveal(id) }
        }
    }

    func disconnect() {
        finishEditing()
        if pendingViewport != nil { save() }
        undo?.removeAllActions(withTarget: self)
        write = nil
        choose = nil
    }

    func focus() {
        guard let surface, let window = surface.window, window.firstResponder !== surface else { return }
        window.makeFirstResponder(surface)
    }

    private func save() {
        pendingViewport?.cancel()
        pendingViewport = nil
        write?(state.layout)
    }

    private func scheduleViewportSave() {
        pendingViewport?.cancel()
        pendingViewport = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled { self?.save() }
        }
    }

    private func registerUndo(_ previous: CanvasLayout, name: String) {
        guard previous != state.layout, let undo else { return }
        let change = CanvasLayout.Undo(target: previous, current: state.layout)
        undo.registerUndo(withTarget: self) { session in
            // AppKit executes scene undo on the main thread. The inverse must
            // register synchronously while UndoManager is still undoing.
            MainActor.assumeIsolated {
                let current = session.state.layout
                let restored = change.applied(to: current)
                session.state.replace(with: restored)
                session.registerUndo(current, name: name)
                session.save()
            }
        }
        undo.setActionName(name)
    }

    func edit(_ name: String, _ block: (inout CanvasLayout) -> Void) {
        let previous = state.layout
        var next = previous
        block(&next)
        guard next != previous else { return }
        state.replace(with: next)
        registerUndo(previous, name: name)
        save()
    }

    func startEditing(_ id: UUID) {
        guard let text = state.node(id)?.privateText else { return }
        state.select([id])
        state.reveal(id)
        originalText = text
        editing = id
    }

    func changedText(_ text: String, id: UUID) {
        guard editing == id, state.node(id)?.privateText != text else { return }
        state.editNote(id, text: text)
        save()
    }

    func finishEditing() {
        guard let editing else { return }
        self.editing = nil
        var previous = state.layout
        previous.editNote(editing, text: originalText)
        registerUndo(previous, name: "编辑个人推演")
        originalText = ""
        save()
    }

    func pan(_ delta: CGSize) {
        guard editing == nil else { return }
        state.pan(by: delta)
        scheduleViewportSave()
    }

    func zoom(_ factor: CGFloat, at point: CGPoint) {
        guard editing == nil else { return }
        state.zoom(factor: factor, at: point)
        scheduleViewportSave()
    }

    func select(_ id: UUID, extending: Bool = false, reveal: Bool = false) {
        finishEditing()
        let selected = extending ? state.selection.symmetricDifference([id]) : [id]
        state.select(selected, primary: id)
        if reveal { state.reveal(id); scheduleViewportSave() }
        publishSelection()
    }

    private func publishSelection() {
        if let item = primaryItem { choose?(item.id) }
    }

    func begin(at point: CGPoint, panning: Bool, extending: Bool) {
        finishEditing()
        state.begin(at: point, panning: panning, extending: extending)
        if !panning { publishSelection() }
    }

    func drag(to point: CGPoint, snapping: Bool) {
        state.drag(to: point, snapping: snapping)
    }

    func finish() {
        guard state.isDragging else { return }
        let wasPanning = state.isPanning
        let previous = state.layout
        if let change = state.finish() {
            registerUndo(previous, name: change.rawValue)
            save()
        } else if wasPanning {
            save()
        }
        if !wasPanning { publishSelection() }
    }

    func escape() {
        if state.isDragging { state.cancel() }
        else { state.select([]) }
    }

    func step(by delta: Int, extend: Bool = false) {
        state.step(by: delta, extend: extend)
        publishSelection()
        scheduleViewportSave()
    }

    func nudge(_ delta: CGSize) {
        guard !state.selection.isEmpty else {
            pan(CGSize(width: -delta.width * 36, height: -delta.height * 36))
            return
        }
        edit("微调位置") { $0.move(state.selection, by: delta) }
    }

    func drop(_ item: CanvasItem, at point: CGPoint) {
        guard let current = source[item.id] else { return }
        finishEditing()
        let center = state.viewport.world(point)
        edit("放置课程内容") { $0.place(current, centeredAt: center) }
        select(item.id)
        focus()
    }

    func relink(_ missing: UUID, to item: CanvasItem) {
        guard source[missing] == nil, source[item.id] != nil else { return }
        edit("重新关联内容") { $0.relink(missing, to: item) }
        sheet = nil
        select(item.id, reveal: true)
    }

    func perform(_ action: BoardAction) {
        guard canPerform(action) else { return }
        if action != .palette { focus() }
        let center = state.screen.centerPoint
        switch action {
        case .palette: showsPalette.toggle()
        case .note:
            var added: UUID?
            edit(action.title) { added = $0.addNote(centeredAt: state.viewport.world(center)) }
            if let added { startEditing(added) }
        case .open:
            guard let node = state.primaryNode else { return }
            if node.privateText != nil { startEditing(node.id) }
            else if primaryItem != nil { sheet = .detail(node.id) }
            else { sheet = .relink(node.id) }
        case .remove: edit(action.title) { $0.remove(state.selection) }
        case .copy:
            let text = state.layout.nodes.filter { state.selection.contains($0.id) }
                .compactMap { $0.privateText ?? source[$0.id]?.text }.joined(separator: "\n\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .all: state.select(Set(state.layout.nodes.map(\.id))); publishSelection()
        case .zoomIn: zoom(1.25, at: center)
        case .zoomOut: zoom(0.8, at: center)
        case .actual: zoom(1 / state.viewport.scale, at: center)
        case .fit, .center:
            state.fit(selected: action == .center)
            save()
        case let .arrange(kind): edit(action.title) { $0.arrange(kind, ids: state.selection) }
        case .grow, .shrink:
            let factor: CGFloat = action == .grow ? 1.2 : 1 / 1.2
            edit(action.title) { layout in
                for node in state.layout.nodes where state.selection.contains(node.id) {
                    layout.resize(node.id, to: CGSize(width: node.frame.width * factor, height: node.frame.height * factor))
                }
            }
        case .help: sheet = .help
        }
    }

    func canPerform(_ action: BoardAction) -> Bool {
        guard editing == nil, sheet == nil, !state.isDragging else { return false }
        switch action {
        case .fit, .all: return !state.layout.nodes.isEmpty
        case .open: return state.selection.count == 1
        case .copy: return state.selection.contains { source[$0] != nil || state.node($0)?.privateText != nil }
        case .center, .grow, .shrink, .remove: return !state.selection.isEmpty
        case let .arrange(kind): return state.selection.count >= kind.minimumCount
        case .zoomIn: return state.viewport.scale < CanvasViewport.scaleRange.upperBound
        case .zoomOut: return state.viewport.scale > CanvasViewport.scaleRange.lowerBound
        default: return true
        }
    }
}
#endif
