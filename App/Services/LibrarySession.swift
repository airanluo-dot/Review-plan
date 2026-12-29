import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI

extension Session {
    func perform(_ title: String, _ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        refreshTask?.cancel()
        busy = title
        error = nil
        operation = Task {
            defer {
                busy = nil
                operation = nil
                if pendingRefresh { pendingRefresh = false; scheduleRefresh() }
            }
            do { try await action() } catch is CancellationError { pendingRefresh = true } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func bootstrap() {
        guard !initialized else { return }
        initialized = true
        CloudCenter.shared.start()
        #if DEBUG && REVIEWPLAN_SYNC_UI
        if let mode = CloudFixture.mode {
            perform("准备隔离验收资料") {
                let target = CloudFixture.takeInitialLibrary()
                try await CloudFixture.install(mode)
                if !CloudFixture.connectorModes.contains(mode) {
                    try await self.switchTo(target)
                    await self.cloud?.refresh()
                }
            }
            return
        }
        #endif
        if let last = LibraryLocation.last { open(last) }
    }

    func open(_ location: LibraryLocation) {
        perform("打开资料库") { try await self.switchTo(location) }
    }

    func switchTo(_ location: LibraryLocation) async throws {
        guard !classroom.hasUnfinishedWork else {
            throw ContentError("课堂资料", "请先完成或取消当前的导入与整理。")
        }
        guard await flush() else { throw ContentError("", "当前修改尚未保存，请先处理冲突") }
        let next = try await Task.detached { try location.open() }.value
        let store = next.library
        var initial = try await store.scan()
        if location.kind == .example, initial.personal.revision(for: "starter") == nil,
            initial.catalog.courses.isEmpty
        {
            guard let url = Bundle.main.url(forResource: "Starter", withExtension: nil) else {
                throw ContentError("Starter", "找不到示例资料，请重新构建应用")
            }
            let files = try await Task.detached { try FileTree.read(url) }.value
            let plan = try await store.check(files: files, source: "starter", revision: "1")
            initial = try await store.apply(plan)
        }
        let nextLocation = next.location, nextRoot = next.library.root
        try await Task.detached { try nextLocation.persist(root: nextRoot) }.value
        stopObserving()
        atlas?.disconnect()
        atlas = nil
        rememberTask?.cancel()
        lastPosition = nil
        boardSessions = [:]
        undoManager?.removeAllActions(withTarget: self)
        resetLearningSession()
        access = next
        cloud = location.kind == .example ? nil : CloudCenter.shared.attach(next)
        snapshot = initial
        personal = initial.personal
        ReviewReminders.shared.refresh(self)
        scope = .all
        isFocused = false
        query = ""
        selection = []
        notice = initial.warnings.first
        for (id, data) in initial.personal.boards where initial.personal.recent.first == id {
            boardSessions[id] = BoardDraft(id: id, data: data, library: store, session: self)
        }
        let lessons = Dictionary(uniqueKeysWithValues: initial.catalog.lessons.map { ($0.id, $0) })
        if let lesson = initial.personal.recent.lazy.compactMap({ lessons[$0] }).first {
            scope = lesson.isInbox ? .inbox : .course(lesson.course.id)
            select([lesson.id])
        } else if !initial.loose.isEmpty {
            scope = .inbox
        }
        let explorer = AtlasSession(owner: self, location: next.location)
        atlas = explorer
        if explorer.mode != nil { explorer.reload(initial, fit: false) }
        let watcher = LibraryObserver(root: store.root) { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        directoryEvents = DirectoryEvents(url: store.root) { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        observer = watcher
        NSFileCoordinator.addFilePresenter(watcher)
    }

    func resetLearningSession() {
        classroom.cancelAll()
        searchTask?.cancel()
        results = []
        learningResults = []
        learningSearch = LearningSearchCache()
        classroom = ClassroomSession()
        mathematics = MathematicsState()
        privateCardTarget = nil
        studyArea = nil
        studyTarget = nil
        searching = false
        selectedHit = nil
        submitQuery = nil
    }

    func announce() {
        cloud?.saved()
        notifyOtherWindows()
    }

    func notifyOtherWindows() {
        NotificationCenter.default.post(
            name: .libraryDidCommit, object: windowID,
            userInfo: ["root": library?.root.path ?? ""])
    }

    func stopObserving() {
        refreshTask?.cancel()
        if let observer { NSFileCoordinator.removeFilePresenter(observer) }
        observer = nil
        directoryEvents = nil
    }

    func scheduleRefresh() {
        guard let library, !closing else { return }
        if operation != nil { pendingRefresh = true; return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(720))
                // Two observations avoid publishing a transient tree while a source is being replaced.
                let first = try await library.scan()
                try await Task.sleep(for: .milliseconds(380))
                let stable = try await library.scan()
                guard !Task.isCancelled, let self, self.library === library else { return }
                if first.generation != stable.generation || first.learningRevision != stable.learningRevision {
                    self.scheduleRefresh()
                    return
                }
                // A remote update never rebinds or replaces an active editor.
                // Keep the text system and its undo stack alive. The existing
                // compare-on-save reports a conflict if the same text changed.
                if case .edit(let draft) = self.panel { draft.observe(stable) }
                self.accept(stable, register: false)
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                self?.notice = "更新未完成，仍显示上次可用的资料。\(error.localizedDescription)"
            }
        }
    }

    func accept(_ value: Snapshot, register: Bool = true, revealAtlasID: String? = nil) {
        guard value.root == library?.root else { return }
        snapshot = value
        personal = value.personal
        ReviewReminders.shared.refresh(self)
        if let explorer = activeAtlas,
            explorer.projection?.generation != value.generation || explorer.problem != nil || revealAtlasID != nil
        {
            explorer.reload(value, fit: false, revealID: revealAtlasID)
        }
        notice = value.warnings.first
        for (key, board) in boardSessions { board.reload(value.personal.boards[key]) }
        selection = selection.intersection(Set(value.catalog.lessons.map(\.id)))
        if lesson == nil { isFocused = false }
        if case .course(let id) = scope, !value.catalog.courses.contains(where: { $0.id == id }) { scope = .all }
        if let lesson {
            if case .course(let course) = scope, lesson.course.id != course {
                scope = lesson.isInbox ? .inbox : .course(lesson.course.id)
            }
            if scope == .inbox && !lesson.isInbox { scope = .course(lesson.course.id) }
            if let blockID, let containing = lesson.module(for: blockID) {
                moduleID = containing.id
            } else {
                moduleID = module?.id; blockID = module?.blocks.first?.id
            }
        }
        if isSearching { search() }
        if register, let point = value.point {
            registerUndo(point)
            announce()
        }
    }

    func registerUndo(_ point: RestorePoint) {
        undoManager?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.reverse(point) }
        }
        undoManager?.setActionName(point.title)
    }

    /// NSUndoManager requires synchronously registering the reciprocal action.
    /// A token is filled once the file actor commits. Commands serialize through perform().
    private final class Inverse {
        var point: RestorePoint?
    }

    func reverse(_ point: RestorePoint) {
        guard let library, operation == nil else { return }
        let slot = Inverse()
        undoManager?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                if let inverse = slot.point { target.reverse(inverse) } else { target.notice = "请等文件操作完成后重试" }
            }
        }
        undoManager?.setActionName(point.title)
        perform("恢复上次更改") {
            let restored = try await library.undo(point)
            slot.point = restored.point
            self.accept(restored, register: false)
            self.announce()
        }
    }

    func rescan() {
        guard let library else { return }
        perform("重新扫描") {
            self.accept(try await library.scan(rebuild: true), register: false)
        }
    }

    func change(_ title: String, _ action: @escaping (Library) async throws -> Snapshot) {
        guard let library else { return }
        perform(title) {
            guard await self.flush() else { throw ContentError("", "尚有未保存的更改") }
            let next = try await action(library)
            self.accept(next)
        }
    }
}
