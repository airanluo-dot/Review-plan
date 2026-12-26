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

public struct UpdatePlan: Sendable, Identifiable {
    public let id = UUID()
    public let source: String
    public let revision: String
    public let previousRevision: String?
    public let items: [UpdateItem]
    public var conflicts: [UpdateItem] { items.filter { $0.kind == .conflict } }
    public var isCurrent: Bool { items.isEmpty && previousRevision == revision }
    let local: [String: FileVersion]
    let previous: Baseline?
    let incoming: [String: FileVersion]
    let staged: Files
    let root: URL
    let imports: [String: [UUID]]

    static func versions(_ catalog: Catalog, _ files: Files) -> [String: FileVersion] {
        catalog.filesByIdentity.mapValues { path in FileVersion(path: path, digest: Digest.of(files[path]!)) }
    }

    init(root: URL, current: Snapshot, files: Files, staged: Files, source: String?,
         revision: String?, imports: [String: [UUID]] = [:]) throws {
        let catalog = try Catalog(files: staged)
        guard !catalog.readOnly else { throw ContentError("", "资料版本过新，无法安全导入。请升级后重试。") }
        let ids = catalog.courses.map(\.id.uuidString).sorted().joined(separator: ",")
        let key = source ?? "package:" + ids
        let base = current.personal.sources[key]
        let local = Self.versions(current.catalog, files)
        let incoming = Self.versions(catalog, staged)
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
            if here != old { kind = .conflict }
            else if here == nil { kind = .addition }
            else if there == nil { kind = .deletion }
            else if here?.path != there?.path { kind = .move }
            else { kind = .change }
            func preview(_ file: FileVersion?, in tree: Files) -> String? {
                guard kind == .conflict, let path = file?.path, let data = tree[path],
                      ["md","txt","json"].contains((path as NSString).pathExtension.lowercased()) else { return nil }
                return String(decoding: data.prefix(32_768), as: UTF8.self)
            }
            changes.append(UpdateItem(id: id, kind: kind, oldPath: here?.path, newPath: there?.path,
                                      localText: preview(here, in: files), incomingText: preview(there, in: staged)))
        }

        self.items = changes.sorted { $0.label < $1.label }
        self.local = local
        self.incoming = incoming
        self.root = root
        self.source = key
        self.staged = staged
        self.previous = base
        self.previousRevision = base?.revision
        self.imports = imports
        self.revision = revision ?? Digest.of(Data(incoming.keys.sorted().map {
            "\($0):\(incoming[$0]!.path):\(incoming[$0]!.digest)"
        }.joined(separator: "\n").utf8))
    }

    func merge(into files: Files, choices: [String: Resolution]) throws -> (Files, Files) {
        var next = files
        var alternate = Files()
        for change in items {
            if change.kind == .conflict {
                guard let resolution = choices[change.id] else { throw ContentError(change.label, "请选择要使用的版本") }
                if let path = change.newPath { alternate[path] = staged[path] }
                if resolution == .local { continue }
            }
            if let path = change.oldPath { next[path] = nil }
            if let path = change.newPath {
                guard next[path] == nil else { throw ContentError(path, "目标已存在。请先核对文件身份。") }
                next[path] = staged[path]
            }
        }
        // If a parent moved, carry locally added/edited descendants along with its UUID.
        let moves = items.compactMap { change -> (String,String)? in
            guard change.id.hasPrefix("folder:"), let old = change.oldPath, let new = change.newPath,
                  old != new, choices[change.id] != .local else { return nil }
            return ((old as NSString).deletingLastPathComponent + "/", (new as NSString).deletingLastPathComponent + "/")
        }.sorted { $0.0.count > $1.0.count }
        for (old, new) in moves {
            for (path, data) in next where path.hasPrefix(old) && files[path] != nil {
                let destination = new + path.dropFirst(old.count)
                guard next[destination] == nil else { throw ContentError(destination, "移动会覆盖已有资料") }
                next[path] = nil
                next[destination] = data
            }
        }
        return (next, alternate)
    }
}
