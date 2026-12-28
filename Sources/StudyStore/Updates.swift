import Foundation
import StudyCore

public enum Difference: String, Codable, CaseIterable, Sendable {
    case addition = "新增", change = "修改", move = "移动", deletion = "删除", conflict = "冲突"
}

public enum Resolution: String, Sendable, CaseIterable {
    case local = "保留本地", incoming = "采用传入版本"
}

public struct UpdateItem: Sendable, Identifiable {
    public let id: String
    public let kind: Difference
    public let oldPath: String?
    public let newPath: String?
    public let localText: String?
    public let incomingText: String?
    public var label: String { newPath ?? oldPath ?? id }
}

/// A local first import is reviewed in study units, not internal manifest rows.
public struct LessonPreview: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let destination: String
    public let modules: Int
    public let attachments: Int

    init(_ lesson: Lesson) {
        id = lesson.id
        title = lesson.title
        destination = lesson.isInbox ? "待整理" : lesson.course.title + " › " + lesson.unit.title
        modules = lesson.modules.count
        attachments = lesson.attachments.count
    }
}

public struct UpdatePlan: Sendable, Identifiable {
    public let id = UUID()
    public let source: String
    public let revision: String
    public let previousRevision: String?
    public let items: [UpdateItem]
    public let initialLessons: [LessonPreview]
    public var conflicts: [UpdateItem] { items.filter { $0.kind == .conflict } }
    public var isCurrent: Bool { items.isEmpty && previousRevision == revision }
    let local: [String: FileVersion]
    let previous: Baseline?
    let incoming: [String: FileVersion]
    let staged: Files
    let stagedStreams: [String: DiskFile]
    private let selection: ImportSelection?
    private let staging: ImportStaging
    let stagedTimes: FileMoments
    let expectedTimes: [String: FileTime]
    let libraryScope: LibraryScope
    let imports: [String: [UUID]]

    static func versions(
        _ catalog: Catalog, _ files: Files, digests: [String: String] = [:]
    ) -> [String: FileVersion] {
        catalog.filesByIdentity.compactMapValues { path in
            (digests[path] ?? files[path].map(Digest.of)).map { FileVersion(path: path, digest: $0) }
        }
    }

    init(
        current: Snapshot, files: Files, staged: Files, source: String?,
        revision: String?, imports: [String: [UUID]] = [:], stagedTimes: FileMoments = [:],
        streams: [String: DiskFile], selection: ImportSelection?, staging: ImportStaging
    ) throws {
        self.staging = staging
        self.selection = selection
        stagedStreams = streams
        let logical = Set(streams.keys)
        let initial = try Catalog(files: staged, previous: current.catalog, logicalAttachments: logical)
        try current.personal.checkRoles(in: initial)
        let (staged, catalog) = try ContentMigration.normalized(
            staged, catalog: initial, logicalAttachments: logical)
        let ids = catalog.courses.map(\.id.uuidString).sorted().joined(separator: ",")
        let key = source ?? "package:" + ids
        let base = current.personal.sources[key]
        let local = Self.versions(current.catalog, files, digests: current.assetRevisions)
        let incoming = Self.versions(catalog, staged, digests: streams.mapValues(\.sha256))
        guard !incoming.isEmpty else { throw ContentError("", "未找到可导入的资料。空目录不会删除本地资料。") }
        let currentPaths = Dictionary(uniqueKeysWithValues: local.map { (ContentPath.key($0.value.path), $0.key) })
        for (id, file) in incoming {
            if let occupant = currentPaths[ContentPath.key(file.path)], occupant != id {
                throw ContentError(file.path, "同一路径指向不同 UUID。已保留本地版本，请核对身份或重命名独立副本。")
            }
        }
        var changes = [UpdateItem]()
        let keys = Set(incoming.keys).union((base?.entries ?? [:]).keys)
        for id in keys.sorted() {
            try Task.checkCancellation()
            let old = base?.entries[id]
            let here = local[id]
            let there = incoming[id]
            if here == there || there == old { continue }
            let kind: Difference
            if here != old {
                kind = .conflict
            } else if here == nil {
                kind = .addition
            } else if there == nil {
                kind = .deletion
            } else if here?.path != there?.path {
                kind = .move
            } else {
                kind = .change
            }
            func preview(_ file: FileVersion?, in tree: Files) -> String? {
                guard kind == .conflict, let path = file?.path, let data = tree[path],
                    ["md", "txt", "json"].contains((path as NSString).pathExtension.lowercased())
                else { return nil }
                return String(decoding: data.prefix(32_768), as: UTF8.self)
            }
            changes.append(
                UpdateItem(
                    id: id, kind: kind, oldPath: here?.path, newPath: there?.path,
                    localText: preview(here, in: files), incomingText: preview(there, in: staged)))
        }

        // Deleting a folder competes with additions or edits anywhere in its subtree.
        // Check ancestry in linear time, even for a large batch deletion.
        func changedParents(_ branch: [String: FileVersion], excluding: [String: FileVersion]?) -> Set<String> {
            var parents = Set<String>()
            for (id, file) in branch where base?.entries[id] != file && excluding?[id] == nil {
                let parts = file.path.components(separatedBy: "/")
                for depth in 1...min(3, parts.count - 1) {
                    parents.insert(parts.prefix(depth).joined(separator: "/") + "/review.json")
                }
            }
            return parents
        }
        let localParents = changedParents(local, excluding: incoming)
        let incomingParents = changedParents(incoming, excluding: nil)
        for index in changes.indices {
            let change = changes[index]
            guard change.kind == .deletion, change.id.hasPrefix("folder:"), let path = change.oldPath,
                localParents.contains(path)
            else { continue }
            changes[index] = UpdateItem(
                id: change.id, kind: .conflict, oldPath: path, newPath: nil,
                localText: "此目录含本地新增或修改的资料。保留本地将一并保留目录及其子项。", incomingText: nil)
        }
        for (id, file) in incoming
        where id.hasPrefix("folder:") && local[id] == nil && base?.entries[id] == file
            && incomingParents.contains(file.path)
        {
            changes.append(
                UpdateItem(
                    id: id, kind: .conflict, oldPath: nil, newPath: file.path,
                    localText: nil, incomingText: "本地已移除此目录。采用传入版本会恢复目录及其子项。"))
        }
        self.items = changes.sorted { $0.label < $1.label }
        if base == nil && !key.hasPrefix("github:") && !changes.isEmpty
            && changes.allSatisfy({ $0.kind == .addition })
        {
            let added = Set(changes.compactMap(\.newPath))
            let lessons = catalog.lessons.filter { added.contains($0.path + "/review.json") }
            self.initialLessons = lessons.count == catalog.lessons.count ? lessons.map(LessonPreview.init) : []
        } else {
            self.initialLessons = []
        }
        self.local = local
        self.incoming = incoming
        libraryScope = current.libraryScope
        self.source = key
        self.staged = staged
        self.stagedTimes = stagedTimes
        let touched = Set(changes.compactMap(\.oldPath))
        self.expectedTimes = current.fileTimes.filter { touched.contains($0.key) }
        self.previous = base
        self.previousRevision = base?.revision
        self.imports = imports
        self.revision =
            revision
            ?? Digest.of(
                Data(
                    incoming.sorted { $0.key < $1.key }.map { id, file in
                        "\(id):\(file.path):\(file.digest)"
                    }.joined(separator: "\n").utf8))
    }

    func merge(into copy: inout WorkingCopy, online: Set<String>, choices: [String: Resolution]) throws {
        // The plan owns its security scope through the journaled copy below.
        for (path, file) in stagedStreams {
            guard try Stamp.inspect(file.url) == file.stamp else {
                throw ContentError(path, "预览后导入原件发生变化，请重新检查。")
            }
        }
        var chosen = local.mapValues { Placement(file: $0, remote: false) }
        var alternate = Files()
        var alternateStreams = [String: DiskFile]()
        func retain(_ path: String) {
            alternate[path] = staged[path]
            alternateStreams[path] = stagedStreams[path]
        }
        let decisions = conflicts
        for item in decisions {
            guard let resolution = choices[item.id] else { throw ContentError(item.label, "请选择要使用的版本") }
            if let path = item.newPath { retain(path) }
            guard item.id.hasPrefix("folder:"), item.oldPath == nil || item.newPath == nil else { continue }
            let prefix = (item.label as NSString).deletingLastPathComponent + "/"
            let branch = item.oldPath == nil ? incoming : local
            for (id, file) in branch where file.path.hasPrefix(prefix) {
                if let child = choices[id], child != resolution {
                    throw ContentError(prefix, "不能将已删除目录和子项分开处理，请统一选择版本。")
                }
                if item.oldPath == nil {
                    if resolution == .incoming && local[id] == nil {
                        chosen[id] = Placement(file: file, remote: true)
                    }
                    if resolution == .local { retain(file.path) }
                } else if resolution == .incoming && incoming[id] == nil {
                    chosen[id] = nil
                }
            }
        }
        let protected = decisions.filter {
            $0.id.hasPrefix("folder:") && ($0.oldPath == nil || $0.newPath == nil) && choices[$0.id] == .local
        }.map { ($0.label as NSString).deletingLastPathComponent + "/" }
        for change in items {
            if change.kind == .conflict && choices[change.id] == .local { continue }
            if protected.contains(where: { change.label.hasPrefix($0) }) { continue }
            chosen[change.id] = incoming[change.id].map { Placement(file: $0, remote: true) }
        }
        let affected = local.compactMap { id, version in
            online.contains(version.path) && chosen[id]?.remote != false ? version.path : nil
        }
        if !affected.isEmpty { throw SyncIssue.waitingForDownload(affected.sorted()) }
        (copy.files, copy.streams, copy.times) = try project(
            chosen, files: copy.files, streams: copy.streams, online: online)
        if source.hasPrefix("github://") {
            for (id, origin) in chosen where origin.remote && origin.file.digest != local[id]?.digest {
                if id.hasPrefix("module:") || id.hasPrefix("asset:") {
                    copy.incomingWithoutTimes.insert(id)
                }
            }
        }
        copy.alternate = alternate
        copy.alternateStreams = alternateStreams
    }

    private struct Placement {
        let file: FileVersion
        let remote: Bool
    }

    /// Reconstruct child destinations through parent UUIDs, never through a stale
    /// folder name. A local rename and an incoming content edit can thus coexist.
    private func project(
        _ chosen: [String: Placement], files: Files, streams: [String: DiskFile], online: Set<String>
    ) throws -> (Files, [String: DiskFile], FileMoments) {
        func folders(_ versions: [String: FileVersion]) -> [String: String] {
            var result = [String: String]()
            for (id, file) in versions where id.hasPrefix("folder:") {
                result[(file.path as NSString).deletingLastPathComponent] = id
            }
            return result
        }
        let here = folders(local)
        let there = folders(incoming)
        var paths = [String: String]()
        var result = Files()
        var originals = [String: DiskFile]()
        var destinations = Set<String>()
        var times = FileMoments()
        // Depth is bounded by the validated three-level hierarchy.
        for depth in 1...4 {
            for (id, item) in chosen {
                let folder = id.hasPrefix("folder:")
                let path = item.file.path
                let parts = path.components(separatedBy: "/")
                if (folder ? parts.count - 1 : 4) != depth { continue }
                let parent = parts.prefix(depth - 1).joined(separator: "/")
                let prefix: String
                if parent.isEmpty {
                    prefix = ""
                } else {
                    guard let parentID = (item.remote ? there : here)[parent], let resolved = paths[parentID] else {
                        throw ContentError(path, "所选版本缺少父目录。请恢复原课次或核对目录冲突。")
                    }
                    prefix = resolved + "/"
                }
                let destination = prefix + parts.dropFirst(depth - 1).joined(separator: "/")
                guard destinations.insert(destination).inserted else {
                    throw ContentError(destination, "目标文件已占用，请核对目录冲突")
                }
                if let bytes = (item.remote ? staged : files)[path] {
                    result[destination] = bytes
                } else if let file = (item.remote ? stagedStreams : streams)[path] {
                    originals[destination] = file
                } else if item.remote || !online.contains(path) {
                    throw ContentError(destination, "更新缺少必要原件，请重新检查。")
                }
                if item.remote, local[id]?.digest != item.file.digest {
                    times["content/" + destination] = stagedTimes[path]
                }
                if folder { paths[id] = (destination as NSString).deletingLastPathComponent }
            }
        }
        guard destinations.count == chosen.count else { throw ContentError("", "更新内容不完整，已停止写入") }
        return (result, originals, times)
    }
}
