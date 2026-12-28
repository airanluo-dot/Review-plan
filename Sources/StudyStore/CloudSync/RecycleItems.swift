import Foundation
import StudyCore

extension Library {
    /// One local journal transaction per selection. Move only validated
    /// members of the catalog. Unmanaged neighbours and loose files stay put.
    public func trash(_ ids: Set<UUID>) throws -> Snapshot {
        try mutate("移入回收站") { current, copy in
            copy.mutationKind = .remove
            let baseline = try cloud.assets()
            var table = baseline
            var indexed = try baseline.byKey()
            let binding = try cloud.binding()
            let options = binding?.options ?? .init()
            let catalog = current.catalog
            let owners = Dictionary(uniqueKeysWithValues: catalog.lessons.map { ($0.path, $0.id) })
            let folders = Dictionary(uniqueKeysWithValues: (catalog.courses + catalog.units).map { ($0.path, $0) })
            for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard id != Catalog.inboxID, id != Catalog.unfiledID else {
                    throw ContentError("待整理", "内建目录需要保留。请先整理其中的课次。")
                }
                let title: String, directory: String
                var info: TrashArchive
                if let lesson = catalog.lessons.first(where: { $0.id == id }) {
                    title = lesson.title
                    directory = lesson.path
                    info = .init(kind: .lesson, parent: lesson.unit.id, subject: id)
                } else if let course = catalog.courses.first(where: { $0.id == id }) {
                    title = course.title
                    directory = course.path
                    info = .init(kind: .course, parent: nil, subject: id)
                } else if let unit = catalog.units.first(where: { $0.id == id }) {
                    title = unit.title
                    directory = unit.path
                    let parent = folders[(unit.path as NSString).deletingLastPathComponent]
                    guard let parent else { throw SyncIssue.changed }
                    info = .init(kind: .unit, parent: parent.id, subject: id)
                } else if let lesson = catalog.lessons.first(where: { $0.modules.contains(where: { $0.id == id }) }
                ),
                    let document = lesson.modules.first(where: { $0.id == id }), !document.header.isReadOnly
                {
                    title = document.title
                    directory = lesson.path
                    info = .init(kind: .module, parent: lesson.id, subject: id, file: document.path)
                    var dependencies = [ArchivedDependency]()
                    for relative in document.referencedOriginals.sorted() {
                        let path = lesson.path + "/" + relative
                        let item = try archiveIdentity(
                            lesson: lesson.id, path: path, indexed: indexed, options: options,
                            unbound: binding == nil)
                        if table.items[item.id] == nil {
                            // Before the first connection there may be no ledger.
                            // Persist a referenced identity in this same edit.
                            table.items[item.id] = item
                            indexed[item.key] = item
                        }
                        dependencies.append(.init(id: item.id, relativePath: relative))
                    }
                    info.dependencies = dependencies
                } else {
                    throw ContentError("", "资料已移动、只读或已删除。请刷新后重试。")
                }
                func includes(_ path: String) -> Bool {
                    if let only = info.file { return path == only }
                    return path.hasPrefix(directory + "/")
                }
                let online = current.onlineAttachments.filter(includes)
                guard online.isEmpty else { throw SyncIssue.waitingForDownload(online.sorted()) }
                let token = UUID()
                var saved = [String: String]()
                let paths = Set(tree.files.keys).union(tree.streams.keys).filter(includes)
                guard !paths.isEmpty else { throw SyncIssue.changed }
                for path in paths {
                    guard copy.files[path] != nil || copy.streams[path] != nil else {
                        throw ContentError(title, "选择的目录和文件有重叠，请只选择父目录。")
                    }
                    try archiveBytes(path, token: token, saved: &saved, copy: &copy)
                    copy.files[path] = nil
                    copy.streams[path] = nil
                }
                for path in paths where path.split(separator: "/").count >= 5 {
                    let owner = path.split(separator: "/").prefix(3).joined(separator: "/")
                    guard let lesson = owners[owner] else { throw SyncIssue.changed }
                    let item = try archiveIdentity(
                        lesson: lesson, path: path, indexed: indexed, options: options, unbound: binding == nil)
                    try verifyRemoval(item)
                    let version = try archivedVersion(item, current: current)
                    info.originals.append(version)
                    try copy.personal.detachTime(of: item)
                }
                info.originals.sort { $0.path < $1.path }
                info.undated = missingTimeKeys(for: Set(paths), in: current)
                let entry = TrashEntry(
                    id: token, lesson: info.kind == .module ? info.parent ?? id : id,
                    title: title, date: Date(), directory: directory, files: saved, archive: info)
                try entry.validateArchive()
                copy.personal.trash.append(entry)
            }
            if table != baseline {
                copy.extraBefore[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
                copy.extraAfter[CloudPaths.assets] = try CloudFiles.encode(table)
            }
        }
    }

    func missingTimeKeys(for paths: Set<String>, in snapshot: Snapshot) -> [String]? {
        let unknown = paths.intersection(tree.unknownOriginalTimes)
        guard !unknown.isEmpty else { return nil }
        return snapshot.catalog.filesByIdentity.compactMap { key, path in unknown.contains(path) ? key : nil }
            .sorted()
    }

    nonisolated func verifyRemoval(_ item: CloudAsset) throws {
        guard item.transfer == nil else { throw SyncIssue.protected }
        // All readers also enter through write.lock. No new preview can
        // acquire a shared lease before this mutation is committed.
        _ = try AssetReaderLease(home: home, id: item.id, exclusive: true)
    }

    /// A ledger entry is authoritative only within its original lesson. An
    /// unindexed resident file gets its first UUID here, never a deleted one.
    func archiveIdentity(
        lesson: UUID, path: String, indexed: [String: CloudAsset],
        options: SyncOptions, unbound: Bool = false
    ) throws -> CloudAsset {
        let relative = path.split(separator: "/").dropFirst(3).joined(separator: "/")
        if var item = indexed[CloudAsset.key(lesson, relative)] {
            if tree.stamps[path] == nil {
                guard let virtual = tree.virtual[path], virtual.id == item.id,
                    virtual.availability != .missing, virtual.confirmed
                else { throw SyncIssue.missing(path) }
            }
            item.path = path
            return item
        }
        guard let stamp = tree.stamps[path], tree.files[path] != nil || tree.streams[path] != nil else {
            throw SyncIssue.missing(path)
        }
        var item = try CloudAsset.localVersion(
            lesson: lesson, path: path, data: tree.files[path], stream: tree.streams[path], options: options,
            moment: tree.unknownOriginalTimes.contains(path) ? nil : stamp.moment)
        if unbound { item.pendingStorageChoice = true }
        return item
    }

    func archivedVersion(_ item: CloudAsset, current: Snapshot) throws -> ArchivedOriginal {
        var actual = item
        let moment =
            tree.unknownOriginalTimes.contains(item.path) ? nil : tree.stamps[item.path]?.moment ?? item.moment
        if current.assetRevisions[item.path] != item.attachment.contentHash.hex {
            actual = try CloudAsset.localVersion(
                lesson: item.lessonID, path: item.path,
                data: tree.files[item.path], stream: tree.streams[item.path],
                options: cloud.binding()?.options ?? .init(),
                moment: moment, prior: item)
        }
        actual.moment = moment
        let version = ArchivedOriginal(actual)
        if tree.stamps[item.path] != nil {
            try version.verify(data: tree.files[item.path], stream: tree.streams[item.path])
        }
        return version
    }

    /// The same physical storage and digest format as the original lesson
    /// trash and private v1 export. Large originals never enter a Data buffer.
    func archiveBytes(_ path: String, token: UUID, saved: inout [String: String], copy: inout WorkingCopy) throws {
        let key = "private/trash/\(token)/" + path
        guard let stamp = tree.stamps[path], saved[path] == nil else { throw SyncIssue.changed }
        if let data = tree.files[path] {
            copy.extraAfter[key] = data
            saved[path] = Digest.of(data)
        } else if let file = tree.streams[path] {
            copy.streamPatches[key] = .init(after: file)
            saved[path] = file.sha256
        } else {
            throw SyncIssue.missing(path)
        }
        copy.times[key] = stamp.moment
    }

    public func recoverTrash(_ token: UUID, to destination: UUID? = nil, restoreReferences: Bool = true) throws
        -> Snapshot
    {
        try mutate("从回收站恢复") { current, copy in
            guard let entry = current.personal.trash.first(where: { $0.id == token }) else {
                throw ContentError("", "此项已恢复。请刷新回收站。")
            }
            try entry.validateArchive()
            guard !entry.needsOriginal else { throw SyncIssue.waitingForDownload([entry.originalPath]) }
            copy.mutationKind = .restore
            let folder = try restoreFolder(entry, to: destination, current: current, copy: copy)
            let links = Dictionary(uniqueKeysWithValues: (entry.archive?.links ?? []).map { ($0.path, $0) })
            let originals = Dictionary(uniqueKeysWithValues: (entry.archive?.originals ?? []).map { ($0.path, $0) })
            var known = Set(copy.files.keys.map(ContentPath.key))
            known.formUnion(copy.streams.keys.map(ContentPath.key))
            known.formUnion(current.onlineAttachments.map(ContentPath.key))

            for (path, digest) in entry.files {
                try Task.checkCancellation()
                let archived = entry.privatePath(path)
                guard let prior = try journal.diskFile(archived), prior.sha256 == digest else {
                    throw ContentError(path, "回收站原件无法核对。已停止恢复，未替换任何资料。")
                }
                let time = prior.stamp.moment
                if let link = links[path] {
                    let bytes = try FileTree.readFile(prior.url, limit: ContentPath.maxText)
                    guard Digest.of(bytes) == digest else { throw CloudTransportError.invalidObject }
                    copy.extraBefore[archived] = bytes
                    copy.expectedTimes[archived] = time
                    if restoreReferences {
                        guard let currentPath = current.catalog.identities[link.module],
                            (currentPath as NSString).deletingLastPathComponent == folder,
                            let now = copy.files[currentPath], Digest.of(now) == link.cleaned,
                            let source = String(data: bytes, encoding: .utf8),
                            try Markdown.parse(source, at: currentPath).id == link.module
                        else {
                            throw ContentError(entry.title, "移除后，引用它的文档已更改。可选择“仅恢复附件”，保留最新正文。")
                        }
                        copy.files[currentPath] = bytes
                        copy.times["content/" + currentPath] = time
                    }
                    continue
                }
                let target = folder + path.dropFirst(entry.directory.count)
                guard known.insert(ContentPath.key(target)).inserted else {
                    throw ContentError(target, "恢复位置已有同名文件。请先给现有文件改名，或选择其他位置。")
                }
                if ImportBatch.stream(path, size: prior.stamp.size, importing: false, archive: false) {
                    try prior.validateAttachment(path: target)
                    copy.streams[target] = prior
                    copy.streamPatches[archived] = .init(before: prior)
                } else {
                    let data = try FileTree.readFile(prior.url)
                    guard Digest.of(data) == digest else { throw CloudTransportError.invalidObject }
                    if entry.kind == .module {
                        copy.files[target] = try restoredModule(
                            data, entry: entry, target: target, current: current)
                    } else {
                        if path == entry.directory + "/review.json" {
                            guard try Header.read(data, at: target).id == entry.subject else {
                                throw SyncIssue.changed
                            }
                        }
                        copy.files[target] = data
                    }
                    copy.extraBefore[archived] = data
                    copy.expectedTimes[archived] = time
                }
                copy.times["content/" + target] = originals[path]?.time ?? time
            }
            if let archived = entry.archive?.originals, !archived.isEmpty {
                var table = try cloud.assets()
                for original in archived {
                    let path = folder + original.path.dropFirst(entry.directory.count)
                    let owner = path.split(separator: "/").prefix(3).joined(separator: "/")
                    guard let metadata = copy.files[owner + "/review.json"],
                        try Header.read(metadata, at: owner).id == original.lesson,
                        current.catalog.identities[original.item.id] == nil,
                        table.items[original.item.id]?.removed != false
                    else {
                        throw ContentError(path, "这个附件编号已被使用，或课次身份已变化。已保留回收站中的原件。")
                    }
                    try original.verify(data: copy.files[path], stream: copy.streams[path])
                    let restored = original.asset(at: path, online: false)
                    table.items[restored.id] = restored
                    try copy.personal.reattachTime(of: restored)
                }
                copy.extraBefore[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
                copy.extraAfter[CloudPaths.assets] = try CloudFiles.encode(table)
            }
            if let archived = entry.archive?.undated {
                let restored = Set(entry.files.keys.map { folder + $0.dropFirst(entry.directory.count) })
                let keys = Set(archived)
                let rows = try CloudAssets.lessons(in: copy.files)
                let owners = Dictionary(uniqueKeysWithValues: rows.map { ($0.value, $0.key) })
                for path in restored {
                    let components = path.split(separator: "/")
                    if components.count == 4, path.lowercased().hasSuffix(".md"),
                        restoreReferences || !entry.hasReferences, let data = copy.files[path],
                        let text = String(data: data, encoding: .utf8)
                    {
                        let id = try Markdown.parse(text, at: path).id
                        let key = "module:\(id)"
                        if keys.contains(key) { copy.incomingWithoutTimes.insert(key) }
                    } else if components.count >= 5,
                        let parent = owners[components.prefix(3).joined(separator: "/")]
                    {
                        let key = CloudAsset.key(parent, components.dropFirst(3).joined(separator: "/"))
                        if keys.contains(key) { copy.incomingWithoutTimes.insert(key) }
                    }
                }
            }
            copy.personal.trash.removeAll { $0.id == token }
        }
    }

    private func restoredModule(
        _ bytes: Data, entry: TrashEntry, target: String,
        current: Snapshot
    ) throws -> Data {
        guard let source = String(data: bytes, encoding: .utf8),
            let lesson = current.catalog.lessons.first(where: { $0.id == entry.lesson })
        else {
            throw SyncIssue.changed
        }
        let document = try Markdown.parse(source, at: target)
        let references = document.referencedOriginals
        let dependencies = entry.archive?.dependencies ?? []
        guard document.id == entry.subject, Set(dependencies.map(\.relativePath)) == references else {
            throw ContentError(entry.title, "回收记录缺少可核对的附件编号。请从已核实的历史版本或完整备份恢复。")
        }
        guard !references.isEmpty else { return bytes }
        let assets = try cloud.assets()
        var moved = [String: String]()
        for dependency in dependencies {
            guard let item = assets.items[dependency.id], item.id == dependency.id, !item.removed,
                item.lessonID == entry.lesson
            else {
                throw ContentError(dependency.relativePath, "原附件已移除或移到其他课次。请先恢复原编号的附件，再恢复模块。")
            }
            try item.validate()
            let path = lesson.path + "/" + item.attachment.relativePath
            guard lesson.attachments.contains(path),
                tree.stamps[path] != nil
                    || (tree.virtual[path]?.id == item.id
                        && tree.virtual[path]?.availability != .missing && item.confirmed)
            else {
                throw SyncIssue.missing(path)
            }
            moved[dependency.relativePath] = item.attachment.relativePath
        }
        return try document.rebindingOriginals(moved)
    }

    private func restoreFolder(_ entry: TrashEntry, to target: UUID?, current: Snapshot, copy: WorkingCopy) throws
        -> String
    {
        let catalog = current.catalog
        let parent = target ?? entry.archive?.parent
        let original = (entry.directory as NSString).deletingLastPathComponent
        let name = (entry.directory as NSString).lastPathComponent
        switch entry.kind {
        case .course:
            guard target == nil else { throw SyncIssue.changed }
            return Self.nextDirectory(name, in: copy.files)
        case .unit, .lesson:
            let choices = entry.kind == .unit ? catalog.courses : catalog.units
            guard let destination = choices.first(where: { parent == nil ? $0.path == original : $0.id == parent })
            else { throw ContentError(entry.title, "原目录已移动或删除。请先恢复上级目录，或另选恢复位置。") }
            return Self.nextDirectory(destination.path + "/" + name, in: copy.files)
        case .module, .attachment:
            guard target == nil || target == entry.lesson,
                let destination = catalog.lessons.first(where: { $0.id == entry.lesson })
            else {
                throw ContentError(entry.title, "原课次已移除。请先恢复原课次。")
            }
            return destination.path
        }
    }
}
