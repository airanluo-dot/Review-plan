import Foundation
import StudyCore

extension Library {
    /// A body-only edit has a single write set and does not alter identity,
    /// paths, references or ordering. Revalidate its exact inputs under the same
    /// journal lock as every other save. Any structural change uses mutate().
    ///
    /// The file presenter still reconciles independent external edits. A full
    /// pinned scan and validation are always performed before publication.
    func saveBodyIfUnchanged(
        module: UUID, block: UUID, expected: String, text: String
    ) throws -> Snapshot? {
        guard let current = snapshot, !current.readOnly,
            let observedScope, observedScope == (try LibraryScope(root: root, home: home)),
            try FileTree.value("personal.json", root: home) == privateBytes,
            let path = current.catalog.identities[module], current.catalog.identities[block] == path,
            let previous = tree.files[path], let stamp = tree.stamps[path],
            let lesson = current.catalog.lessons.first(where: { path.hasPrefix($0.path + "/") }),
            let doc = lesson.modules.first(where: { $0.id == module }),
            let body = doc.blocks.first(where: { $0.id == block }), body.text.utf8.elementsEqual(expected.utf8),
            FileManager.default.isWritableFile(atPath: root.path)
        else { return nil }
        let dependencies = Set(doc.blocks.flatMap(\.attachments)).union([
            path, lesson.path + "/review.json", lesson.unit.path + "/review.json",
            lesson.course.path + "/review.json",
        ])
        var virtual: [String: CloudAsset]?
        for name in dependencies {
            try Task.checkCancellation()
            if let record = tree.virtual[name] {
                if virtual == nil { virtual = try cloud.assets().byKey() }
                guard virtual?[record.key]?.blob == record.blob else { return nil }
                continue
            }
            guard let known = tree.stamps[name], let url = try? FileTree.target(name, root: root),
                try Stamp.inspect(url) == known
            else { return nil }
        }
        let revised = try doc.replacing(block, with: text)
        let bytes = Data(revised.source.utf8)
        guard bytes != previous else {
            return Snapshot(
                generation: current.generation, root: root, libraryScope: observedScope, catalog: current.catalog,
                index: current.index, personal: current.personal, loose: current.loose,
                assetRevisions: current.assetRevisions, onlineAttachments: current.onlineAttachments,
                fileTimes: current.fileTimes, readOnly: current.readOnly, point: nil,
                learningArchive: current.learningArchive, learningIssue: current.learningIssue,
                warnings: current.warnings,
                undated: current.undated)
        }
        let total = tree.files.values.reduce(0) { $0 + $1.count } + tree.loose.values.reduce(0) { $0 + $1.count }
        guard total - previous.count <= ContentPath.maxTotal - bytes.count else {
            throw ContentError(path, "资料库已达到工作集上限，请保留草稿并释放空间")
        }
        guard let refreshed = try current.catalog.refreshingBodies([path: bytes]),
            let index = try current.index.replacingBodies(refreshed.edits),
            current.fileTimes[path]?.canOverride == true || current.undated.contains(path)
        else { return nil }
        let key = "content/" + path
        let point = try journal.commit(
            title: "编辑课程内容", before: [key: previous], after: [key: bytes],
            originalTimes: [key: stamp.moment])
        let url = try FileTree.target(path, root: root)
        let newStamp = try Stamp.inspect(url)
        guard newStamp.size == bytes.count,
            try FileTree.bytes(url, matching: newStamp, limit: ContentPath.maxText, cancellable: false) == bytes
        else { throw ContentError(path, "保存后原件又发生变化，请刷新核对。") }
        let time =
            current.fileTimes[path]?.replacingStamp(newStamp)
            ?? FileTime.authored(newStamp, path: path, scope: observedScope, module: doc, lesson: lesson)
        var times = current.fileTimes
        times[path] = time
        let answer = Snapshot(
            generation: UUID(), root: root, libraryScope: observedScope, catalog: refreshed.catalog, index: index,
            personal: current.personal, loose: current.loose, assetRevisions: current.assetRevisions,
            onlineAttachments: current.onlineAttachments, fileTimes: times,
            readOnly: current.readOnly, point: point, learningArchive: current.learningArchive,
            learningIssue: current.learningIssue, warnings: current.warnings,
            undated: current.undated.subtracting([path]))
        tree.unknownOriginalTimes.remove(path)
        tree.stamps[path] = newStamp
        tree.files[path] = bytes
        tree.pagedVersions[path] = nil
        tree.verifiedModules[path] = nil
        snapshot = answer
        return answer
    }
}
