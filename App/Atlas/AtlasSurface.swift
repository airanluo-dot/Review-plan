import AppKit
import StudyAtlas
import SwiftUI

struct AtlasDrawing: NSViewRepresentable {
    let model: AtlasSession

    func makeNSView(context: Context) -> AtlasSurface {
        let surface = AtlasSurface(frame: .zero)
        surface.model = model
        model.surface = surface
        surface.setAccessibilityIdentifier("atlas.surface")
        surface.setAccessibilityElement(true)
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityHelp("方向键浏览，回车打开，空格拖动平移，Command 加减缩放。")
        return surface
    }

    func updateNSView(_ view: AtlasSurface, context: Context) {
        view.setAccessibilityLabel(model.mode?.title ?? "资料视图")
        view.setAccessibilityEnabled(context.environment.isEnabled)
        view.enabled = context.environment.isEnabled
        if model.surface !== view { model.surface = view }
    }

    static func dismantleNSView(_ view: AtlasSurface, coordinator: ()) {
        view.interruptInput()
        if view.model?.surface === view { view.model?.surface = nil }
        view.model = nil
        view.setAccessibilityChildren([])
    }
}

@MainActor final class AtlasSurface: NSView {
    weak var model: AtlasSession?
    var enabled = true {
        didSet { if enabled != oldValue { invalidateMap() } }
    }
    private var hits = [AtlasHit]()
    let driver = AtlasDisplayDriver()
    private var grip = AtlasGrip()
    private var lastWheel: TimeInterval = -.infinity
    private let resources = AtlasResources()
    private var generation: UUID?

    private var hovered: String?
    private var gesture: Gesture?
    private var spaceDown = false
    private var tracking: NSTrackingArea?
    private var previousAX = [String: AtlasElement]()
    private var childOrder = [String]()
    private var spokenSelection: String?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { interruptInput() }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowMoved), name: NSWindow.didMoveNotification, object: window)
        }
        invalidateMap()
    }

    @objc private func windowMoved(_ notification: Notification) { invalidateMap() }

    @objc private func occlusionChanged(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true {
            invalidateMap()
        } else {
            grip.end()
            driver.finish()
        }
    }

    func stage(_ trace: AtlasTrace) { resources.stage(trace) }

    private struct Gesture {
        let start: CGPoint
        var last: CGPoint
        let stretch: Double?
        let panOnly: Bool
        var moved = false
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    func invalidateMap() { needsDisplay = true }

    func interruptInput(commit: Bool = true) {
        grip.end()
        driver.interrupt(commitInput: commit)
        lastWheel = -.infinity
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateMap()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let model, let graph = model.projection else {
            NSColor.textBackgroundColor.setFill()
            dirtyRect.fill()
            return
        }
        let content: AtlasContent
        if model.mode == .timeline {
            guard let layout = model.layout else {
                NSColor.textBackgroundColor.setFill()
                dirtyRect.fill()
                return
            }
            content = .timeline(layout)
        } else if let transition = driver.frame {
            content = .folding(transition)
        } else {
            content = .tree(graph.canopy)
        }
        if generation != graph.generation {
            resources.clear()
            generation = graph.generation
        }
        hits = content.draw(
            in: context, size: bounds.size, appearance: effectiveAppearance,
            tree: graph.tree, camera: driver.camera ?? model.drawingCamera, selected: model.selected,
            highlights: model.highlights, hovered: hovered, resources: resources)
        refreshAccessibility(projection: graph)
        if window?.firstResponder === self, window?.isKeyWindow == true {
            NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.52).setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1
            path.stroke()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let updated = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil)
        tracking = updated
        addTrackingArea(updated)
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    private func hit(_ point: CGPoint) -> AtlasHit? { hits.last { $0.frame.contains(point) } }

    func nodeCenter(at point: CGPoint) -> CGPoint? {
        guard let key = hit(point)?.single else { return nil }
        return model?.point(key)
    }

    private func overSpine(_ point: CGPoint) -> Bool {
        guard let model, model.mode == .timeline else { return false }
        return abs(model.drawingCamera.project(.zero, size: bounds.size).x - point.x) < 32
    }

    override func mouseMoved(with event: NSEvent) {
        guard enabled else { return }
        let location = point(event)
        let current = hit(location)
        let key = current?.representative
        if hovered != key {
            hovered = key
            if let current, current.ids.count > 1 {
                toolTip = "放大查看 \(current.ids.count) 项"
            } else if let key, let item = model?.projection?.tree.nodes[key] {
                toolTip = item.path.isEmpty ? "全部资料" : item.path
            } else {
                toolTip = nil
            }
            invalidateMap()
        }
        if spaceDown {
            NSCursor.openHand.set()
        } else if current != nil {
            NSCursor.pointingHand.set()
        } else if overSpine(location) {
            NSCursor.resizeUpDown.set()
        } else {
            NSCursor.openHand.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        toolTip = nil
        NSCursor.arrow.set()
        invalidateMap()
    }

    override func mouseDown(with event: NSEvent) {
        guard enabled, let model else { return }
        interruptInput()
        window?.makeFirstResponder(self)
        let location = point(event)
        let item = hit(location)
        let stretch = !spaceDown && item == nil && overSpine(location) ? model.time.expansion : nil
        gesture = Gesture(start: location, last: location, stretch: stretch, panOnly: spaceDown)
        if item == nil { (stretch == nil ? NSCursor.closedHand : NSCursor.resizeUpDown).set() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard enabled, var gesture, let model else { return }
        let p = point(event)
        if !gesture.moved && hypot(p.x - gesture.start.x, p.y - gesture.start.y) < 2.5 { return }
        gesture.moved = true
        if let stretch = gesture.stretch {
            driver.scrub(self, to: stretch + (p.y - gesture.start.y) / 112, at: gesture.start, card: nil)
        } else {
            model.pan(CGSize(width: p.x - gesture.last.x, height: p.y - gesture.last.y))
            NSCursor.closedHand.set()
        }
        gesture.last = p
        self.gesture = gesture
    }

    override func mouseUp(with event: NSEvent) {
        guard let gesture, let model else { return }
        self.gesture = nil
        if gesture.stretch != nil { interruptInput() }
        defer { model.persist(); mouseMoved(with: event) }
        guard enabled, !gesture.moved, !gesture.panOnly else { return }
        let p = point(event)
        guard let hit = hit(p) else { model.select(nil); return }
        if let id = hit.single {
            if hit.fold?.contains(p) == true {
                model.toggleFold(id)
            } else if event.clickCount >= 2 {
                model.open(id)
            } else {
                model.select(id)
            }
        } else {
            magnify(hit)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { super.otherMouseDown(with: event); return }
        interruptInput()
        let p = point(event)
        gesture = Gesture(start: p, last: p, stretch: nil, panOnly: true)
        window?.makeFirstResponder(self)
    }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { mouseUp(with: event) }

    private func magnify(_ hit: AtlasHit) {
        guard let model, !hit.ids.isEmpty else { return }
        let key = hit.representative
        guard let p = model.point(key) else { return }
        interruptInput()
        model.select(key)
        let pixel = model.drawingCamera.project(p, size: bounds.size)
        driver.zoom(self, by: 1.8, at: pixel, destination: model.center)
    }

    override func scrollWheel(with event: NSEvent) {
        guard enabled, let model else { return }
        let wheel = !event.hasPreciseScrollingDeltas
        let factor: CGFloat = wheel ? 14 : 1
        let dy = event.scrollingDeltaY * factor
        let command = event.modifierFlags.contains(.command)
        let zoom =
            command || event.modifierFlags.contains(.option) || (wheel && !event.modifierFlags.contains(.shift))
        let ended =
            !event.phase.intersection([.ended, .cancelled]).isEmpty
            || !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty
        if zoom {
            let began = event.phase.contains(.began) || event.timestamp - lastWheel > 0.20
            lastWheel = event.timestamp
            if dy != 0 {
                adjustPrimary(
                    stops: dy / (command ? 160 : 145), at: point(event), began: began,
                    spatial: command, discrete: wheel)
            }
        } else {
            interruptInput()
            model.pan(CGSize(width: event.scrollingDeltaX * factor, height: dy))
        }
        if ended {
            if !wheel { driver.interrupt() }
            if !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty { grip.end() }
            model.persist()
        }
    }

    private func adjustPrimary(stops: Double, at pixel: CGPoint, began: Bool, spatial: Bool, discrete: Bool) {
        guard let model else { return }
        let temporal = model.mode == .timeline && !spatial
        let anchor = grip.update(at: pixel, began: began, candidate: temporal ? hit(pixel)?.representative : nil)
        if temporal {
            if discrete {
                driver.stretch(self, by: stops, at: anchor.point, card: anchor.id)
            } else {
                driver.scrub(self, by: stops, at: anchor.point, card: anchor.id)
            }
        } else if discrete {
            driver.zoom(self, by: stops, at: anchor.point)
        } else {
            driver.interrupt()
            model.zoom(stops: stops, at: anchor.point)
        }
    }

    override func magnify(with event: NSEvent) {
        guard enabled, let model else { return }
        if event.phase.contains(.began) { interruptInput() }
        let stops = log2(max(0.01, Double(1 + event.magnification)))
        adjustPrimary(
            stops: stops, at: point(event), began: event.phase.contains(.began),
            spatial: event.modifierFlags.contains(.command), discrete: false)
        if !event.phase.intersection([.ended, .cancelled]).isEmpty {
            interruptInput()
            model.persist()
        }
    }

    override func smartMagnify(with event: NSEvent) {
        interruptInput()
        if let hit = hit(point(event)) {
            if let id = hit.single { model?.reveal(id) } else { magnify(hit) }
        } else {
            model?.fit()
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        invalidateMap()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        spaceDown = false
        gesture = nil
        model?.persist()
        invalidateMap()
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, enabled, event.modifierFlags.contains(.command),
            !event.modifierFlags.contains(.option)
        else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "+", "=": model?.zoom(stops: 0.35)
        case "-": model?.zoom(stops: -0.35)
        case "0": model?.fit()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let model, enabled, event.modifierFlags.intersection([.command, .control]).isEmpty else {
            super.keyDown(with: event); return
        }
        let shift = event.modifierFlags.contains(.shift)
        let option = event.modifierFlags.contains(.option)
        let amount: CGFloat = shift ? 120 : 40
        if event.keyCode == 49 { spaceDown = true; NSCursor.openHand.set(); return }
        if spaceDown || shift {
            switch event.keyCode {
            case 123: model.pan(.init(width: amount, height: 0)); return
            case 124: model.pan(.init(width: -amount, height: 0)); return
            case 125: model.pan(.init(width: 0, height: -amount)); return
            case 126: model.pan(.init(width: 0, height: amount)); return
            default: break
            }
        }
        switch event.keyCode {
        case 36, 76: if let id = model.selected { model.open(id) }
        case 53:
            // Escape belongs to the frontmost transient surface. Returning to
            // study is an explicit action (Back or Command-1), never a side
            // effect of dismissing a popover while a directory is updating.
            if model.owner?.showsLibraryWarnings == true {
                model.owner?.showsLibraryWarnings = false
            } else if model.showsNavigator {
                model.showsNavigator = false
            } else if model.showsHelp {
                model.showsHelp = false
            } else if model.selected != nil {
                model.select(nil)
            } else if model.scope != AtlasTree.root {
                model.isolate(AtlasTree.root)
            }
        case 123, 124, 125, 126:
            if option && model.mode == .timeline {
                model.stretch(
                    to: model.time.expansion + ((event.keyCode == 126 || event.keyCode == 124) ? 0.5 : -0.5))
            } else if model.mode == .tree, let item = model.selectedNode, event.keyCode == 126 {
                if model.folded.contains(item.id) {
                    model.toggleFold(item.id)
                } else if let id = item.children.first {
                    model.reveal(id)
                }
            } else if model.mode == .tree, let item = model.selectedNode, event.keyCode == 125,
                item.id != model.scope, let parent = item.parent
            {
                model.reveal(parent)
            } else {
                model.step(event.keyCode == 123 || event.keyCode == 126 ? -1 : 1)
            }
        case 115: if let id = model.ordered.first { model.reveal(id) }
        case 119: if let id = model.ordered.last { model.reveal(id) }
        default: super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceDown = false; mouseMoved(with: event) } else { super.keyUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard enabled, let model else { return nil }
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        func add(_ name: String, _ action: Selector) {
            let entry = NSMenuItem(title: name, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        if let id = hit(point(event))?.single, let node = model.projection?.tree.nodes[id] {
            model.select(id)
            add(node.isFile ? "打开资料" : "只看此分支", #selector(openSelected))
            if !node.isFile && !node.children.isEmpty {
                add(model.folded.contains(id) ? "展开分支" : "折叠分支", #selector(foldSelected))
            }
            if node.kind == .loose && model.owner?.writable == true {
                add("导入副本…", #selector(importCopy))
            }
            if model.canEditTime { add("设置个人时间…", #selector(editDate)) }
            add("定位到所选项", #selector(revealSelected))
            menu.addItem(.separator())
        }
        add("适合窗口", #selector(fitAll))
        if model.mode == .timeline { add("反转时间顺序", #selector(reverseOrder)) }
        if model.scope != AtlasTree.root { add("显示整个资料库", #selector(wholeLibrary)) }
        return menu
    }

    @objc private func openSelected() { if let id = model?.selected { model?.open(id) } }
    @objc private func foldSelected() { if let id = model?.selected { model?.toggleFold(id) } }
    @objc private func revealSelected() { if let id = model?.selected { model?.reveal(id) } }
    @objc private func importCopy() { model?.importSelectedCopy() }
    @objc private func editDate() { model?.editTime() }
    @objc private func fitAll() { model?.fit() }
    @objc private func reverseOrder() { model?.reverse() }
    @objc private func wholeLibrary() { model?.isolate(AtlasTree.root) }

    private func refreshAccessibility(projection: AtlasProjection) {
        guard let window, let model else { return }
        var updated = [String: AtlasElement]()
        var order = [String]()
        order.reserveCapacity(hits.count)
        updated.reserveCapacity(hits.count)
        let screenRect = window.convertToScreen(convert(bounds, to: nil))
        let sx = screenRect.width / max(1, bounds.width)
        let sy = screenRect.height / max(1, bounds.height)
        for hit in hits where !hit.ids.isEmpty {
            let clipped = hit.frame.intersection(bounds)
            guard !clipped.isNull, !clipped.isEmpty else { continue }
            let id = hit.single ?? "summary:\(hit.representative)"
            let element = previousAX[id] ?? AtlasElement()
            if previousAX[id] == nil {
                element.setAccessibilityParent(self)
                element.setAccessibilityRole(.button)
                element.setAccessibilityElement(true)
                element.setAccessibilityIdentifier("atlas.node." + id)
            }
            if element.available != enabled {
                element.available = enabled
                element.setAccessibilityEnabled(enabled)
            }
            // This surface is flipped. One window conversion is enough for
            // the entire map, including live resizing on a second screen.
            let frame = CGRect(
                x: screenRect.minX + (clipped.minX - bounds.minX) * sx,
                y: screenRect.maxY - (clipped.maxY - bounds.minY) * sy,
                width: clipped.width * sx, height: clipped.height * sy)
            if element.currentFrame != frame {
                element.currentFrame = frame
                element.setAccessibilityFrame(frame)
            }
            if let key = hit.single, let node = projection.tree.nodes[key] {
                let time = projection.times[key]
                let missingTime = projection.undatedIDs.contains(key)
                let canEdit = time?.canOverride == true || missingTime
                if element.title != node.title || element.date != time?.date || element.count != node.fileCount
                    || element.canEdit != canEdit || element.folded != model.folded.contains(key)
                {
                    element.title = node.title
                    element.date = time?.date
                    element.count = node.fileCount
                    element.canEdit = canEdit
                    element.folded = model.folded.contains(key)
                    element.setAccessibilityLabel(node.spokenTitle)
                    element.setAccessibilityValue(
                        time?.date.formatted(date: .numeric, time: .standard)
                            ?? (missingTime ? "时间待补" : "\(node.fileCount) 份资料"))
                    element.press = { [weak self] in
                        guard let self, self.enabled else { return }
                        self.model?.select(key)
                    }
                    var actions = [
                        NSAccessibilityCustomAction(name: node.isFile ? "打开资料" : "只看此分支") { [weak self] in
                            guard let self, self.enabled else { return false }
                            self.model?.open(key); return true
                        }
                    ]
                    if !node.isFile && !node.children.isEmpty {
                        actions.append(
                            NSAccessibilityCustomAction(name: element.folded ? "展开分支" : "折叠分支") { [weak self] in
                                guard let self, self.enabled else { return false }
                                self.model?.toggleFold(key); return true
                            })
                    }
                    if element.canEdit {
                        actions.append(
                            NSAccessibilityCustomAction(name: "设置个人时间") { [weak self] in
                                guard let self, self.enabled else { return false }
                                self.model?.select(key); self.model?.editTime(); return true
                            })
                    }
                    element.setAccessibilityCustomActions(actions)
                }
                let active = model.selected == id
                if element.active != active {
                    element.active = active
                    element.setAccessibilitySelected(active)
                }
            } else {
                if element.count != hit.ids.count {
                    element.count = hit.ids.count
                    element.setAccessibilityLabel("放大查看 \(hit.ids.count) 项")
                }
                if element.press == nil {
                    let key = hit.representative
                    element.press = { [weak self] in
                        guard let self, self.enabled,
                            let current = self.hits.first(where: { $0.single == nil && $0.representative == key })
                        else { return }
                        self.magnify(current)
                    }
                }
            }
            updated[id] = element
            order.append(id)
        }
        previousAX = updated
        if order != childOrder {
            childOrder = order
            setAccessibilityChildren(order.compactMap { updated[$0] })
        }
        let label = model.selectedNode?.title ?? "未选择"
        if label != spokenSelection { spokenSelection = label; setAccessibilityValue(label) }
    }
}

@MainActor private final class AtlasElement: NSAccessibilityElement {
    var currentFrame: CGRect?
    var available: Bool?
    var active: Bool?
    var title: String?
    var date: Date?
    var count = 0
    var canEdit = false
    var folded = false
    var press: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        press()
        return true
    }
}

private extension AtlasNode {
    var spokenTitle: String {
        guard kind == .attachment || kind == .loose, !fileExtension.isEmpty else { return title }
        let base = (title as NSString).deletingPathExtension
        let type: String
        switch fileExtension {
        case "txt": type = "纯文本文档"
        case "md", "markdown": type = "Markdown 文档"
        case "pdf": type = "PDF 文档"
        default: type = fileExtension.uppercased() + " 文件"
        }
        return base + "，" + type
    }
}
