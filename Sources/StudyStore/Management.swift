import Foundation
import StudyCore

public enum CreateItem: Sendable {
    case course, unit(course: UUID), lesson(unit: UUID), module(lesson: UUID, kind: String), block(module: UUID)
}

extension Library {
    private static func name(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        try ContentPath.validate(trimmed)
        guard !trimmed.contains("/"), !ContentPath.ignored(trimmed), trimmed.utf8.count < 200 else {
            throw ContentError(value, "请使用较短且不含路径分隔符的名称")
        }
        return trimmed
    }

    static func nextDirectory(_ desired: String, in files: Files) -> String {
        var result = desired
        var number = 1
        while files.keys.contains(where: { ContentPath.key($0).hasPrefix(ContentPath.key(result) + "/") }) {
            number += 1
            result = desired + " \(number)"
        }
        return result
    }

    @discardableResult
    public func create(_ item: CreateItem, title: String, id: UUID = UUID()) throws -> Snapshot {
        let name = try Self.name(title)
        return try mutate("新建「\(name)」") { current, copy in
            let catalog = current.catalog
            func insertFolder(_ parent: String) throws {
                let path = Self.nextDirectory(parent + name, in: copy.files)
                copy.files[path + "/review.json"] = try Header(id: id, title: (path as NSString).lastPathComponent)
                    .encoded()
            }
            let missing = ContentError(name, "目标已移除，请重新选择")
            switch item {
            case .course: try insertFolder("")
            case .unit(let course):
                guard let target = catalog.courses.first(where: { $0.id == course }) else { throw missing }
                try insertFolder(target.path + "/")
            case .lesson(let unit):
                guard let target = catalog.units.first(where: { $0.id == unit }) else { throw missing }
                let path = Self.nextDirectory(target.path + "/" + name, in: copy.files)
                copy.files[path + "/review.json"] = try Header(id: id, title: (path as NSString).lastPathComponent)
                    .encoded()
                let module = try Markdown.make(header: Header(title: "笔记"), blocks: [(UUID(), "")])
                copy.files[path + "/笔记.md"] = Data(module.utf8)
            case .module(let lesson, let kind):
                guard let item = catalog.lessons.first(where: { $0.id == lesson }) else { throw missing }
                let path = item.path + "/" + name + ".md"
                guard !ContentPath.ignored(name + ".md"), copy.files[path] == nil else {
                    throw ContentError(path, "名称已占用")
                }
                let module = try Markdown.make(
                    header: Header(id: id, title: name, kind: kind), blocks: [(UUID(), "")])
                copy.files[path] = Data(module.utf8)
            case .block(let module):
                guard let doc = catalog.lessons.flatMap(\.modules).first(where: { $0.id == module }),
                    !doc.header.isReadOnly
                else { throw missing }
                let marker = "\n\n<!-- block {\"id\":\"\(id.uuidString.lowercased())\"} -->\n"
                copy.files[doc.path] = Data((doc.source + marker + name + "\n").utf8)
            }
        }
    }

    static func relocate(_ from: String, to: String, files: inout Files) throws {
        guard from != to else { return }
        guard !to.hasPrefix(from + "/"), !files.keys.contains(where: { $0.hasPrefix(to + "/") }),
            ContentPath.key(from) != ContentPath.key(to)
        else {
            throw ContentError(to, "目标已存在或仅大小写不同，请换一个名称")
        }
        for (path, bytes) in files where path.hasPrefix(from + "/") {
            files[to + path.dropFirst(from.count)] = bytes
            files[path] = nil
        }
    }

    public func rename(_ ids: [UUID], to title: String) throws -> Snapshot {
        let base = try Self.name(title)
        return try mutate("重命名") { current, copy in
            for (index, id) in ids.enumerated() {
                guard let path = current.catalog.identities[id], let data = copy.files[path] else {
                    throw ContentError(base, "资料已移动或选择的层级重叠，请重新选择")
                }
                let name = ids.count > 1 ? "\(base) \(index + 1)" : base
                let parent = (path as NSString).deletingLastPathComponent
                if path.hasSuffix("/review.json") {
                    guard id != Catalog.inboxID, id != Catalog.unfiledID else {
                        throw ContentError(name, "待整理为内建目录")
                    }
                    let grandparent = (parent as NSString).deletingLastPathComponent
                    let target = grandparent.isEmpty ? name : grandparent + "/" + name
                    copy.files[path] = try MetadataEdit.setting(data, title: name)
                    try Self.relocate(parent, to: target, files: &copy.files)
                } else {
                    let target = parent + "/" + name + ".md"
                    guard let doc = current.catalog.lessons.flatMap(\.modules).first(where: { $0.id == id }),
                        !ContentPath.ignored(name + ".md"),
                        target == path
                            || (copy.files[target] == nil && ContentPath.key(path) != ContentPath.key(target))
                    else { throw ContentError(target, "名称冲突或模块缺失") }
                    copy.files[path] = nil
                    copy.files[target] = try MetadataEdit.update(doc, title: name)
                    copy.times["content/" + target] = tree.stamps[path]?.moment
                }
            }
        }
    }

    public func order(_ ids: [UUID]) throws -> Snapshot {
        try mutate("排列资料") { current, copy in
            guard Set(ids).count == ids.count else { throw ContentError("", "排序列表出现重复条目") }
            for (index, id) in ids.enumerated() {
                guard let path = current.catalog.identities[id], let data = copy.files[path] else {
                    throw ContentError("", "排序对象已移动")
                }
                if path.hasSuffix("/review.json") {
                    copy.files[path] = try MetadataEdit.setting(data, order: index)
                } else if let doc = current.catalog.lessons.flatMap(\.modules).first(where: { $0.id == id }) {
                    copy.files[path] = try MetadataEdit.update(doc, order: index)
                    copy.times["content/" + path] = tree.stamps[path]?.moment
                } else {
                    throw ContentError(path, "仅支持对课程、单元、课次或模块排序")
                }
            }
        }
    }

    public func move(_ ids: Set<UUID>, to unit: UUID) throws -> Snapshot {
        try mutate("移动课次") { current, copy in
            guard let folder = current.catalog.units.first(where: { $0.id == unit }) else {
                throw ContentError("", "单元已移除")
            }
            for id in ids {
                guard let lesson = current.catalog.lessons.first(where: { $0.id == id }) else {
                    throw ContentError("", "课次已移除")
                }
                guard lesson.unit.id != unit else { continue }
                let target = Self.nextDirectory(
                    folder.path + "/" + (lesson.path as NSString).lastPathComponent, in: copy.files)
                try Self.relocate(lesson.path, to: target, files: &copy.files)
            }
        }
    }

    public func duplicate(_ id: UUID) throws -> Snapshot {
        try mutate("复制课次") { current, copy in
            guard let lesson = current.catalog.lessons.first(where: { $0.id == id }) else {
                throw ContentError("", "找不到课次")
            }
            let title = try Self.name(lesson.title + " 副本")
            let folder = Self.nextDirectory(lesson.unit.path + "/" + title, in: copy.files)
            for (path, data) in copy.files where path.hasPrefix(lesson.path + "/") {
                let target = folder + path.dropFirst(lesson.path.count)
                if path == lesson.path + "/review.json" {
                    copy.files[target] = try MetadataEdit.setting(
                        data, title: (folder as NSString).lastPathComponent, id: UUID())
                } else if let doc = lesson.modules.first(where: { $0.path == path }) {
                    copy.files[target] = try MetadataEdit.update(doc, copy: true)
                } else {
                    copy.files[target] = data
                }
            }
        }
    }

    public func attach(_ urls: [URL], lesson id: UUID) throws -> Snapshot {
        let (attachments, times) = try LocalImport.collectWithTimes(urls)
        return try mutate("添加附件") { current, copy in
            guard let lesson = current.catalog.lessons.first(where: { $0.id == id }) else {
                throw ContentError("", "找不到课次")
            }
            var blocks = [(UUID, String)]()
            for (name, data) in attachments.sorted(by: { $0.key < $1.key }) {
                let path = lesson.path + "/附件/" + name
                guard copy.files[path] == nil else { throw ContentError(path, "已有同名附件，原件未覆盖") }
                try Catalog.validateAttachment(data, at: path)
                copy.files[path] = data
                copy.times["content/" + path] = times[name]
                let link = name.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(
                    of: ")", with: "%29")
                blocks.append((UUID(), "[查看原件](附件/" + link + ")"))
            }
            let names = attachments.keys.sorted()
            let title = names.count == 1 ? names[0] : "附件 · \(names.first ?? "") 等 \(names.count) 项"
            let header = Header(title: title, kind: "attachment")
            let source = try Markdown.make(header: header, blocks: blocks)
            let path = lesson.path + "/附件-\(header.id).md"
            copy.files[path] = Data(source.utf8)
            if names.count == 1 { copy.times["content/" + path] = times[names[0]] }
        }
    }
}
