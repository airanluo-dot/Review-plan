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
            // A long-running model request may have used a course block that
            // changed on disk before the result reached its confirmation sheet.
            if value.classroom.results != base.learning.classroom.results {
                let priorIDs = Set(base.learning.classroom.results.map(\.id))
                let sources = value.classroom.results.lazy.filter { !priorIDs.contains($0.id) }
                    .flatMap(\.suggestions).flatMap(\.citations)
                if sources.contains(where: {
                    if case .block = $0.source { return true }; return false
                }) {
                    current = try reload()
                    for citation in sources {
                        guard
                            let text = citation.resolve(in: current.catalog, classroom: current.learning.classroom),
                            text.range(of: citation.excerpt, options: .literal) != nil
                        else { throw ContentError("课堂资料", "原文已修改，未保存过期结果。请重新整理。") }
                    }
                }
            }
            let prior = try LearningArchive.load(home: home, previous: current.learningArchive)
            let next = try prior.applying(value, comparedTo: base.learningArchive)
            if !next.identifiers.isEmpty {
                // An unrelated editor can introduce the very same UUID after
                // this window scanned. Changes to titles alone may also conceal
                // replaced files. Reuse the catalog only for an exact generation.
                if !next.identifiers.isSubset(of: prior.identifiers),
                    try !FileTree.matchesGeneration(root, expected: tree.stamps)
                {
                    current = try reload()
                }
                guard current.learningIssue == nil else { throw LearningArchive.invalid }
                let state = try FileTree.value("personal.json", root: home)
                let profile = state == privateBytes ? current.personal : try Personal.decode(state)
                try next.checkOwnership(in: current.catalog, personal: profile, assets: cloud.assets())
            }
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
    public func learningMediaURL(_ id: UUID, from source: Snapshot) async throws -> URL {
        try await checkedMedia(id, from: source).file.url
    }

    public nonisolated func exportLearningMedia(
        _ id: UUID, from source: Snapshot, to destination: PrivateStudyExport
    ) async throws -> URL {
        let value = try await checkedMedia(id, from: source)
        return try destination.write(value.file, media: value.media)
    }

    /// Do not hold the writer lock while hashing a long recording. Verify
    /// both directory identities again on return and retain only the observed
    /// inode/size/mtime/ctime stamp. A changed original must be re-read.
    private func checkedMedia(_ id: UUID, from source: Snapshot) async throws -> (
        media: LearningMedia, file: DiskFile
    ) {
        let (item, url, stamp) = try journal.locked { () -> (LearningMedia, URL, Stamp) in
            guard source.libraryScope == (try LibraryScope(root: root, home: home)),
                let item = source.learning.media.first(where: { $0.id == id })
            else { throw ContentError("私人原件", "找不到这份原件，请刷新资料库后重试。") }
            let url = try FileTree.target(String(item.path.dropFirst(8)), root: home)
            return (item, url, try Stamp.inspect(url))
        }
        if let cached = verifiedLearningMedia[id], cached.stamp == stamp, cached.url == url {
            try item.verify(cached)
            return (item, cached)
        }
        let worker = Task.detached(priority: .userInitiated) {
            try DiskFile(url, expected: item.sha256)
        }
        let file = try await withTaskCancellationHandler(
            operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        try item.verify(file)
        try journal.locked {
            guard source.libraryScope == (try LibraryScope(root: root, home: home)), file.stamp == stamp,
                try FileTree.target(String(item.path.dropFirst(8)), root: home) == url,
                try Stamp.inspect(url) == stamp
            else { throw SyncIssue.changed }
        }
        if verifiedLearningMedia.count >= 64, let evicted = verifiedLearningMedia.keys.first {
            verifiedLearningMedia[evicted] = nil
        }
        verifiedLearningMedia[id] = file
        return (item, file)
    }

    /// Skip optional private workspaces on a damaged/future archive. Its bytes
    /// remain untouched. Ordinary course reading and old learning events work.
    func attachLearning(to value: inout Snapshot, previous: Snapshot?) throws {
        do {
            let archive = try LearningArchive.load(home: home, previous: previous?.learningArchive)
            if value.generation != previous?.generation || archive.revision != previous?.learningRevision
                || previous?.personal.reviewEvents.keys != value.personal.reviewEvents.keys
                || previous?.personal.entries.keys != value.personal.entries.keys
                || previous?.personal.roles != value.personal.roles
                || previous?.personal.boardCopies != value.personal.boardCopies
                || previous?.learningArchive.files != archive.files
            {
                try archive.checkOwnership(in: value.catalog, personal: value.personal)
            }
            value.learningArchive = archive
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
    func proposedLearning(_ current: Snapshot) throws -> LearningArchive {
        let touched = Set(extraBefore.keys).union(extraAfter.keys).union(streamPatches.keys)
            .filter { $0.hasPrefix(LearningArchive.directory) }
        guard !touched.isEmpty else { return current.learningArchive }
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
        return proposed
    }
}
