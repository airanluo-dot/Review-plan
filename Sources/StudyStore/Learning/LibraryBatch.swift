import Foundation
import StudyCore

public enum LessonProgressAction: Sendable {
    case favorite(Bool)
    case mastery(Mastery)
}

extension Library {
    /// One transaction for the exact selected lesson IDs. Do not silently
    /// apply a command to blocks added or removed after the user selected them.
    public func updateLessons(
        _ ids: Set<UUID>, from source: Snapshot, action: LessonProgressAction, expected: Personal? = nil
    ) throws -> Snapshot {
        let title: String
        switch action {
        case .favorite(let enabled): title = enabled ? "批量收藏课次" : "批量取消收藏"
        case .mastery: title = "批量标记掌握状态"
        }
        return try mutate(title, privateOnly: true) { now, copy in
            guard source.libraryScope == now.libraryScope, !ids.isEmpty else { throw SyncIssue.stalePreview }
            let selected = source.catalog.lessons.filter { ids.contains($0.id) }
            let current = now.catalog.lessons.filter { ids.contains($0.id) }
            guard selected.count == ids.count, current.count == ids.count else { throw SyncIssue.stalePreview }
            let prior = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
            func change(_ id: UUID, role: String) throws {
                try Task.checkCancellation()
                let before = (expected ?? source.personal).entry(id)
                var entry = now.personal.entry(id)
                switch action {
                case .favorite(let enabled):
                    guard before.favorite == entry.favorite || entry.favorite == enabled else {
                        throw SyncIssue.stalePreview
                    }
                    entry.favorite = enabled
                case .mastery(let level):
                    guard before.mastery == entry.mastery || entry.mastery == level else {
                        throw SyncIssue.stalePreview
                    }
                    entry.mastery = level
                }
                guard entry != now.personal.entry(id) else { return }
                try copy.personal.observe(id, as: role)
                copy.personal.entries[id] = entry == ProgressEntry() ? nil : entry
            }
            for lesson in current {
                switch action {
                case .favorite: try change(lesson.id, role: "folder-3")
                case .mastery:
                    guard let old = prior[lesson.id], Set(old.blocks.map(\.id)) == Set(lesson.blocks.map(\.id))
                    else { throw SyncIssue.stalePreview }
                    for block in lesson.blocks { try change(block.id, role: "block") }
                }
            }
        }
    }

    /// A lease prevents cache eviction while a course attachment is being
    /// inspected. The document importer checks the actual content digest again.
    public func classroomOriginal(_ path: String, from view: Snapshot) async throws -> LearningMediaImport {
        guard view.libraryScope == (try LibraryScope(root: root, home: home)),
            view.assetRevisions[path] != nil || view.loose.contains(path),
            !view.onlineAttachments.contains(path)
        else { throw SyncIssue.stalePreview }
        let lease = try leaseOriginal(path: path)
        let file = try FileTree.target(path, root: root)
        let worker = Task.detached(priority: .userInitiated) { try LearningMediaImport.prepare(file) }
        var result = try await withTaskCancellationHandler(
            operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        guard view.libraryScope == (try LibraryScope(root: root, home: home)) else { throw SyncIssue.changed }
        if let expected = view.assetRevisions[path], expected != result.media.sha256 {
            throw SyncIssue.stalePreview
        }
        if view.loose.contains(path) {
            guard let bytes = tree.loose[path], Digest.of(bytes) == result.media.sha256 else {
                throw SyncIssue.stalePreview
            }
        }
        result.reader = lease
        return result
    }
}
