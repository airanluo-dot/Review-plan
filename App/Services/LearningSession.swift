import AppKit
import StudyCore
import StudyStore
import SwiftUI

extension LearningArea {
    var symbol: String {
        switch self {
        case .math: "function"
        case .english: "character.book.closed"
        case .academics: "graduationcap"
        case .classroom: "doc.text.magnifyingglass"
        }
    }

    var shortcut: Character {
        switch self {
        case .math: "5"
        case .english: "6"
        case .academics: "7"
        case .classroom: "8"
        }
    }

    var workspaceName: String {
        switch self {
        case .math, .english: title + "工作区"
        default: title
        }
    }
}

extension Session {
    var learning: LearningRecords { snapshot?.learning ?? LearningRecords() }
    var learningRevision: UUID? { snapshot?.learningRevision }

    func showStudy(_ area: LearningArea, target: UUID? = nil) {
        guard snapshot != nil, atlas?.timeDraft == nil else { return }
        activeAtlas?.close()
        studyTarget = target
        studyArea = area
        query = ""
        searchTask?.cancel()
        searching = false
        isFocused = false
    }

    func showReading(_ preferredMode: ReaderMode? = nil) {
        activeAtlas?.close()
        studyArea = nil
        studyTarget = nil
        if let preferredMode { changeMode(preferredMode) }
    }

    func openStudySource(_ id: UUID) {
        guard let path = catalog?.identities[id],
            let lesson = catalog?.lessons.first(where: { path.hasPrefix($0.path + "/") }),
            lesson.module(for: id) != nil
        else {
            error = "原文已移除或编号已更改，已保留私人学习记录。"
            return
        }
        panel = nil
        showReading()
        query = ""
        scope = lesson.isInbox ? .inbox : .course(lesson.course.id)
        select([lesson.id])
        showBlock(id)
        anchorFraction = nil
        changeMode(.read)
    }

    func updateLearning(
        _ title: String, _ edit: (inout LearningRecords) throws -> Void, onSaved: (() -> Void)? = nil
    ) {
        guard let library, let base = snapshot, operation == nil else {
            error = "正在保存另一项修改，请稍后重试。"
            return
        }
        if let issue = base.learningIssue { error = issue; return }
        var value = base.learning
        do { try edit(&value) } catch { self.error = error.localizedDescription; return }
        saveLearning(value, title: title, from: base, in: library, onSaved: onSaved)
    }

    func saveLearning(
        _ value: LearningRecords, title: String, from base: Snapshot, in store: Library,
        adding imports: [LearningMediaImport] = [], onSaved: (() -> Void)? = nil
    ) {
        guard store === library, operation == nil else { error = "资料库已切换或仍在保存，请重新核对。"; return }
        perform(title) {
            let saved = try await store.saveLearning(value, from: base, title: title, adding: imports)
            self.acceptLearning(saved)
            onSaved?()
        }
    }

    func importLearningMedia(
        from url: URL, title: String,
        update: @escaping (LearningMedia, inout LearningRecords) throws -> Void,
        onSaved: ((LearningMedia) -> Void)? = nil
    ) {
        guard let store = library, let base = snapshot, operation == nil else {
            error = "正在处理另一项操作，请稍后重试。"
            return
        }
        perform(title) {
            let task = Task.detached(priority: .userInitiated) { try LearningMediaImport.prepare(url) }
            let file = try await withTaskCancellationHandler(
                operation: { try await task.value }, onCancel: { task.cancel() })
            try Task.checkCancellation()
            var records = base.learning
            records.media.append(file.media)
            try update(file.media, &records)
            let saved = try await store.saveLearning(records, from: base, title: title, adding: [file])
            self.acceptLearning(saved)
            onSaved?(file.media)
        }
    }

    func learningMediaURL(_ id: UUID) async throws -> URL {
        guard let store = library, let snapshot else { throw SyncIssue.changed }
        let url = try await store.learningMediaURL(id, from: snapshot)
        guard self.library === store else { throw SyncIssue.changed }
        return url
    }

    func acceptLearning(_ value: Snapshot) {
        guard value.root == library?.root else { return }
        // A debounced reading position or progress write may be newer than the
        // catalog snapshot. Do not replace that separate in-memory projection.
        if snapshot?.generation == value.generation {
            snapshot = value
            ReviewReminders.shared.refresh(self)
        } else {
            accept(value, register: false)
        }
        if let point = value.point {
            registerUndo(point)
            notifyOtherWindows()
        }
        if isSearching { search() }
    }
}
