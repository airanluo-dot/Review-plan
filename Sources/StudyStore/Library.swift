import Foundation
import StudyCore

public struct Snapshot: Sendable {
    public let generation: UUID
    public let root: URL
    let libraryScope: LibraryScope
    public let catalog: Catalog
    public let index: SearchIndex
    public let personal: Personal
    public let loose: [String]
    public let assetRevisions: [String: String]
    public let onlineAttachments: Set<String>
    public let fileTimes: [String: FileTime]
    public let readOnly: Bool
    public internal(set) var point: RestorePoint?
    var learningArchive = LearningArchive()
    public internal(set) var learningIssue: String? = nil
    public let warnings: [String]
    public internal(set) var undated = Set<String>()
}

struct WorkingCopy {
    var files: Files
    var personal: Personal
    var streams = [String: DiskFile]()
    var streamPatches = [String: StreamPatch]()
    var assetMoves = [String: String]()
    var incomingWithoutTimes = Set<String>()
    var mutationKind: CloudMutation.Kind?
    var extraBefore = Files()
    var extraAfter = Files()
    var alternate = Files()
    var alternateStreams = [String: DiskFile]()
    var times = FileMoments()
    var expectedTimes = FileMoments()
}

/// One writer per actor, plus an advisory library lock and read-version checks
/// for separate windows/processes. No access to the tree on the main actor.
public actor Library {
    public nonisolated let root: URL
    public nonisolated let home: URL
    var journal: Journal
    var tree = Tree()
    var snapshot: Snapshot?
    var observedScope: LibraryScope?
    var privateBytes: Data?
    // Per-library, bounded stamp cache. Never persists an authorization or URL.
    var verifiedLearningMedia = [UUID: DiskFile]()

    public init(root: URL, home: URL) {
        let normalized = root.standardizedFileURL
        self.root = normalized
        self.home = home.standardizedFileURL
        self.journal = Journal(root: normalized, home: home.standardizedFileURL)
    }

    public func acknowledgeRecovery(_ message: String) throws {
        try journal.locked {
            if try FileTree.value("recovery.txt", root: home) == Data(message.utf8) {
                try FileTree.write(nil, path: "recovery.txt", root: home)
            }
        }
    }

    public func scan(rebuild: Bool = false) throws -> Snapshot {
        try journal.locked {
            try reload(rebuild: rebuild)
        }
    }

    func reload(rebuild: Bool = false, point: RestorePoint? = nil) throws -> Snapshot {
        let data = try FileTree.value("personal.json", root: home)
        let personal = try Personal.decode(data)
        let scope = try LibraryScope(root: root, home: home)
        let previous = rebuild || scope != observedScope ? nil : snapshot
        let pages = try cloud.binding().map { DiskVaultObjects(home: home, namespace: $0.id) }
        var next = try FileTree.list(
            root, previous: previous == nil ? nil : tree, streaming: true, pageStore: pages)
        next.virtual = try cloud.assets().virtual(in: next.files, streams: next.streams, bound: pages != nil)
        let unchanged = previous != nil && next.matchesStamps(tree.stamps) && tree.virtual == next.virtual
        let (catalog, index) = try readCatalog(next, previous: previous)
        try personal.checkRoles(in: catalog)
        let readOnly = catalog.readOnly || !FileManager.default.isWritableFile(atPath: root.path)
        let missing = Set(personal.entries.keys).subtracting(catalog.identities.keys)
        var warnings = [String]()
        if let data = try FileTree.value("recovery.txt", root: home) {
            warnings.append(String(decoding: data, as: UTF8.self))
        }
        let revisions = try assetRevisions(in: next, catalog: catalog, previous: previous, unchanged: unchanged)
        next.unknownOriginalTimes = try cloud.provenance().unresolved(catalog, tree: next, revisions: revisions)
        for (path, item) in next.virtual where item.moment == nil { next.unknownOriginalTimes.insert(path) }
        let loose = try visibleOriginals(
            in: next, catalog: catalog, personal: personal, previous: previous, unchanged: unchanged)
        // Unmarked originals stay byte-preserving loose files. In a managed
        // lesson this can signal that an editor accidentally removed the IDs.
        for path in loose where path.lowercased().hasSuffix(".md") && path.split(separator: "/").count == 4 {
            let metadata = (path as NSString).deletingLastPathComponent + "/" + ContentPath.metadata
            if next.files[metadata] != nil {
                warnings.append("\(path) — 课次目录中的文档没有模块标记，已作为散件保留。若它原本是课程内容，请核对原 UUID。")
            }
        }
        if !missing.isEmpty { warnings.append("\(missing.count) 项私人记录暂时找不到原 UUID。记录已保留，请核对移动、删除或重复的资料。") }
        warnings.append(contentsOf: catalog.timeWarnings)
        let generation: UUID
        let dates: [String: FileTime]
        if unchanged, next.unknownOriginalTimes == tree.unknownOriginalTimes,
            let previous, previous.personal.eventTimes == personal.eventTimes, previous.loose == loose
        {
            generation = previous.generation
            dates = previous.fileTimes
        } else {
            generation = UUID()
            dates = try resolveTimes(catalog: catalog, tree: next, loose: loose, personal: personal, scope: scope)
        }
        var value = Snapshot(
            generation: generation, root: root, libraryScope: scope, catalog: catalog, index: index,
            personal: personal,
            loose: loose, assetRevisions: revisions, onlineAttachments: Set(next.virtual.keys), fileTimes: dates,
            readOnly: readOnly, point: point,
            warnings: warnings, undated: next.unknownOriginalTimes.subtracting(dates.keys))
        try attachLearning(to: &value, previous: previous)
        tree = next
        privateBytes = data
        snapshot = value
        observedScope = scope
        return value
    }

    private func readCatalog(_ next: Tree, previous: Snapshot?) throws -> (Catalog, SearchIndex) {
        if let previous, tree.virtual == next.virtual, next.streams == tree.streams,
            let changes = try next.documentChanges(since: tree),
            let revision = try previous.catalog.refreshingBodies(changes),
            let updated = try previous.index.replacingBodies(revision.edits)
        {
            return (revision.catalog, updated)
        }
        let catalog = try Catalog(
            files: next.files, previous: previous?.catalog, logicalAttachments: next.logicalPaths,
            verifiedModules: next.verifiedModules)
        return (catalog, SearchIndex(catalog, previous: previous?.index))
    }

    private func assetRevisions(in next: Tree, catalog: Catalog, previous: Snapshot?, unchanged: Bool) throws
        -> [String: String]
    {
        if unchanged, let previous { return previous.assetRevisions }
        var hashes = [String: String]()
        for lesson in catalog.lessons {
            for path in lesson.attachments {
                try Task.checkCancellation()
                if let original = next.streams[path] {
                    hashes[path] = original.sha256
                } else if let remote = next.virtual[path] {
                    hashes[path] = remote.attachment.contentHash.hex
                } else if let old = previous?.assetRevisions[path], tree.stamps[path] == next.stamps[path] {
                    hashes[path] = old
                } else if let data = next.files[path] {
                    hashes[path] = Digest.of(data)
                }
            }
        }
        return hashes
    }

    private func visibleOriginals(
        in next: Tree, catalog: Catalog, personal: Personal, previous: Snapshot?, unchanged: Bool
    ) throws -> [String] {
        if unchanged, let previous, previous.personal.imports == personal.imports { return previous.loose }
        if personal.imports.isEmpty { return next.loose.keys.sorted() }
        return try next.loose.compactMap { path, bytes -> String? in
            try Task.checkCancellation()
            let file = (path as NSString).lastPathComponent
            for name in Set([file, path]) {
                let fingerprint = LocalImport.receipt(for: name, bytes: bytes)
                if let lesson = personal.imports[fingerprint]?.first, catalog.identities[lesson] != nil {
                    return nil
                }
            }
            return path
        }.sorted()
    }

    /// Rehearse ownership against the *resulting* catalog, profile and
    /// original registry. The recovery preview and actual commit share this
    /// path, including when courses and private domains change together.
    func validatedCatalog(for copy: inout WorkingCopy, current: Snapshot, learning: LearningArchive) throws
        -> Catalog
    {
        var entire = try copy.files.merging(tree.loose) { _, _ in throw ContentError("", "资料与已有散件重名") }
        for (path, data) in copy.extraAfter where path.hasPrefix("loose/") {
            entire[String(path.dropFirst(6))] = data
        }
        try copy.rehomeOriginals(current)
        let assets = try copy.adjustedAssets(current: current, tree: tree, cloud: cloud)
        let ghosts = try assets.virtual(in: copy.files, streams: copy.streams, bound: cloud.binding() != nil)
        let logical = Set(ghosts.keys).union(copy.streams.keys)
        try ContentPath.validateFiles(entire, logicalAttachments: logical)
        let validated = try Catalog(files: copy.files, previous: current.catalog, logicalAttachments: logical)
        guard assets.items.values.allSatisfy({ $0.removed || validated.identities[$0.id] == nil }) else {
            throw ContentError("附件", "附件编号与课程或文档冲突，已保留原资料。")
        }
        try copy.personal.checkRoles(in: validated)
        try learning.checkOwnership(in: validated, personal: copy.personal, assets: assets)
        return validated
    }

    func mutate(_ title: String, privateOnly: Bool = false, _ body: (Snapshot, inout WorkingCopy) throws -> Void)
        throws -> Snapshot
    {
        try journal.locked {
            let current = try reload()
            var copy = WorkingCopy(files: tree.files, personal: current.personal, streams: tree.streams)
            try body(current, &copy)
            // A file/history inverse may restore an older profile. Review
            // events are append-only and are never subtracted as a counter.
            if copy.mutationKind == .restore, !current.personal.reviewEvents.isEmpty {
                try copy.personal.mergeReviewEvents(current.personal.reviewEvents.values)
            }
            let learning = try copy.proposedLearning(current)
            let auxiliary = Set(copy.extraBefore.keys).union(copy.extraAfter.keys).union(copy.streamPatches.keys)
            if !auxiliary.isEmpty, auxiliary.allSatisfy(LearningArchive.validPath),
                copy.files == tree.files, copy.streams == tree.streams, copy.personal == current.personal,
                copy.alternate.isEmpty, copy.alternateStreams.isEmpty, Set(copy.times.keys).isSubset(of: auxiliary)
            {
                try learning.checkOwnership(in: current.catalog, personal: copy.personal, assets: cloud.assets())
                let point = try journal.commit(
                    title: title, before: copy.extraBefore, after: copy.extraAfter, times: copy.times,
                    originalTimes: copy.expectedTimes, streams: copy.streamPatches, recordSync: false)
                return try reload(point: point)
            }
            if privateOnly || current.readOnly {
                guard copy.files == tree.files, copy.streams == tree.streams, copy.streamPatches.isEmpty,
                    copy.extraBefore.isEmpty, copy.extraAfter.isEmpty,
                    copy.times.isEmpty,
                    copy.alternate.isEmpty, copy.alternateStreams.isEmpty
                else { throw ContentError(root.path, "资料库只读。请检查权限或版本，私人记录仍可保存。") }
                guard copy.personal != current.personal else { return current }
                try learning.checkOwnership(in: current.catalog, personal: copy.personal)
                let prior = privateBytes.map { [Journal.state: $0] } ?? [:]
                let point = try journal.commit(
                    title: title, before: prior, after: [Journal.state: try copy.personal.encoded()])
                return try reload(point: point)
            }
            let validated = try validatedCatalog(for: &copy, current: current, learning: learning)
            try copy.retainTimeProvenance(from: current, in: validated, tree: tree, files: cloud)
            guard !validated.readOnly else { throw ContentError(root.path, "不能写入未知格式版本") }
            var before = copy.extraBefore
            var after = copy.extraAfter
            var originalTimes = FileMoments()
            for path in before.keys {
                let previous = try journal.moment(path)
                let expected = path.hasPrefix("loose/") ? tree.stamps[String(path.dropFirst(6))]?.moment : nil
                guard let previous, expected == nil || previous == expected,
                    copy.expectedTimes[path] == nil || previous == copy.expectedTimes[path]
                else { throw ContentError(path, "原件时间已变化，请重新核对后再试") }
                originalTimes[path] = previous
            }
            for (id, destination) in validated.filesByIdentity {
                if let prior = current.catalog.filesByIdentity[id], prior != destination,
                    tree.files[prior] == copy.files[destination], copy.times["content/" + destination] == nil
                {
                    copy.times["content/" + destination] = tree.stamps[prior]?.moment
                }
            }
            for key in Set(tree.files.keys).union(copy.files.keys) {
                let path = "content/" + key
                let previous = tree.stamps[key]?.moment
                guard copy.files[key] != tree.files[key] || copy.times[path] != nil else { continue }
                before[path] = tree.files[key]
                after[path] = copy.files[key]
                originalTimes[path] = previous
            }
            for path in Set(tree.streams.keys).union(copy.streams.keys)
            where tree.streams[path] != copy.streams[path] {
                let key = "content/" + path
                copy.streamPatches[key] = .init(before: tree.streams[path], after: copy.streams[path])
                originalTimes[key] = tree.stamps[path]?.moment
            }
            if current.personal != copy.personal {
                before[Journal.state] = privateBytes
                after[Journal.state] = try copy.personal.encoded()
            }
            let point = try journal.commit(
                title: title, before: before, after: after, alternate: copy.alternate, times: copy.times,
                originalTimes: originalTimes, streams: copy.streamPatches, alternateStreams: copy.alternateStreams,
                mutationKind: copy.mutationKind, assetMoves: copy.assetMoves)
            return try reload(point: point)
        }
    }

    public func check(files: Files, source: String? = nil, revision: String? = nil) throws -> UpdatePlan {
        let current = try scan()
        return try prepare(files: files, current: current, source: source, revision: revision)
    }

    public func check(folder: URL) throws -> UpdatePlan {
        try FileTree.disjoint(root, folder)
        try FileTree.disjoint(home, folder)
        let selection = ImportSelection([folder])
        let batch = try FileTree.list(folder, streaming: true, importing: true)
        return try prepare(
            files: batch.files.merging(batch.loose) { left, _ in left }, current: scan(), source: nil,
            revision: nil, times: batch.stamps.mapValues(\.moment), streams: batch.streams, selection: selection)
    }

    public func apply(_ plan: UpdatePlan, choices: [String: Resolution] = [:]) throws -> Snapshot {
        defer { withExtendedLifetime(plan) {} }
        return try mutate("应用资料更新") { current, copy in
            guard plan.libraryScope == current.libraryScope, plan.previous == current.personal.sources[plan.source],
                UpdatePlan.versions(current.catalog, copy.files, digests: current.assetRevisions) == plan.local,
                // Preserve canonical equivalence when comparing remote data, but
                // a local commit must address the exact files that were reviewed.
                plan.local.allSatisfy({ id, entry in
                    current.catalog.filesByIdentity[id]?.utf8.elementsEqual(entry.path.utf8) == true
                }),
                plan.expectedTimes.allSatisfy({ path, expected in
                    current.fileTimes[path] == expected
                        && current.fileTimes[path]?.fileMoment == expected.fileMoment
                })
            else {
                throw ContentError("", "资料已变化。请重新检查更新，原版本未被替换。")
            }
            try plan.merge(into: &copy, online: current.onlineAttachments, choices: choices)
            copy.personal.sources[plan.source] = Baseline(revision: plan.revision, entries: plan.incoming)
            copy.personal.imports.merge(plan.imports) { _, next in next }
        }
    }

    public func edit(module: UUID, block: UUID, expected: String, text: String) throws -> Snapshot {
        // A single long lecture also benefits from the existing guarded
        // incremental path, even in a library with only a few files.
        if tree.files.count >= 256 || !tree.pagedVersions.isEmpty || expected.utf8.count >= 64 << 10,
            let answer = try journal.locked({
                try saveBodyIfUnchanged(module: module, block: block, expected: expected, text: text)
            })
        {
            return answer
        }
        return try mutate("编辑课程内容") { current, copy in
            guard let path = current.catalog.identities[module],
                let doc = current.catalog.lessons.lazy.flatMap(\.modules).first(where: { $0.id == module }),
                let old = doc.blocks.first(where: { $0.id == block }), old.text.utf8.elementsEqual(expected.utf8)
            else {
                throw ContentError(current.catalog.identities[module] ?? "", "内容已在外部修改。请对照草稿和最新正文。")
            }
            let updated = try doc.replacing(block, with: text)
            copy.files[path] = Data(updated.source.utf8)
        }
    }

    func privateChange(_ body: (inout Personal) throws -> Void) throws -> Personal {
        try journal.locked {
            let old = try FileTree.value("personal.json", root: home)
            let original = try Personal.decode(old)
            var next = original
            try body(&next)
            if next != original {
                if original.roles != next.roles || original.entries.keys != next.entries.keys
                    || original.reviewEvents.keys != next.reviewEvents.keys
                    || original.boardCopies != next.boardCopies
                {
                    let known = snapshot?.learningArchive
                    let index = try FileTree.value("learning/index.json", root: home)
                    if index != nil || known?.revision != nil {
                        let archive: LearningArchive
                        if let known, known.files[LearningArchive.manifest] == index {
                            archive = known
                        } else {
                            archive = try LearningArchive.load(home: home, previous: known)
                        }
                        try archive.checkOwnership(personal: next)
                    }
                }
                let bytes = try next.encoded()
                if let old {
                    try FileTree.write(old, path: "previous.json", root: home)
                    if (try? JSONSerialization.jsonObject(with: old) as? [String: Any])?["version"] as? Int == 0,
                        try FileTree.value("legacy-v0.json", root: home) == nil
                    {
                        try FileTree.write(old, path: "legacy-v0.json", root: home)
                    }
                }
                guard try FileTree.value("personal.json", root: home) == old else {
                    throw ContentError("personal.json", "个人记录已在其他窗口修改，请重新扫描")
                }
                if let binding = try CloudFiles(home: home).binding(),
                    !original.portableChanges(to: next, scope: binding.personal).isEmpty
                {
                    try journal.commit(
                        title: "保存学习记录", before: old.map { [Journal.state: $0] } ?? [:],
                        after: [Journal.state: bytes], appendOnlyReviews: next.onlyAppendsReviews(to: original))
                } else {
                    try FileTree.write(bytes, path: "personal.json", root: home)
                }
            }
            return next
        }
    }

    public func record(_ id: UUID, expected: ProgressEntry, value: ProgressEntry) throws -> Personal {
        try privateChange { state in
            try state.observe(id, as: snapshot?.catalog.roles[id])
            var now = state.entry(id)
            if !value.note.utf8.elementsEqual(expected.note.utf8) {
                guard
                    now.note.utf8.elementsEqual(expected.note.utf8) || now.note.utf8.elementsEqual(value.note.utf8)
                else {
                    throw ContentError("个人备注", "另一窗口已修改这条备注。请保留草稿并重新核对。")
                }
                now.note = value.note
            }
            if value.mastery != expected.mastery {
                guard now.mastery == expected.mastery || now.mastery == value.mastery else {
                    throw ContentError("掌握状态", "状态已更新。请刷新后重试。")
                }
                now.mastery = value.mastery
            }
            if value.favorite != expected.favorite { now.favorite = value.favorite }
            state.entries[id] = now == ProgressEntry() ? nil : now
        }
    }

    public func saveBoard(_ id: UUID, expected: Data?, value: Data) throws -> Personal {
        try privateChange { state in
            try state.observe(id, as: "folder-3")
            _ = try JSONSerialization.jsonObject(with: value)
            if state.boards[id] == expected || state.boards[id] == value {
                state.boards[id] = value
            } else if !state.boardCopies.contains(where: { $0.lesson == id && $0.data == value }) {
                // Even closing a window during a race cannot lose its new layout.
                state.alternatives =
                    [BoardCopy(id: UUID(), lesson: id, saved: Date(), data: value)] + state.boardCopies
            }
        }
    }

    public func exchangeBoard(_ copy: BoardCopy, expected: Data?) throws -> Personal {
        try privateChange { state in
            guard state.boards[copy.lesson] == expected, state.boardCopies.contains(copy) else {
                throw ContentError("画布", "另一窗口已修改布局，请重新扫描。")
            }
            var alternatives = state.boardCopies.filter { $0.id != copy.id }
            if let expected {
                alternatives.insert(
                    BoardCopy(id: UUID(), lesson: copy.lesson, saved: Date(), data: expected), at: 0)
            }
            state.alternatives = alternatives
            state.boards[copy.lesson] = copy.data
        }
    }

    public func remember(_ position: ReadingPosition) throws -> Personal {
        try privateChange { state in
            try state.observe(position.lesson, as: "folder-3")
            try state.observe(position.module, as: "module")
            try state.observe(position.block, as: "block")
            try state.observe(position.anchor, as: "block")
            state.recent.removeAll { $0 == position.lesson }
            state.recent.insert(position.lesson, at: 0)
            state.positions[position.lesson] = position
        }
    }
}
