import AppKit
import Observation
import StudyAtlas
import StudyCore
import StudyStore

enum AtlasMode: String, CaseIterable, Codable {
    case tree = "世界树", timeline = "超级时间线"

    var symbol: String { self == .tree ? "tree" : "point.3.connected.trianglepath.dotted" }
}

/// Only disposable interface preferences are kept here. Event times are private
/// library data and never depend on the life of a window.
private struct AtlasPreferences: Codable {
    var version = 1
    var libraryKey: String?
    var mode: AtlasMode?
    var scope = AtlasTree.root
    var selected: String?
    var folded = Set<String>()
    var treeCamera = AtlasCamera()
    var timeline = TimeViewport()
    var fitTree = true
    var fitTime = true
    var size: CGSize = .zero

    var isValid: Bool {
        version == 1 && treeCamera.isValid && timeline.isValid
            && size.width.isFinite && size.height.isFinite
            && (0...100000).contains(size.width) && (0...100000).contains(size.height)
    }
}

/// Keep the original file identity and compare-and-swap token for the lifetime of
/// the sheet. A concurrent rescan must not silently authorize an old edit.
struct AtlasTimeDraft: Identifiable {
    let id = UUID()
    let item: AtlasNode
    let original: FileTime
}

struct AtlasProjection: Sendable {
    let tree: AtlasTree
    let scope: String
    let canopy: Canopy
    let timeline: Chronology
    let times: [String: FileTime]
    let files: [String]
    let generation: UUID

    init(snapshot: Snapshot, cached: AtlasProjection?, root: String, folded: Set<String>) throws {
        let tree = try cached?.tree ?? AtlasTree(catalog: snapshot.catalog, loose: snapshot.loose)
        let canopy = try Canopy(tree: tree, root: root, folded: folded)
        self.tree = tree
        self.scope = canopy.root
        self.canopy = canopy
        self.generation = snapshot.generation
        if let cached, cached.scope == canopy.root {
            self.timeline = cached.timeline
            self.files = cached.files
            self.times = cached.times
            return
        }
        var events = [Chronology.Event]()
        var times = [String: FileTime]()
        for id in tree.subtree(canopy.root) {
            try Task.checkCancellation()
            guard let node = tree.nodes[id], node.isFile else { continue }
            guard let time = snapshot.fileTimes[node.path] else {
                throw ContentError(node.path, "缺少文件时间，请重新扫描资料库。")
            }
            events.append(.init(id: id, date: time.date))
            times[id] = time
        }
        self.files = events.map(\.id)
        self.timeline = Chronology(events: events)
        self.times = times
    }
}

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
    @ObservationIgnored private var lastSize: CGSize = .zero
    @ObservationIgnored private var projectionTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var layoutTask: Task<Void, Never>?
    @ObservationIgnored private var layoutCamera = AtlasCamera()
    var drawingCamera: AtlasCamera {
        mode == .timeline && layoutTask != nil ? layoutCamera : camera
    }
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSearchJump = false
    @ObservationIgnored private var hitBlocks = [UUID: UUID]()
    // Scene storage restores each macOS window. Only one window per library may
    // update the fallback used when the OS starts a fresh scene on launch.
    private static var lastInteraction = [String: UUID]()
    private let key: String

    init(owner: Session, location: LibraryLocation) {
        self.owner = owner
        key = "ReviewPlan.Atlas." + LibraryLocation.profile + "." + location.id
        let scene = (owner.atlasRestoration?.wrappedValue).flatMap {
            try? JSONDecoder().decode(AtlasPreferences.self, from: $0)
        }
        let fallback = UserDefaults.standard.data(forKey: key).flatMap {
            try? JSONDecoder().decode(AtlasPreferences.self, from: $0)
        }
        if let state = scene?.libraryKey == key ? scene : fallback, state.isValid {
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
    var camera: AtlasCamera { mode == .timeline ? time.camera : treeCamera }
    var center: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }
    var ready: Bool { projection != nil && !pending && problem == nil }
    var currentIndex: Int? { selected.flatMap { matches.firstIndex(of: $0) } }
    var ordered: [String] {
        if mode == .tree { return projection?.canopy.placements.map(\.id) ?? [] }
        return projection?.timeline.identifiers(reversed: time.reversed) ?? []
    }

    func editTime() {
        guard timeDraft == nil, let item = selectedNode, let event, event.canOverride else { return }
        timeDraft = AtlasTimeDraft(item: item, original: event)
    }

    func activate(_ target: AtlasMode) {
        guard timeDraft == nil else { return }
        noteInteraction()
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
        persist()
        projectionTask?.cancel()
        searchTask?.cancel()
        stopLayout()
        writeTask?.cancel()
        owner = nil
    }

    private func noteInteraction() {
        if let owner { Self.lastInteraction[key] = owner.windowID }
    }

    func persist() {
        writeTask?.cancel()
        guard let owner else { return }
        let state = AtlasPreferences(
            libraryKey: key, mode: mode, scope: scope, selected: selected, folded: folded, treeCamera: treeCamera,
            timeline: time, fitTree: fitsTree, fitTime: fitsTime, size: size == .zero ? lastSize : size)
        if state.isValid, let data = try? JSONEncoder().encode(state) {
            if owner.atlasRestoration?.wrappedValue != data {
                owner.atlasRestoration?.wrappedValue = data
            }
            if Self.lastInteraction[key] == owner.windowID {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func redraw(save: Bool = true) {
        surface?.invalidateMap()
        guard save else { return }
        writeTask?.cancel()
        writeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
            self?.persist()
        }
    }

    func focusSurface() {
        guard let surface, let window = surface.window, !showsNavigator, timeDraft == nil, !showsHelp else {
            return
        }
        window.makeFirstResponder(surface)
    }

    func reload(_ snapshot: Snapshot, fit: Bool, revealID: String? = nil) {
        projectionTask?.cancel()
        stopLayout()
        let previous = projection?.generation == snapshot.generation ? projection : nil
        let root = scope
        let hidden = folded
        pending = true
        problem = nil
        projectionTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try AtlasProjection(snapshot: snapshot, cached: previous, root: root, folded: hidden)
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
            case .success(let content):
                let first = self.projection == nil
                let replaced = self.projection?.generation != content.generation
                if replaced, !fit, !self.fitsTime, let previous = self.layout {
                    self.time.hold(self.selected, in: previous, displayed: self.layoutCamera, size: self.size)
                }
                let previousPoint = self.selected.flatMap { self.projection?.canopy.placement(for: $0)?.center }
                let sameScope = self.scope == content.scope
                self.projection = content
                self.scope = content.scope
                self.folded = self.folded.filter { content.tree.nodes[$0] != nil }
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
                self.layout = nil
                self.reflow(resizingFrom: first ? self.lastSize : self.size)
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
        layout = time.resolve(in: series, size: size)
        layoutCamera = time.camera
    }

    func zoom(stops: Double, at pivot: CGPoint? = nil) {
        noteInteraction()
        if mode == .timeline { finishPendingPin() }
        let location = selected.flatMap(point)
        let mark = location.map { camera.project($0, size: size) }
        let focus = mark.flatMap { CGRect(origin: .zero, size: size).contains($0) ? $0 : nil }
        let pixel = pivot ?? focus ?? center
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

    func stretch(to next: Double, at pixel: CGPoint? = nil, following card: String? = nil) {
        noteInteraction()
        guard let projection else { return }
        fitsTime = false
        if let pixel, card == nil {
            finishPendingPin()
            time.setExpansion(next, at: pixel, size: size, in: projection.timeline)
        } else {
            finishPendingPin(keeping: card ?? selected)
            if let layout {
                time.hold(card ?? selected, in: layout, displayed: layoutCamera, size: size)
            }
            time.stretch(to: next, near: event?.date, size: size, in: projection.timeline)
        }
        rebuildTime()
        redraw()
    }

    func reverse() {
        noteInteraction()
        guard let projection else { return }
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
        if series.events.count < 1500 || layout == nil {
            stopLayout()
            layout = time.resolve(in: series, size: size)
            layoutCamera = time.camera
            return
        }
        guard layoutTask == nil else { return }
        let viewport = time
        let target = size
        layoutTask = Task { [weak self] in
            let job = Task.detached(priority: .userInitiated) {
                var next = viewport
                let frame = next.resolve(in: series, size: target)
                return (next, frame)
            }
            let value = await withTaskCancellationHandler {
                await job.value
            } onCancel: {
                job.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.layout = value.1
            self.layoutCamera = value.0.camera
            self.layoutTask = nil
            if self.time != viewport || self.size != target {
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
            folded.subtract(projection.tree.chain(to: key))
            if !projection.tree.chain(to: key).contains(scope) { scope = AtlasTree.root }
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
