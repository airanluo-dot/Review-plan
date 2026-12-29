import AppKit
import Observation
import StudyAtlas
import StudyCore
import StudyStore

@MainActor @Observable
final class AtlasSession {
    weak var owner: Session?
    var mode: AtlasMode?
    private(set) var projection: AtlasProjection?
    private(set) var pending = false
    private(set) var problem: String?
    private(set) var size: CGSize = .zero
    private(set) var treeCamera = AtlasCamera()
    private(set) var time = TimeViewport()
    private(set) var layout: Chronology.Layout?
    private(set) var selected: String?
    private(set) var folded = Set<String>()
    private(set) var scope = AtlasTree.root
    private(set) var fitsTree = true
    private(set) var fitsTime = true
    private(set) var matches = [String]()
    private(set) var highlights = Set<String>()
    private(set) var searching = false
    var searchText = ""
    var wantsSearchFocus = false
    var timeDraft: AtlasTimeDraft?
    var showsNavigator = false
    var showsHelp = false

    @ObservationIgnored weak var surface: AtlasSurface?
    @ObservationIgnored var requestedCopy: UUID?
    @ObservationIgnored private var lastSize: CGSize = .zero
    @ObservationIgnored private var projectionTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var layoutTask: Task<Void, Never>?
    @ObservationIgnored private var layoutCamera = AtlasCamera()
    var drawingCamera: AtlasCamera {
        mode == .timeline && layoutTask != nil ? layoutCamera : camera
    }
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var writeDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var pendingSearchJump = false
    @ObservationIgnored private var hitBlocks = [UUID: UUID]()
    private let restoration: AtlasRestoration

    init(owner: Session, location: LibraryLocation) {
        self.owner = owner
        restoration = AtlasRestoration(location)
        if let state = restoration.read(from: owner) {
            mode = state.mode
            scope = state.scope
            selected = state.selected
            folded = state.folded
            treeCamera = state.treeCamera
            time = state.timeline
            fitsTree = state.fitTree
            fitsTime = state.fitTime
            lastSize = state.size
        }
    }

    var selectedNode: AtlasNode? { selected.flatMap { projection?.tree.nodes[$0] } }
    var event: FileTime? { selected.flatMap { projection?.times[$0] } }
    var canEditTime: Bool {
        guard let selected, let projection else { return false }
        return projection.times[selected]?.canOverride == true || projection.undatedIDs.contains(selected)
    }
    var camera: AtlasCamera { mode == .timeline ? time.camera : treeCamera }
    var center: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }
    var empty: Bool {
        guard let projection else { return false }
        if mode == .timeline { return projection.timeline.events.isEmpty }
        return projection.tree.nodes[projection.scope]?.children.isEmpty == true
    }
    var ready: Bool { projection != nil && !pending && problem == nil && !empty }
    var currentIndex: Int? { selected.flatMap { matches.firstIndex(of: $0) } }
    var ordered: [String] {
        if mode == .tree { return projection?.canopy.placements.map(\.id) ?? [] }
        return projection?.timeline.identifiers(reversed: time.reversed) ?? []
    }

    func importSelectedCopy() {
        guard let node = selectedNode, node.kind == .loose, let owner, owner.writable,
            let root = owner.library?.root, owner.snapshot?.loose.contains(node.path) == true
        else { return }
        owner.importFiles([root.appendingPathComponent(node.path)], revealAtlasCopy: true)
    }

    func target(for plan: UpdatePlan, after value: Snapshot) -> String? {
        defer { requestedCopy = nil }
        guard requestedCopy == plan.id, plan.initialLessons.count == 1,
            let lesson = plan.initialLessons.first,
            let module = value.catalog.lessons.first(where: { $0.id == lesson.id })?.modules.first
        else { return nil }
        return AtlasTree.moduleKey(module.id)
    }

    func editTime(_ id: String? = nil) {
        guard timeDraft == nil, let projection, let key = id ?? selected,
            let item = projection.tree.nodes[key], item.isFile
        else { return }
        let value = projection.times[key]
        guard value?.canOverride == true || projection.undatedIDs.contains(key) else { return }
        timeDraft = AtlasTimeDraft(item: item, original: value, generation: projection.generation)
    }

    func activate(_ target: AtlasMode) {
        guard timeDraft == nil else { return }
        owner?.studyArea = nil
        owner?.studyTarget = nil
        noteInteraction()
        surface?.interruptInput()
        let entering = mode == nil
        let previous = mode
        mode = target
        timeDraft = nil
        if entering, let selectedModule = owner?.moduleID,
            let index = projection?.tree.id(lesson: nil, module: selectedModule),
            projection?.times[index] != nil
        {
            selected = index
        }
        if let snapshot = owner?.snapshot, snapshot.generation != projection?.generation {
            reload(snapshot, fit: false)
        } else if previous != target {
            if target == .tree, let selected, let projection,
                projection.times[selected] != nil, projection.canopy.placement(for: selected) == nil
            {
                // A file found on the timeline can be hidden by an earlier fold.
                // Reveal that same file, never substitute the enclosing folder.
                reveal(selected)
            } else {
                syncSelection()
            }
            if !searchText.isEmpty { search() }
            if let selected, !pending, let location = point(selected) {
                let p = camera.project(location, size: size)
                if !CGRect(origin: .zero, size: size).insetBy(dx: 55, dy: 35).contains(p) {
                    reveal(selected)
                }
            }
        }
        redraw()
        persist()
        DispatchQueue.main.async { [weak self] in self?.focusSurface() }
    }

    func close() {
        guard timeDraft == nil else { return }
        noteInteraction()
        surface?.interruptInput()
        showsNavigator = false
        showsHelp = false
        mode = nil
        searchTask?.cancel()
        searching = false
        pendingSearchJump = false
        wantsSearchFocus = false
        searchText = ""
        highlights = []
        matches = []
        hitBlocks = [:]
        persist()
    }

    func disconnect() {
        surface?.interruptInput()
        persist()
        projectionTask?.cancel()
        searchTask?.cancel()
        stopLayout()
        writeTask?.cancel()
        owner = nil
    }

    private func noteInteraction() {
        if let owner { restoration.interacted(in: owner.windowID) }
    }

    func persist() {
        writeTask?.cancel()
        writeTask = nil
        writeDeadline = nil
        guard let owner else { return }
        let state = AtlasPreferences(
            mode: mode, scope: scope, selected: selected, folded: folded, treeCamera: treeCamera,
            timeline: time, fitTree: fitsTree, fitTime: fitsTime, size: size == .zero ? lastSize : size)
        restoration.save(state, in: owner)
    }

    func redraw(save: Bool = true) {
        surface?.invalidateMap()
        guard save else { return }
        // One sleeper per gesture, not one cancelled task per trackpad event.
        writeDeadline = ContinuousClock.now.advanced(by: .milliseconds(170))
        guard writeTask == nil else { return }
        writeTask = Task { [weak self] in
            while let until = self?.writeDeadline {
                do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                if self?.writeDeadline == until {
                    self?.persist()
                    return
                }
            }
        }
    }

    func focusSurface() {
        guard let surface, let window = surface.window, !showsNavigator, timeDraft == nil, !showsHelp else {
            return
        }
        window.makeFirstResponder(surface)
    }

    func reload(_ snapshot: Snapshot, fit: Bool, revealID: String? = nil) {
        surface?.interruptInput()
        projectionTask?.cancel()
        let previous = projection
        let folding =
            mode == .tree && !fit && revealID == nil && previous?.generation == snapshot.generation
            && previous?.scope == scope && previous?.folded != folded
        if !folding { stopLayout() }
        let root = scope
        let hidden = folded
        pending = true
        problem = nil
        projectionTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                let result = try AtlasProjection(
                    snapshot: snapshot, cached: previous, root: root, folded: hidden, revealID: revealID)
                try Task.checkCancellation()
                let transition = folding ? previous.flatMap { CanopyFold(from: $0.canopy, to: result.canopy) } : nil
                return (result, transition)
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.owner?.library?.root == snapshot.root else { return }
            self.pending = false
            switch result {
            case .failure(let error):
                self.problem = error.localizedDescription
            case .success(let (content, transition)):
                let previousCamera = self.treeCamera
                let first = self.projection == nil
                let replaced = self.projection?.generation != content.generation
                if replaced, !fit, !self.fitsTime, let previous = self.layout {
                    self.time.hold(self.selected, in: previous, displayed: self.layoutCamera, size: self.size)
                }
                let previousPoint = self.selected.flatMap { self.projection?.canopy.placement(for: $0)?.center }
                let sameScope = self.scope == content.scope
                self.projection = content
                self.scope = content.scope
                self.folded = content.folded
                if let revealID { self.selected = content.tree.nodes[revealID]?.id }
                if self.selected == nil || (first && self.owner?.moduleID != nil && self.selectedNode == nil) {
                    self.selected = content.tree.id(lesson: self.owner?.lesson?.id, module: self.owner?.moduleID)
                }
                self.syncSelection()
                if fit { self.fitsTree = true; self.fitsTime = true }
                if !self.fitsTree, sameScope, let selected = self.selected, let previousPoint,
                    let location = content.canopy.placement(for: selected)?.center
                {
                    let point = self.treeCamera.project(previousPoint, size: self.size)
                    if CGRect(origin: .zero, size: self.size).contains(point) {
                        self.treeCamera.pin(location, to: point, size: self.size)
                    }
                }
                if folding && self.layout != nil {
                    // A folder's disclosure is local to the tree. In particular,
                    // do not rebuild all time segments on the main thread.
                    if self.fitsTree { self.treeCamera.fitTree(content.canopy.bounds, size: self.size) }
                    if let transition, let surface = self.surface, self.mode == .tree {
                        surface.driver.fold(
                            surface, transition: transition, from: previousCamera, to: self.treeCamera)
                    }
                } else {
                    self.layout = nil
                    self.reflow(resizingFrom: first ? self.lastSize : self.size)
                }
                if self.size != .zero {
                    self.lastSize = self.size
                    if replaced { self.recoverOutsideBounds() }
                }
                if let revealID, !fit, self.point(revealID) != nil {
                    self.reveal(revealID)
                }
                if !self.searchText.isEmpty { self.search() }
                self.redraw()
            }
        }
    }

    /// A new data set can be entirely outside a restored, highly magnified
    /// time range (for example after changing the date of the only document).
    /// Never interrupt a live pan through an intentional gap.
    private func recoverOutsideBounds() {
        guard let projection else { return }
        if !fitsTime, let layout, !layout.placements.isEmpty, time.pinnedID == nil,
            !layout.bounds.intersects(time.camera.visible(in: size))
        {
            fitsTime = true
            stopLayout()
            self.layout = time.fit(projection.timeline, size: size)
            layoutCamera = time.camera
        }
        if !fitsTree, !projection.canopy.bounds.intersects(treeCamera.visible(in: size)) {
            fitsTree = true
            treeCamera.fitTree(projection.canopy.bounds, size: size)
        }
    }

    private func syncSelection() {
        guard let projection else { return }
        if let selected, mode == .timeline, projection.times[selected] == nil {
            self.selected = nil
        } else if let selected, mode == .tree, projection.canopy.placement(for: selected) == nil {
            self.selected = projection.tree.chain(to: selected).last { projection.canopy.placement(for: $0) != nil }
        }
    }

    func resize(to value: CGSize) {
        guard value != size, value.width > 1, value.height > 1 else { return }
        surface?.interruptInput()
        let old = size == .zero ? lastSize : size
        size = value
        // Preserve the saved reference size until the first projection is
        // available, even if AppKit sends several early geometry changes.
        guard projection != nil else { return }
        reflow(resizingFrom: old)
        lastSize = value
    }

    private func reflow(resizingFrom old: CGSize) {
        guard let projection, size.width > 1 && size.height > 1 else { return }
        if fitsTree { treeCamera.fitTree(projection.canopy.bounds, size: size) }
        if fitsTime {
            stopLayout()
            layout = time.fit(projection.timeline, size: size)
            layoutCamera = time.camera
        } else {
            if old != size { time.resize(from: old, to: size, in: projection.timeline) }
            rebuildTime()
        }
        redraw()
    }

    func fit() {
        surface?.interruptInput()
        noteInteraction()
        guard let projection else { return }
        if mode == .timeline {
            fitsTime = true
            stopLayout()
            layout = time.fit(projection.timeline, size: size)
            layoutCamera = time.camera
        } else {
            fitsTree = true
            treeCamera.fitTree(projection.canopy.bounds, size: size)
        }
        redraw()
        persist()
    }

    func point(_ key: String) -> CGPoint? {
        if mode == .timeline { return layout?.placement(for: key)?.center }
        return projection?.canopy.placement(for: key)?.center
    }

    /// A slider tick may have rebased the ruler while its card is still
    /// being laid out. At the boundary between gestures, finish that one
    /// paired frame before switching to free spatial manipulation. Otherwise
    /// releasing the pin would also discard the card's displacement.
    private func finishPendingPin(keeping key: String? = nil) {
        guard let id = time.pinnedID, id != key, layoutTask != nil, let series = projection?.timeline else {
            return
        }
        stopLayout()
        layout = time.resolve(in: series, size: size, reusing: layout)
        layoutCamera = time.camera
    }

    func zoom(stops: Double, at pivot: CGPoint? = nil, absolute: Bool = false) {
        noteInteraction()
        if mode == .timeline { finishPendingPin() }
        let location = selected.flatMap(point)
        let mark = location.map { camera.project($0, size: size) }
        let focus = mark.flatMap { CGRect(origin: .zero, size: size).contains($0) ? $0 : nil }
        let pixel = pivot ?? focus ?? center
        if pivot == nil, let surface {
            surface.driver.zoom(surface, by: stops, at: pixel, absolute: absolute)
            return
        }
        var nextCamera = camera
        let exact = surface?.nodeCenter(at: pixel) ?? location
        if let exact, layoutTask == nil {
            let p = nextCamera.project(exact, size: size)
            if hypot(p.x - pixel.x, p.y - pixel.y) < 1e-6 {
                nextCamera.pin(exact, to: pixel, size: size)
            }
        }
        nextCamera.zoom(by: stops, at: pixel, size: size)
        if mode == .timeline {
            fitsTime = false
            time.releasePin()
            time.camera = nextCamera
            if layoutTask == nil { layoutCamera = nextCamera }
        } else {
            fitsTree = false
            treeCamera = nextCamera
        }
        redraw()
    }

    func pan(_ delta: CGSize) {
        noteInteraction()
        if mode == .timeline {
            fitsTime = false
            finishPendingPin()
            time.releasePin()
            time.camera.pan(delta)
            if layoutTask == nil { layoutCamera = time.camera }
        } else {
            fitsTree = false; treeCamera.pan(delta)
        }
        redraw()
    }

    func stepTime(by delta: Double) {
        if let surface { surface.driver.stretch(surface, by: delta) } else { stretch(to: time.expansion + delta) }
    }

    func scrubTime(to next: Double) {
        surface?.interruptInput()
        stretch(to: next)
    }

    func stretch(to next: Double, at pixel: CGPoint? = nil, following card: String? = nil) {
        noteInteraction()
        guard let projection else { return }
        fitsTime = false
        if let pixel, card == nil {
            finishPendingPin()
            time.setExpansion(next, at: pixel, size: size, in: projection.timeline)
        } else {
            let anchor = card ?? selected ?? time.pinnedID
            finishPendingPin(keeping: anchor)
            if let layout {
                time.hold(anchor, in: layout, displayed: layoutCamera, size: size, displayedMarker: true)
            }
            time.stretch(to: next, near: event?.date, size: size, in: projection.timeline)
        }
        rebuildTime()
        redraw()
    }

    func reverse() {
        noteInteraction()
        guard let projection else { return }
        surface?.interruptInput()
        finishPendingPin(keeping: selected)
        if !fitsTime, let layout { time.hold(selected, in: layout, displayed: layoutCamera, size: size) }
        time.reverse(around: nil, in: projection.timeline, size: size)
        if fitsTime {
            stopLayout()
            layout = time.fit(projection.timeline, size: size)
            layoutCamera = time.camera
        } else {
            rebuildTime()
        }
        redraw()
        persist()
    }

    private func stopLayout() {
        layoutTask?.cancel()
        layoutTask = nil
    }

    private func rebuildTime() {
        guard let series = projection?.timeline else { return }
        // Keep one job in flight, coalescing rapid changes. A completed layout
        // and its camera always become visible together, even during a scrub.
        if series.isSingleInstant || series.events.count < 1500 || layout == nil {
            stopLayout()
            layout = time.resolve(in: series, size: size, reusing: layout)
            layoutCamera = time.camera
            return
        }
        guard layoutTask == nil else { return }
        let viewport = time
        let target = size
        let selection = selected
        let prepare = mode == .timeline
        layoutTask = Task { [weak self] in
            let job = Task.detached(priority: .userInitiated) {
                var next = viewport
                let frame = next.resolve(in: series, size: target)
                let plan =
                    prepare && !Task.isCancelled
                    ? AtlasTrace(timeline: frame, camera: next.camera, size: target, selected: selection) : nil
                return (next, frame, plan)
            }
            let value = await withTaskCancellationHandler {
                await job.value
            } onCancel: {
                job.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.layoutTask = nil
            // Free pan and spatial zoom can arrive while the ruler is in
            // flight. Keep that valid geometry, discard its stale culling
            // result and use the most recent camera immediately.
            if self.size == target, self.time != viewport, self.time.pinnedID == nil,
                self.time.axis(in: series, size: target) == value.1.axis
            {
                self.layout = value.1
                self.layoutCamera = self.time.camera
                self.redraw(save: false)
                return
            }
            // A direction change must not publish an outdated frame which
            // moves *past* the new destination or shows the old time order.
            guard self.size == target && self.time.accepts(viewport, after: self.layout?.axis) else {
                self.rebuildTime()
                return
            }
            self.layout = value.1
            self.layoutCamera = value.0.camera
            if let plan = value.2, self.mode == .timeline && selection == self.selected {
                self.surface?.stage(plan)
            }
            if self.time != viewport {
                self.rebuildTime()
            } else {
                self.time = value.0
            }
            self.redraw(save: false)
        }
    }

    func select(_ key: String?) {
        if let key, projection?.tree.nodes[key] == nil { return }
        noteInteraction()
        if mode == .timeline && key != time.pinnedID {
            finishPendingPin()
            time.releasePin()
        }
        selected = key
        redraw()
    }

    func reveal(_ key: String) {
        surface?.interruptInput()
        guard let projection, projection.tree.nodes[key] != nil else { return }
        noteInteraction()
        selected = key
        if mode == .timeline {
            guard let stamp = projection.times[key] else { return }
            fitsTime = false
            time.focus(stamp.date)
            if time.camera.scale > 2 { time.camera.focus(on: .zero, scale: 1) }
            stopLayout()
            let updated = time.layout(in: projection.timeline, size: size)
            layout = updated
            if let location = updated.placement(for: key) {
                time.camera.focus(on: location.center, scale: min(1.45, max(1, time.camera.scale)))
            }
            layoutCamera = time.camera
            time.hold(key, in: updated, displayed: layoutCamera, size: size)
        } else if let location = projection.canopy.placement(for: key) {
            fitsTree = false
            treeCamera.focus(on: location.center, scale: max(1, min(1.75, treeCamera.scale)))
        } else if let snapshot = owner?.snapshot {
            reload(snapshot, fit: false, revealID: key)
        }
        redraw()
    }

    func toggleFold(_ id: String) {
        noteInteraction()
        guard let snapshot = owner?.snapshot, let node = projection?.tree.nodes[id], !node.children.isEmpty else {
            return
        }
        if !folded.insert(id).inserted { folded.remove(id) }
        selected = id
        reload(snapshot, fit: false)
    }

    func expandAll() {
        noteInteraction()
        guard let snapshot = owner?.snapshot else { return }
        folded.removeAll()
        fitsTree = true
        reload(snapshot, fit: false)
    }

    func isolate(_ id: String) {
        noteInteraction()
        guard let snapshot = owner?.snapshot, projection?.tree.nodes[id]?.isFile == false else { return }
        scope = id
        folded.remove(id)
        selected = id == AtlasTree.root ? nil : id
        reload(snapshot, fit: true)
    }

    func learnFromSelection() {
        guard let item = selectedNode, item.isFile, let owner else { return }
        if item.kind == .attachment || item.kind == .loose {
            owner.importClassroomOriginal(item.path)
        } else if let module = item.moduleID, let lesson = item.lessonID,
            let value = owner.catalog?.lessons.first(where: { $0.id == lesson }),
            let block = hitBlocks[module] ?? value.modules.first(where: { $0.id == module })?.blocks.first?.id
        {
            owner.openStudySource(block)
            owner.showStudy(.classroom, target: block)
        }
    }

    func open(_ key: String) {
        guard let item = projection?.tree.nodes[key], let owner else { return }
        select(key)
        if !item.isFile {
            if item.id == scope { expandAll() } else { isolate(key) }
            return
        }
        if item.kind == .attachment || item.kind == .loose {
            owner.showAttachment(item.path)
        } else if let lesson = item.lessonID, let module = item.moduleID {
            let block = hitBlocks[module]
            close()
            owner.query = ""
            owner.isFocused = false
            if let value = owner.catalog?.lessons.first(where: { $0.id == lesson }) {
                owner.scope = value.isInbox ? .inbox : .course(value.course.id)
                owner.select([lesson])
                owner.changeMode(.read)
                owner.selectModule(module)
                if let block { owner.showBlock(block); owner.scrollRequest = UUID() }
            }
        }
    }

    func search() {
        searchTask?.cancel()
        pendingSearchJump = false
        matches = []
        highlights = []
        hitBlocks = [:]
        guard let projection, let index = owner?.snapshot?.index,
            !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            searching = false
            redraw(save: false)
            return
        }
        let query = searchText
        let onlyFiles = mode == .timeline
        searching = true
        searchTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { () -> ([String], [UUID: UUID]) in
                let targets = index.firstMatchingBlocks(query)
                return (
                    projection.tree.matches(
                        query, in: projection.scope, filesOnly: onlyFiles, contentHits: Set(targets.keys)), targets
                )
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.searchText == query else { return }
            self.matches = result.0
            self.highlights = Set(result.0)
            self.hitBlocks = result.1
            self.searching = false
            if self.pendingSearchJump { self.nextMatch(1) }
            self.redraw(save: false)
        }
    }

    func nextMatch(_ direction: Int) {
        guard !searching else { pendingSearchJump = true; return }
        guard !matches.isEmpty else { return }
        let first = direction > 0 ? -1 : 0
        let index = ((currentIndex ?? first) + direction + matches.count) % matches.count
        reveal(matches[index])
    }

    func step(_ direction: Int) {
        let ids = ordered
        guard !ids.isEmpty else { return }
        let i = selected.flatMap { ids.firstIndex(of: $0) } ?? (direction > 0 ? -1 : 0)
        let key = ids[(i + direction + ids.count) % ids.count]
        select(key)
        if let p = point(key),
            CGRect(origin: .zero, size: size).insetBy(dx: 100, dy: 40).contains(camera.project(p, size: size)),
            camera.scale > 0.72
        {
            return
        }
        reveal(key)
    }
}
