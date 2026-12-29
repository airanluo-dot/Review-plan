import Foundation
import StudyCore

extension Snapshot {
    public var learning: LearningRecords { learningArchive.records }
    public var learningRevision: UUID? { learningArchive.revision }
}

extension Library {
    /// Learning changes share the per-library lock, recovery journal and Undo
    /// stack. A sidecar must not cause a public edit or a GitHub queue entry.
    public func saveLearning(
        _ value: LearningRecords, from base: Snapshot, title: String, adding imports: [LearningMediaImport] = []
    ) throws -> Snapshot {
        defer { withExtendedLifetime(imports) {} }
        return try journal.locked {
            let scope = try LibraryScope(root: root, home: home)
            guard base.libraryScope == scope, base.learningIssue == nil,
                var current = snapshot, current.libraryScope == scope
            else { throw ContentError("学习记录", "资料库已切换或尚未完成读取，请重新扫描。") }
            let prior = try LearningArchive.load(home: home, previous: current.learningArchive)
            let next = try prior.applying(value, comparedTo: base.learningArchive)
            let removed = Set(prior.records.media).subtracting(next.records.media)
            let added = Set(next.records.media).subtracting(prior.records.media)
            guard added == Set(imports.map(\.media)), imports.count == added.count,
                Set(removed.map(\.id)).isDisjoint(with: added.map(\.id))
            else { throw ContentError("私人原件", "导入清单与媒体引用不符，已取消写入。") }
            var patches = [String: StreamPatch]()
            for item in removed {
                guard let file = try journal.diskFile(item.path) else { throw LearningArchive.invalid }
                try item.verify(file)
                patches[item.path] = StreamPatch(before: file)
            }
            for item in imports {
                try item.verifySource()
                try item.media.verify(item.file)
                patches[item.media.path] = StreamPatch(after: item.file)
            }
            let paths = Set(prior.files.keys).union(next.files.keys).filter { prior.files[$0] != next.files[$0] }
            let point = try journal.commit(
                title: title, before: prior.files.filter { paths.contains($0.key) },
                after: next.files.filter { paths.contains($0.key) }, streams: patches, recordSync: false)
            current.point = point
            current.learningArchive = next
            current.learningIssue = nil
            snapshot = current
            return current
        }
    }

    /// No external file URLs or file bookmarks are stored in the private data.
    public func learningMediaURL(_ id: UUID, from source: Snapshot) throws -> URL {
        try journal.locked {
            guard source.libraryScope == (try LibraryScope(root: root, home: home)),
                let item = source.learning.media.first(where: { $0.id == id }),
                let file = try journal.diskFile(item.path)
            else { throw ContentError("私人原件", "找不到这份原件，请刷新资料库后重试。") }
            try item.verify(file)
            return file.url
        }
    }

    /// Skip optional private workspaces on a damaged/future archive. Its bytes
    /// remain untouched. Ordinary course reading and old learning events work.
    func attachLearning(to value: inout Snapshot, previous: Snapshot?) throws {
        do {
            value.learningArchive = try LearningArchive.load(home: home, previous: previous?.learningArchive)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            value.learningIssue = LearningArchive.invalid.localizedDescription
        }
    }
}

extension WorkingCopy {
    /// Restore/Undo must validate the proposed index and all changed media
    /// together *before* the journal can commit a single byte.
    func checkLearning(_ current: Snapshot) throws {
        let touched = Set(extraBefore.keys).union(extraAfter.keys).union(streamPatches.keys)
            .filter { $0.hasPrefix(LearningArchive.directory) }
        guard !touched.isEmpty else { return }
        guard current.learningIssue == nil, touched.allSatisfy(LearningArchive.validPath) else {
            throw LearningArchive.invalid
        }
        var revised = current.learningArchive.files
        for path in touched where !LearningMedia.validPath(path) {
            guard streamPatches[path] == nil, extraBefore[path] == revised[path] else {
                throw LearningArchive.invalid
            }
            revised[path] = extraAfter[path]
        }
        let proposed = try LearningArchive.decode(revised, caching: current.learningArchive)
        let old = Dictionary(uniqueKeysWithValues: current.learning.media.map { ($0.path, $0) })
        let new = Dictionary(uniqueKeysWithValues: proposed.records.media.map { ($0.path, $0) })
        for path in Set(old.keys).union(new.keys).union(touched.filter(LearningMedia.validPath)) {
            if let patch = streamPatches[path] {
                guard patch.before?.sha256 == old[path]?.sha256, patch.after?.sha256 == new[path]?.sha256,
                    patch.after?.size == new[path]?.byteCount, patch.before?.size == old[path]?.byteCount,
                    extraAfter[path] == nil, extraBefore[path] == nil
                else { throw LearningArchive.invalid }
            } else if old[path] != new[path] || touched.contains(path) {
                throw LearningArchive.invalid
            }
        }
    }
}
