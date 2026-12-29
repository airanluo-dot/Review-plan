import AppKit
import Observation
import StudyCanvas
import StudyCore
import StudyStore
import SwiftUI

enum Scope: Hashable {
    case inbox, recent, favorites, all, trash, course(UUID), workspace(LearningArea)
}

enum ReaderMode: String, CaseIterable { case read = "阅读", board = "画布" }

enum Panel: Identifiable {
    case edit(Draft), update(UpdatePlan), restore(RestorePlan), preview(URL, AssetReaderLease?)
    case cloud(CloudPage), transferModule(UUID), review(UUID?), quickFind
    case name(NameAction), github, history([RestorePoint]), confirmTrash(Set<UUID>)
    var id: String {
        switch self {
        case .edit(let draft): return draft.id.uuidString
        case .update(let value): return value.id.uuidString
        case .restore(let value): return value.id.uuidString
        case .preview(let url, _): return url.path
        case .cloud: return "github-sync"
        case .review: return "study-review"
        case .quickFind: return "study-find"
        case .transferModule(let id): return "module-" + id.uuidString
        case .name: return "name"
        case .github: return "github"
        case .history: return "history"
        case .confirmTrash: return "trash"
        }
    }
}

enum NameAction {
    case create(CreateItem, String), rename([UUID], String)
    var title: String {
        switch self {
        case .create(_, let name): return "新建" + name
        case .rename: return "重命名"
        }
    }
    var initial: String {
        switch self {
        case .create(_, let name): return "未命名" + name
        case .rename(_, let name): return name
        }
    }
}

@MainActor @Observable
final class Session {
    var access: Access?
    var cloud: CloudModel?
    @ObservationIgnored var atlasRestoration: Binding<Data?>?
    var atlas: AtlasSession?
    var activeAtlas: AtlasSession? { atlas?.mode == nil ? nil : atlas }

    var snapshot: Snapshot?
    var personal = Personal()
    var selection = Set<UUID>()
    var scope: Scope? = .all
    var moduleID: UUID?
    var blockID: UUID?
    var anchor: UUID?
    var anchorFraction: Double?
    var boardSelection: UUID?
    var mode = ReaderMode.read
    var columns: NavigationSplitViewVisibility = .all
    var cards = false
    var query = ""
    var results = [SearchHit]()
    var learningResults = [LearningSearchItem]()
    var studyArea: LearningArea?
    var studyTarget: UUID?
    var privateCardTarget: UUID?
    var classroom = ClassroomSession()
    var mathematics = MathematicsState()
    var unsavedForms = Set<UUID>()
    var selectedHit: UUID?
    var searching = false
    var focusSearch = false
    var panel: Panel?
    var error: String?
    var offersHistory = false
    var showsLibraryWarnings = false
    var notice: String? { didSet { offersHistory = false } }
    var busy: String?
    var zoom: CGFloat = 17
    var initialized = false
    var oneTimeWarning: String?
    var scrollRequest = UUID()
    var isFocused = false
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var operation: Task<Void, Never>?
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored var learningSearch = LearningSearchCache()
    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var rememberTask: Task<Void, Never>?
    @ObservationIgnored var observer: LibraryObserver?
    @ObservationIgnored var directoryEvents: DirectoryEvents?
    @ObservationIgnored var lastPosition: ReadingPosition?
    @ObservationIgnored var pendingRefresh = false
    @ObservationIgnored var submitQuery: String?
    @ObservationIgnored var closing = false
    var boardSessions = [UUID: BoardDraft]()
    let windowID = UUID()

    var acceptsWorkspaceCommands: Bool {
        panel == nil && atlas?.timeDraft == nil && classroom.sheet == nil && unsavedForms.isEmpty
            && mathematics.modalDraft == nil
    }
    var catalog: Catalog? { snapshot?.catalog }
    var library: Library? { access?.library }
    var ready: Bool { snapshot != nil && busy == nil }
    var writable: Bool { ready && snapshot?.readOnly == false }
    var sample: Bool { access?.location.kind == .example }
    var lesson: Lesson? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return catalog?.lessons.first { $0.id == id }
    }
    var module: StudyModule? { lesson?.modules.first { $0.id == moduleID } ?? lesson?.modules.first }
    var block: StudyBlock? {
        if mode == .board && boardSelection == nil { return nil }
        return module?.blocks.first { $0.id == blockID } ?? module?.blocks.first
    }
    var activeFolder: Folder? {
        if case .course(let id) = scope { return catalog?.courses.first { $0.id == id } }
        return lesson?.course
    }
    var filtered: [Lesson] {
        guard let catalog else { return [] }
        switch scope {
        case .inbox: return catalog.lessons.filter(\.isInbox)
        case .favorites:
            return catalog.lessons.filter { lesson in
                personal.entry(lesson.id).favorite || lesson.blocks.contains { personal.entry($0.id).favorite }
            }
        case .recent:
            let items = Dictionary(uniqueKeysWithValues: catalog.lessons.map { ($0.id, $0) })
            return personal.recent.compactMap { items[$0] }
        case .course(let id): return catalog.lessons.filter { $0.course.id == id }
        case .trash: return []
        default: return catalog.lessons
        }
    }
    var scopeTitle: String {
        switch scope {
        case .workspace(let area): return area.workspaceName
        case .inbox: return "待整理"
        case .recent: return "最近使用"
        case .favorites: return "收藏"
        case .course: return activeFolder?.title ?? "课程"
        case .trash: return "回收站"
        default: return "全部资料"
        }
    }
    var title: String {
        activeAtlas?.mode?.title ?? studyArea?.workspaceName ?? lesson?.title
            ?? (snapshot == nil ? "ReviewPlan" : scopeTitle)
    }
    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func setScope(_ value: Scope?) {
        guard let value else { return }
        if case .workspace(let area) = value { showStudy(area); return }
        showReading()
        query = ""
        scope = value
        select([])
    }

    func select(_ ids: Set<UUID>, hit: SearchHit? = nil) {
        if !ids.isEmpty, studyArea != nil { showReading() }
        let previous = lesson?.id
        if ids.isEmpty && isFocused { isFocused = false }
        selection = ids
        guard let lesson else { moduleID = nil; blockID = nil; anchor = nil; return }
        if previous == lesson.id && hit == nil { return }
        let previousPosition = personal.positions[lesson.id]
        let favorite =
            scope == .favorites && !personal.entry(lesson.id).favorite
            ? lesson.blocks.first(where: { personal.entry($0.id).favorite })?.id : nil
        let selected = hit?.blockID ?? favorite ?? previousPosition?.block
        let preferred = hit?.moduleID ?? selected.flatMap { lesson.module(for: $0)?.id } ?? previousPosition?.module
        let matching = lesson.modules.first { $0.id == preferred } ?? lesson.modules.first
        moduleID = matching?.id
        blockID = matching?.blocks.first { $0.id == selected }?.id ?? matching?.blocks.first?.id
        boardSelection = blockID
        mode = hit == nil && previousPosition?.canvas == true ? .board : .read
        if mode == .board, boardDraft(for: lesson)?.layout.selectedNoteID != nil { boardSelection = nil }
        let priorAnchor = previousPosition?.anchor
        let canResume =
            hit == nil && priorAnchor != nil && matching?.blocks.contains(where: { $0.id == priorAnchor }) == true
        anchor = hit?.blockID ?? favorite ?? (canResume ? priorAnchor : nil) ?? blockID
        anchorFraction = canResume && favorite == nil ? previousPosition?.fraction : nil
        scrollRequest = UUID()
        remember()
    }

    func selectModule(_ id: UUID) {
        guard let module = lesson?.modules.first(where: { $0.id == id }) else { return }
        moduleID = module.id
        blockID = module.blocks.first?.id
        anchor = blockID
        anchorFraction = nil
        scrollRequest = UUID()
        remember()
    }

    func showBlock(_ id: UUID) {
        guard let doc = lesson?.module(for: id) else { return }
        moduleID = doc.id
        blockID = id
        anchor = id
        anchorFraction = nil
        remember()
    }

    func changeMode(_ value: ReaderMode) {
        if value == .board, let lesson { boardSelection = blockID; _ = boardDraft(for: lesson) }
        mode = value
        if value == .read { scrollRequest = UUID() }
        remember()
    }

    func chooseHit(_ id: UUID?) {
        selectedHit = id
        guard let id, let hit = results.first(where: { $0.id == id }) else { return }
        if let lesson = catalog?.lessons.first(where: { $0.id == hit.lessonID }) {
            scope = lesson.isInbox ? .inbox : .course(lesson.course.id)
        }
        select([hit.lessonID], hit: hit)
    }

    func submitSearch() {
        if searching {
            submitQuery = query
        } else if let first = results.first {
            chooseHit(first.id)
        } else if let first = learningResults.first {
            openLearningHit(first)
        }
    }

    func search() {
        searchTask?.cancel()
        results = []
        learningResults = []
        if submitQuery != query { submitQuery = nil }
        selectedHit = nil
        let text = query
        guard let snapshot, isSearching else {
            results = []
            searching = false
            return
        }
        searching = true
        if isFocused { isFocused = false; columns = .all }
        if columns == .detailOnly { columns = .doubleColumn }
        let cache = learningSearch, personal = personal
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            let worker = Task.detached(priority: .userInitiated) {
                let hits = snapshot.index.search(text)
                let privateHits = try? await cache.search(text, in: snapshot, personal: personal)
                return (hits, privateHits ?? [])
            }
            let hits = await withTaskCancellationHandler(
                operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, let self, self.query == text else { return }
            self.results = hits.0
            self.learningResults = hits.1
            self.searching = false
            if self.submitQuery == text {
                self.submitQuery = nil
                self.submitSearch()
            }
        }
    }
}
