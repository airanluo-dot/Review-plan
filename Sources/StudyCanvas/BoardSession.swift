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
    private(set) var blocked = Set<UUID>()
    @Published var confirmingRemoval = false
    private var removalIDs = Set<UUID>()
    @Published var showsPalette = false
    @Published var sheet: BoardSheet?
    @Published var isDropTarget = false
    @Published var focused = false
    @Published private(set) var editing: UUID?
    private var originalText = ""
    private var pendingViewport: Task<Void, Never>?
    private var hasInitialSize = false
    private var lastInput: CanvasLayout

    weak var surface: NSView?
    weak var undo: UndoManager?
    var write: ((CanvasLayout) -> Void)?
    var choose: ((UUID?) -> Void)?
    private var lastReported: UUID?
    private var didReport = false

    init(items: [CanvasItem], layout: CanvasLayout, selection: UUID?) {
        let catalog = Self.sources(items, layout: layout)
        self.items = catalog.items
        source = catalog.source
        blocked = catalog.blocked
        lastInput = layout
        var prepared = layout
        prepared.include(items)
        state = CanvasInteraction(layout: prepared, selection: selection)
    }

    private static func sources(_ items: [CanvasItem], layout: CanvasLayout)
        -> (items: [CanvasItem], source: [UUID: CanvasItem], blocked: Set<UUID>)
    {
        // An incoming block must never be associated with a private text object,
        // or arbitrarily chosen from contradictory copies of the same ID.
        var seen = Set(layout.nodes.lazy.filter { $0.privateText != nil }.map(\.id))
        var blocked = Set<UUID>()
        for item in items where !seen.insert(item.id).inserted { blocked.insert(item.id) }
        let safe = blocked.isEmpty ? items : items.filter { !blocked.contains($0.id) }
        return (safe, Dictionary(uniqueKeysWithValues: safe.map { ($0.id, $0) }), blocked)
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
        let itemsChanged = items != self.items || !blocked.isEmpty
        let external = layout != lastInput && layout != state.layout
        if itemsChanged || external {
            let catalog = Self.sources(items, layout: external ? layout : state.layout)
            self.items = catalog.items
            source = catalog.source
            blocked = catalog.blocked
        }
        lastInput = layout
        var incoming = external ? layout : state.layout
        if itemsChanged || external { incoming.include(items) }
        if incoming != state.layout {
            if external {
                pendingViewport?.cancel()
                pendingViewport = nil
                // Never replay a stale edit over a newer state from another window.
                undo?.removeAllActions(withTarget: self)
                editing = nil
                confirmingRemoval = false
                removalIDs = []
            }
            state.replace(with: incoming)
        }
        if state.primary == nil, let selection, source[selection] != nil {
            state.select([selection])
        }
        publishSelection(persistFocus: false)
    }

    func updateSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != state.size else { return }
        let wasVisible = state.primaryNode.map { state.screen.contains(state.frame($0)) } ?? false
        let fresh = !hasInitialSize && lastInput.viewport == CanvasViewport() && lastInput.selectedNoteID == nil
        state.size = size
        hasInitialSize = true
        guard fresh || wasVisible, !state.isDragging, editing == nil else { return }
        if fresh, lastInput.nodes.isEmpty {
            var grid = state.layout
            grid.seedGrid(in: size)
            if grid != state.layout { state.replace(with: grid) }
        }
        let target = state.primaryNode ?? state.layout.nodes.first
        guard let target else { return }
        let frame = state.frame(target)
        // Keep the leading margin when the window is too narrow for a full card.
        let ratio = min((size.width - 48) / frame.width, (size.height - 48) / frame.height)
        if ratio > 0 && ratio < 1 { state.zoom(factor: ratio, at: frame.origin) }
        if !state.screen.contains(state.frame(target)) { state.reveal(target.id) }
    }

    func disconnect() {
        finishEditing()
        finishViewport()
        undo?.removeAllActions(withTarget: self)
        write = nil
        choose = nil
        didReport = false
    }

    func focus() {
        guard let surface, let window = surface.window, window.firstResponder !== surface else { return }
        window.makeFirstResponder(surface)
    }

    private func save() {
        pendingViewport?.cancel()
        pendingViewport = nil
        guard state.layout != lastInput else { return }
        lastInput = state.layout
        write?(state.layout)
    }

    func finishViewport() {
        if pendingViewport != nil { save() }
    }

    private func scheduleViewportSave() {
        pendingViewport?.cancel()
        pendingViewport = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled { self?.save() }
        }
    }

    private func registerUndo(_ previous: CanvasLayout, name: String) {
        if undo == nil { undo = surface?.window?.undoManager }
        guard previous != state.layout, let undo else { return }
        let change = CanvasLayout.Undo(target: previous, current: state.layout)
        undo.registerUndo(withTarget: self) { session in
            // AppKit executes scene undo on the main thread. The inverse must
            // register synchronously while UndoManager is still undoing.
            MainActor.assumeIsolated {
                let current = session.state.layout
                let restored = change.applied(to: current)
                session.state.replace(with: restored)
                session.publishSelection()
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
        publishSelection()
        registerUndo(previous, name: name)
        save()
    }

    func startEditing(_ id: UUID) {
        guard let text = state.node(id)?.privateText else { return }
        state.select([id])
        state.reveal(id)
        originalText = text
        editing = id
        publishSelection()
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
        if reveal { state.reveal(id); save() }
        publishSelection()
    }

    private func publishSelection(persistFocus: Bool = true) {
        if persistFocus, !state.isDragging, state.layout.selectedNoteID != lastInput.selectedNoteID { save() }
        guard let choose else { return }
        // Only a single live course reference is a valid target for course
        // commands. The reader owns its separate, resumable reading anchor.
        let target = state.selection.count == 1 && editing == nil ? primaryItem?.id : nil
        guard !didReport || target != lastReported else { return }
        didReport = true
        lastReported = target
        choose(target)
    }

    func begin(at point: CGPoint, panning: Bool, extending: Bool) {
        finishEditing()
        state.begin(at: point, panning: panning, extending: extending)
        if !panning { publishSelection() }
    }

    func drag(to point: CGPoint, snapping: Bool) {
        state.drag(to: point, snapping: snapping)
        if state.marquee != nil { publishSelection() }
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
        if state.isDragging { state.cancel() } else { state.select([]) }
        publishSelection()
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
        let center = state.placement(at: point)
        edit("放置课程内容") { $0.place(current, centeredAt: center) }
        select(item.id, reveal: center != state.viewport.world(point))
        focus()
    }

    func confirmRemoval() {
        let ids = removalIDs
        removalIDs = []
        confirmingRemoval = false
        edit(BoardAction.remove.title) { $0.remove(ids) }
        focus()
    }

    func relink(_ missing: UUID, to item: CanvasItem) {
        guard source[missing] == nil, !blocked.contains(missing), source[item.id] != nil else { return }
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
            let placement = state.notePlacement()
            edit(action.title) {
                let note = $0.addNote(centeredAt: placement.center)
                $0.selectedNoteID = note
                $0.viewport = placement.viewport
            }
            if let added = state.layout.selectedNoteID { startEditing(added) }
        case .open:
            guard let node = state.primaryNode else { return }
            if node.privateText != nil {
                startEditing(node.id)
            } else if primaryItem != nil {
                sheet = .detail(node.id)
            } else {
                sheet = .relink(node.id)
            }
        case .remove:
            if state.selection.contains(where: { state.node($0)?.privateText?.isEmpty == false }) {
                removalIDs = state.selection
                confirmingRemoval = true
            } else {
                edit(action.title) { $0.remove(state.selection) }
            }
        case .copy:
            let text = state.layout.nodes.filter { state.selection.contains($0.id) }
                .compactMap { $0.privateText ?? source[$0.id]?.text }.joined(separator: "\n\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .all: state.select(Set(state.layout.nodes.map(\.id))); publishSelection()
        case .zoomIn, .zoomOut, .actual:
            let factor: CGFloat = action == .actual ? 1 / state.viewport.scale : (action == .zoomIn ? 1.25 : 0.8)
            zoom(factor, at: center)
            finishViewport()
        case .fit, .center:
            state.fit(selected: action == .center)
            save()
        case let .arrange(kind): edit(action.title) { $0.arrange(kind, ids: state.selection) }
        case .grow, .shrink:
            let factor: CGFloat = action == .grow ? 1.2 : 1 / 1.2
            edit(action.title) { $0.scaleObjects(state.selection, factor: factor) }
        case .help: sheet = .help
        }
    }

    func canPerform(_ action: BoardAction) -> Bool {
        guard editing == nil, sheet == nil, !confirmingRemoval, !state.isDragging else { return false }
        switch action {
        case .fit, .all: return !state.layout.nodes.isEmpty
        case .open: return state.selection.count == 1
        case .copy: return state.selection.contains { source[$0] != nil || state.node($0)?.privateText != nil }
        case .center, .grow, .shrink, .remove: return !state.selection.isEmpty
        case let .arrange(kind): return state.selection.count >= kind.minimumCount
        case .zoomIn: return state.viewport.scale < CanvasViewport.scaleRange.upperBound
        case .zoomOut: return state.viewport.scale > CanvasViewport.manualMinimum
        default: return true
        }
    }
}
#endif
