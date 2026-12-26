#if os(macOS)
import AppKit
import SwiftUI

struct BoardInput: NSViewRepresentable {
    let session: BoardSession
    let selectionDescription: String

    func makeNSView(context: Context) -> BoardSurface {
        let surface = BoardSurface(frame: .zero)
        surface.session = session
        session.surface = surface
        surface.registerForDraggedTypes([.string])
        surface.setAccessibilityElement(true)
        surface.setAccessibilityEnabled(context.environment.isEnabled)
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityLabel("自由画布")
        surface.setAccessibilityHelp("按 Tab 遍历对象，按回车键打开，按 Esc 取消选择。")
        surface.setAccessibilityIdentifier("canvas.surface")
        surface.describeSelection(selectionDescription)
        return surface
    }

    func updateNSView(_ view: BoardSurface, context: Context) {
        view.session = session
        session.surface = view
        view.setAccessibilityEnabled(context.environment.isEnabled)
        view.describeSelection(selectionDescription)
    }

    static func dismantleNSView(_ view: BoardSurface, coordinator: ()) {
        view.unregisterDraggedTypes()
        view.session = nil
    }
}

/// Transparent first responder over the rendered cards. All coordinates are
/// localized here before they reach the platform-independent gesture model.
@MainActor
final class BoardSurface: NSView {
    weak var session: BoardSession?
    private var lastDescription = ""
    private var leaveOnTab = false
    private var spaceDown = false {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    func describeSelection(_ text: String) {
        guard text != lastDescription else { return }
        lastDescription = text
        setAccessibilityValue(text)
        if window?.firstResponder === self {
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        leaveOnTab = false
        session?.focused = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        spaceDown = false
        session?.focused = false
        session?.finishViewport()
        return true
    }

    override func resetCursorRects() {
        if spaceDown {
            addCursorRect(bounds, cursor: session?.state.isPanning == true ? .closedHand : .openHand)
        } else {
            super.resetCursorRects()
        }
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        guard let session else { return }
        window?.makeFirstResponder(self)
        leaveOnTab = false
        let location = point(event)
        if !spaceDown, event.clickCount == 2, let hit = session.state.hit(at: location) {
            session.select(hit)
            session.perform(.open)
            return
        }
        let extending = !event.modifierFlags.intersection([.shift, .command]).isEmpty
        session.begin(at: location, panning: spaceDown, extending: extending)
        if spaceDown { window?.invalidateCursorRects(for: self) }
    }

    override func mouseDragged(with event: NSEvent) {
        session?.drag(to: point(event), snapping: !event.modifierFlags.contains(.option))
    }

    override func mouseUp(with event: NSEvent) {
        session?.finish()
        if spaceDown { window?.invalidateCursorRects(for: self) }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { super.otherMouseDown(with: event); return }
        window?.makeFirstResponder(self)
        session?.begin(at: point(event), panning: true, extending: false)
    }

    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { mouseDragged(with: event) } else { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { mouseUp(with: event) } else { super.otherMouseUp(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 14
        let delta = CGSize(width: event.scrollingDeltaX * multiplier, height: event.scrollingDeltaY * multiplier)
        if event.modifierFlags.contains([.command, .option]) {
            session?.zoom(exp(delta.height / 160), at: point(event))
        } else {
            session?.pan(delta)
        }
        if !event.phase.intersection([.ended, .cancelled]).isEmpty
            || !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty
        {
            session?.finishViewport()
        }
    }

    override func magnify(with event: NSEvent) {
        session?.zoom(max(0.05, 1 + event.magnification), at: point(event))
        if !event.phase.intersection([.ended, .cancelled]).isEmpty { session?.finishViewport() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let session, window?.firstResponder === self,
            event.modifierFlags.intersection([.command, .control, .option]) == .command
        else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "=", "+": session.perform(.zoomIn)
        case "-": session.perform(.zoomOut)
        case "a": session.perform(.all)
        case "c": session.perform(.copy)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let session, event.modifierFlags.intersection([.command, .control]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let shift = event.modifierFlags.contains(.shift)
        let amount: CGFloat = shift ? 10 : 1
        switch event.keyCode {
        case 49: spaceDown = true
        case 53:
            leaveOnTab = !session.state.isDragging
            session.escape()
        case 51, 117: session.perform(.remove)
        case 36, 76: session.perform(.open)
        case 48:
            // Esc clears the selection, allowing Tab to leave the canvas.
            if session.state.layout.nodes.isEmpty || (leaveOnTab && session.state.selection.isEmpty) {
                if shift { window?.selectPreviousKeyView(self) } else { window?.selectNextKeyView(self) }
            } else {
                session.step(by: shift ? -1 : 1, extend: event.modifierFlags.contains(.option))
            }
        case 123: session.nudge(CGSize(width: -amount, height: 0))
        case 124: session.nudge(CGSize(width: amount, height: 0))
        case 125: session.nudge(CGSize(width: 0, height: amount))
        case 126: session.nudge(CGSize(width: 0, height: -amount))
        default: super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        switch event.keyCode {
        case 49: spaceDown = false
        case 48, 123...126: session?.finishViewport()
        default: super.keyUp(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let session else { return nil }
        window?.makeFirstResponder(self)
        if let id = session.state.hit(at: point(event)), !session.state.selection.contains(id) {
            session.select(id)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func append(_ action: BoardAction, to target: NSMenu) {
            let item = NSMenuItem(title: action.title, action: #selector(menuAction(_:)), keyEquivalent: "")
            item.representedObject = action
            item.target = self
            item.isEnabled = session.canPerform(action)
            target.addItem(item)
        }
        for action: BoardAction in [.open, .copy, .note] { append(action, to: menu) }
        menu.addItem(.separator())
        for action: BoardAction in [.fit, .center] { append(action, to: menu) }
        let arrange = NSMenu(title: "排列与对齐")
        arrange.autoenablesItems = false
        for action in CanvasArrangement.allCases { append(.arrange(action), to: arrange) }
        let item = NSMenuItem(title: arrange.title, action: nil, keyEquivalent: "")
        item.submenu = arrange
        item.isEnabled = !session.state.selection.isEmpty
        menu.addItem(item)
        menu.addItem(.separator())
        append(.remove, to: menu)
        return menu
    }

    @objc private func menuAction(_ item: NSMenuItem) {
        if let action = item.representedObject as? BoardAction { session?.perform(action) }
    }

    private func droppedItem(_ sender: NSDraggingInfo) -> CanvasItem? {
        guard let text = sender.draggingPasteboard.string(forType: .string),
            let id = CanvasItem.reference(from: text)
        else { return nil }
        return session?.source[id]
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = droppedItem(sender) != nil
        session?.isDropTarget = valid
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { session?.isDropTarget = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        session?.isDropTarget = false
        guard let item = droppedItem(sender), let session else { return false }
        session.drop(item, at: convert(sender.draggingLocation, from: nil))
        return true
    }
}
#endif
