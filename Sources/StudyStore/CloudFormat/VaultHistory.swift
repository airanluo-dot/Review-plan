import Foundation
import StudyCore

extension VaultIndex {
    func subtree(_ root: UUID) -> Set<UUID> {
        var children = [UUID: [UUID]]()
        for item in entities.values {
            if let parent = item.parentId { children[parent, default: []].append(item.id) }
        }
        var found = Set<UUID>(), stack = [root]
        while let id = stack.popLast() {
            if found.insert(id).inserted { stack.append(contentsOf: children[id] ?? []) }
        }
        return found
    }
}

extension VaultFormat {
    /// Build a forward change on top of the *current* tree. Never replace the
    /// branch, restore an old operation log, or discard unrelated new lessons.
    public func restore(
        snapshot: VaultSnapshot, historical: VaultSnapshot, entityID: UUID, baseCommit: String,
        includePersonal: Bool = false, privateCategory: String? = nil, personalScope: PersonalScope = .init()
    ) throws -> VaultSnapshot {
        let current = try validate(snapshot), past = try validate(historical)
        try current.requireCompatible(past)
        guard VaultWire.gitOID(baseCommit) else { throw CloudTransportError.historyUnknown }
        var result = snapshot
        let manifest = current.manifest
        func allows(_ category: String) -> Bool {
            guard manifest.personalStatePolicy == "private-repository-only" else { return false }
            switch category {
            case "entries": return personalScope.progress
            case "boards": return personalScope.boards
            case "time-overrides": return personalScope.times
            default: return false
            }
        }
        if let category = privateCategory {
            guard allows(category) else { throw CloudTransportError.forbidden }
            let key = manifest.stateRoot + "/" + category + "/" + entityID.vaultString + ".json"
            guard let version = historical.files[key] else { throw ContentError(key, "这个版本没有相应私人记录。") }
            result.files[key] = version
        } else {
            guard let target = past.entities[entityID] else { throw ContentError("历史", "指定版本中没有这项资料。") }
            let selected = try restoringContent(
                target, current: current, past: past, historical: historical, into: &result)
            if includePersonal {
                for (path, owner) in past.stateOwners where selected.contains(owner) {
                    // Resume positions stay per-device. Audit events remain
                    // append-only and are not replayed by a history selection.
                    guard let scope = past.stateSubjects[path]?.scope,
                        allows(scope)
                    else { continue }
                    result.files[path] = historical.files[path]
                }
            }
        }
        result = try reconcileOperations(base: snapshot, local: result, baseCommit: baseCommit, allowRestore: true)
        result = try updatingAttributes(result)
        _ = try validate(result)
        return result
    }

    private func restoringContent(
        _ target: VaultEntity, current: VaultIndex, past: VaultIndex, historical: VaultSnapshot,
        into result: inout VaultSnapshot
    ) throws -> Set<UUID> {
        let manifest = current.manifest
        var selected = past.subtree(target.id)
        var directories = [UUID: String]()
        let folder = ["course", "unit", "lesson"].contains(target.kind)
        let collision = ContentError(target.path, "原位置已有其他资料，或该内容已移至另一课次。请先确认移动和命名。")

        func folderPath(_ id: UUID) throws -> String {
            if let known = directories[id] { return known }
            if let active = current.entities[id] {
                directories[id] = active.directory
                return active.directory
            }
            guard let source = past.entities[id], ["course", "unit", "lesson"].contains(source.kind) else {
                throw VaultWire.error("parentId")
            }
            let parent = try source.parentId.map(folderPath) ?? manifest.contentRoot
            let location = parent + "/" + (source.directory as NSString).lastPathComponent
            let path = location + "/review.json"
            guard result.files[path] == nil else { throw collision }
            result.files[path] = source.blob
            directories[id] = location
            return location
        }

        func replaceMoment(_ id: UUID) {
            if let prior = current.fileTimePaths[id] { result.files[prior] = nil }
            if let path = past.fileTimePaths[id] { result.files[path] = historical.files[path] }
        }

        if folder {
            let oldRoot = target.directory
            let newRoot = try folderPath(target.id)
            let descendants = current.subtree(target.id)
            for id in selected where current.entities[id] != nil && !descendants.contains(id) { throw collision }
            for id in descendants {
                if let item = current.entities[id] { result.files[item.path] = nil }
                if let registry = current.registryPaths[id] { result.files[registry] = nil }
                if let time = current.fileTimePaths[id] { result.files[time] = nil }
            }
            for id in selected {
                guard let item = past.entities[id], item.kind != "block" else { continue }
                let path = newRoot + String(item.path.dropFirst(oldRoot.count))
                guard result.files[path] == nil || (item.id == target.id && result.files[path] == item.blob) else {
                    throw collision
                }
                result.files[path] = item.blob
                if let registry = past.registryPaths[id] { result.files[registry] = historical.files[registry] }
                replaceMoment(id)
            }
            return selected
        }

        func installAsset(_ assetID: UUID, in lesson: UUID, preservingCurrent: Bool) throws -> String {
            guard var asset = past.attachments[assetID], let source = past.entities[assetID] else {
                throw VaultWire.error("attachmentId")
            }
            let directory = try folderPath(lesson)
            if let active = current.entities[assetID] {
                guard active.parentId == lesson, let currentAsset = current.attachments[assetID] else {
                    throw collision
                }
                if preservingCurrent { return currentAsset.relativePath }
                asset.relativePath = currentAsset.relativePath
            }
            let path = directory + "/" + asset.relativePath
            if result.files[path] != nil && current.entities[assetID]?.path != path { throw collision }
            result.files[path] = source.blob
            let key = current.registryPaths[lesson] ?? manifest.registryPath(lesson)
            var registry =
                try result.files[key].map {
                    try VaultRegistry.decode(objects.readChecked($0, limit: budget.maxTextBytes))
                } ?? VaultRegistry(lessonId: lesson, attachments: [])
            registry.attachments.removeAll(where: { $0.id == assetID })
            registry.attachments.append(asset)
            result.files[key] = try objects.store(registry.encoded())
            replaceMoment(assetID)
            selected.insert(assetID)
            return asset.relativePath
        }

        if target.kind == "attachment" {
            guard let lesson = target.parentId else { throw VaultWire.error("lesson") }
            _ = try installAsset(target.id, in: lesson, preservingCurrent: false)
            return selected
        }

        let document: VaultEntity
        if target.kind == "module" {
            document = target
        } else if target.kind == "block", let parent = target.parentId, let owner = past.entities[parent] {
            document = owner
            if let live = current.entities[target.id], live.parentId != document.id { throw collision }
        } else {
            throw VaultWire.error("entityKind")
        }
        guard let oldLesson = document.parentId else { throw VaultWire.error("lesson") }
        let lesson = current.entities[document.id]?.parentId ?? oldLesson
        let directory = try folderPath(lesson)
        let filename = (document.path as NSString).lastPathComponent
        let path = current.entities[document.id]?.path ?? (directory + "/" + filename)
        if result.files[path] != nil && current.entities[document.id] == nil { throw collision }
        let original = try readDocument(document.blob, path: document.path)
        let assets = Dictionary(
            uniqueKeysWithValues: (past.registries[oldLesson]?.attachments ?? []).map { ($0.relativePath, $0.id) })
        var historicalSource = original.source
        let wholeDocument = target.kind == "module" || current.entities[document.id] == nil
        let needed =
            wholeDocument
            ? original.referencedOriginals
            : Set(
                original.blocks.filter { $0.id == target.id }.flatMap(\.attachments)
                    .map { String($0.dropFirst(document.directory.count + 1)) })
        var links = [String: String]()
        for name in needed {
            guard let id = assets[name] else { throw VaultWire.error("attachmentId") }
            links[name] = try installAsset(id, in: lesson, preservingCurrent: true)
        }
        if links.contains(where: { !$0.key.utf8.elementsEqual($0.value.utf8) }) {
            guard !original.header.isReadOnly else { throw collision }
            historicalSource = String(decoding: try original.rebindingOriginals(links), as: UTF8.self)
        }
        if target.kind == "block", let live = current.entities[document.id] {
            let old = try VaultMarkup(Markdown.parse(historicalSource, at: path))
            let active = try VaultMarkup(readDocument(live.blob, path: path))
            guard !active.readOnly, !old.readOnly, let part = old.chunks[target.id] else { throw collision }
            var order = active.order
            if !order.contains(target.id) {
                let earlier = old.order.prefix(while: { $0 != target.id })
                let predecessor = earlier.last(where: { active.chunks[$0] != nil })
                let offset = predecessor.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                order.insert(target.id, at: offset)
            }
            var bytes = active.header
            for id in order {
                if bytes.last != 10 && bytes.last != 13 { bytes.append(10) }
                guard let chunk = id == target.id ? part : active.chunks[id] else { throw VaultWire.error("block") }
                bytes.append(chunk)
            }
            result.files[path] = try objects.store(bytes)
        } else {
            result.files[path] = try objects.store(Data(historicalSource.utf8))
            replaceMoment(document.id)
            selected.formUnion(past.subtree(document.id))
        }
        return selected
    }
}
