import Foundation
import StudyCore

extension VaultFormat {
    /// Keep-both makes an independent subtree with new identities. Its original
    /// relative attachment links remain valid because descendants stay together.
    /// No unrelated lesson, device preference, or review event is duplicated.
    func duplicateConflict(
        _ group: VaultGroup, from side: VaultSide, into result: inout VaultSnapshot, personalScope: PersonalScope
    ) throws {
        let manifest = side.index.manifest
        let roots = group.ids.compactMap { id -> VaultEntity? in
            guard let item = side.index.entities[id], item.kind != "block",
                item.parentId.map({ !group.ids.contains($0) }) ?? true
            else { return nil }
            return item
        }.sorted { $0.path < $1.path }
        guard !roots.isEmpty else {
            throw ContentError("冲突", "没有可独立复制的课程内容。请核对原件后选取要保留的版本。")
        }
        var names = VaultNames(result)
        var locations = [UUID: String](), replacements = [UUID: UUID]()
        for id in group.ids where side.index.entities[id] != nil { replacements[id] = UUID() }
        for item in roots {
            let source = item.directory
            let parent = (source as NSString).deletingLastPathComponent
            guard item.kind == "course" || item.kind == "unit" || item.kind == "lesson" else {
                throw ContentError(item.path, "无法确定独立副本的所属课次。")
            }
            let oldName = (source as NSString).lastPathComponent
            let label = oldName.utf8.count < 220 ? oldName + " 另一版本" : "保留的版本"
            locations[item.id] = try names.next(parent + "/" + label, directory: true)
        }
        let nodes = group.ids.compactMap(side.node).sorted { $0.level < $1.level }
        for node in nodes {
            guard let target = replacements[node.id], let entity = side.index.entities[node.id] else {
                throw CloudTransportError.invalidObject
            }
            let directory: String
            if let root = locations[node.id] {
                directory = root
            } else if let parent = node.slot.parent, let enclosing = locations[parent] {
                directory = enclosing + "/" + node.slot.name
            } else {
                throw VaultWire.error("parentId")
            }
            locations[node.id] = directory
            switch node.kind {
            case "course", "unit", "lesson":
                var fields = try VaultWire.fields(objects.readChecked(node.blob, limit: budget.maxTextBytes))
                fields["id"] = .uuid(target)
                if roots.contains(where: { $0.id == node.id }) {
                    fields["title"] = .text((directory as NSString).lastPathComponent)
                }
                result.files[directory + "/review.json"] = try objects.store(VaultWire.encode(fields))
                if let current = side.index.registries[node.id] {
                    var registry = current
                    registry.lessonId = target
                    registry.attachments = try current.attachments.map { item in
                        guard let nextID = replacements[item.id] else { throw VaultWire.error("attachmentId") }
                        var next = item
                        next.attachmentId = nextID
                        return next
                    }
                    result.files[manifest.registryPath(target)] = try objects.store(registry.encoded())
                }
            case "module":
                let doc = try readDocument(node.blob, path: entity.path)
                guard !doc.header.isReadOnly else { throw ContentError(entity.path, "未知模块只能保留原始版本。") }
                result.files[directory] = try objects.store(VaultMarkup(doc).reidentified(replacements))
            case "attachment": result.files[directory] = node.blob
            default: throw VaultWire.error("entityKind")
            }
            if let path = side.index.fileTimePaths[node.id], let blob = side.snapshot.files[path] {
                var fields = try VaultWire.fields(objects.readChecked(blob, limit: budget.maxTextBytes))
                fields["entityId"] = .uuid(target)
                let newPath = manifest.syncRoot + "/file-times/" + target.vaultString + ".json"
                result.files[newPath] = try objects.store(VaultWire.encode(fields))
            }
        }
        for path in group.state {
            guard let blob = side.snapshot.files[path], let owner = side.index.stateOwners[path],
                let fresh = replacements[owner]
            else { continue }
            let category = String(path.dropFirst(manifest.stateRoot.count + 1).prefix(while: { $0 != "/" }))
            let record = try personalRecord(blob, category: category)
            let value: PortableValue
            switch record.value {
            case .positions, .review: continue
            case .entry:
                guard personalScope.progress else { continue }
                value = record.value
            case .time:
                guard personalScope.times else { continue }
                value = record.value
            case .board(let board, let alternatives):
                guard personalScope.boards else { continue }
                var map = replacements
                for item in [board] + alternatives.map(\.board) {
                    for id in item.notes where map[id] == nil { map[id] = UUID() }
                }
                let copies = try alternatives.map { item in
                    VaultBoardVersion(id: UUID(), saved: item.saved, board: try item.board.remapping(map))
                }
                value = .board(try board.remapping(map), copies)
            }
            let copy = PortableRecord(id: fresh, role: record.role, value: value)
            result.files[copy.path(in: manifest)] = try objects.store(copy.encoded())
        }
    }
}
