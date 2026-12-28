import Foundation
import StudyCore

extension UUID {
    var vaultString: String { uuidString.lowercased() }
}

extension VaultEntity {
    var directory: String { (path as NSString).deletingLastPathComponent }
    var role: String {
        switch kind {
        case "course": return "folder-1"
        case "unit": return "folder-2"
        case "lesson": return "folder-3"
        default: return kind
        }
    }

    var subject: VaultSubject { .init(kind: kind, id: id) }
}

extension VaultIndex {
    mutating func register(_ entity: VaultEntity, limit: Int) throws {
        guard entities.count < limit else { throw CloudTransportError.capacity }
        guard entities[entity.id] == nil, entity.id != manifest.vaultId else {
            throw ContentError(entity.path, "资料库中出现重复的 UUID。请核对原件和副本的身份。")
        }
        entities[entity.id] = entity
        subjectPaths[entity.subject] = entity.path
    }

    /// Include the complete candidate even if its document digest was cached.
    mutating func accountParsed(_ bytes: Int64, budget: VaultBudget) throws {
        guard bytes >= 0, parsedBytes <= budget.maxParsedBytes, bytes <= budget.maxParsedBytes - parsedBytes
        else { throw CloudTransportError.capacity }
        parsedBytes += bytes
    }

    /// Git sizes and original LFS sizes have independent budgets.
    mutating func accountLFS(_ bytes: Int64, budget: VaultBudget) throws {
        guard bytes > 0, bytes <= budget.maxLFSObjectBytes, lfsBytes <= budget.maxLFSBytes,
            bytes <= budget.maxLFSBytes - lfsBytes
        else { throw CloudTransportError.capacity }
        lfsBytes += bytes
    }

    func requireCompatible(_ other: VaultIndex) throws {
        guard manifest.vaultId == other.manifest.vaultId,
            manifest.roots.map({ Data($0.utf8) }) == other.manifest.roots.map({ Data($0.utf8) }),
            manifest.personalStatePolicy == other.manifest.personalStatePolicy,
            manifest.assetMode == other.manifest.assetMode
        else { throw ContentError(VaultManifest.path, "资料库身份、格式或同步范围已变更。请重新预览连接。") }
        for (id, node) in entities {
            if let old = other.entities[id], old.kind != node.kind {
                throw ContentError(node.path, "同一 UUID 不能在不同层级之间复用。")
            }
        }
    }
}

/// A normalized component may only have one spelling, and may never be both a
/// file and a directory. Validate the full tree, not just this commit's diff.
private struct VaultPathTable {
    var table = [String: (name: String, file: Bool)]()

    mutating func insert(_ path: String) throws {
        try ContentPath.validate(path)
        let parts = path.components(separatedBy: "/")
        var prefix = ""
        for (i, part) in parts.enumerated() {
            prefix += (i == 0 ? "" : "/") + part
            let key = ContentPath.key(prefix)
            let file = i + 1 == parts.count
            if let other = table[key] {
                guard !file, !other.file, other.name.utf8.elementsEqual(prefix.utf8) else {
                    throw ContentError(path, "文件、目录或名称经规范化后冲突。")
                }
            } else {
                table[key] = (prefix, file)
            }
        }
    }
}

extension VaultFormat {
    /// Validates one fixed logical tree. Ordinary Git file contents are checked
    /// by the asset provider on hydration. No absent original becomes a delete.
    public func validate(_ snapshot: VaultSnapshot) throws -> VaultIndex {
        try inspect(snapshot, enforcingLifecycle: true)
    }

    /// Build local operation records after edits, before asking the stricter
    /// validator to require those records. Both paths still validate all files.
    func inspect(_ snapshot: VaultSnapshot, enforcingLifecycle: Bool) throws -> VaultIndex {
        var index = try inventory(snapshot)
        try inspectOperations(snapshot, index: &index)
        try inspectPersonal(snapshot, index: &index, enforcingLifecycle: enforcingLifecycle)
        try inspectMoments(snapshot, index: &index)
        try inspectInbox(snapshot, index: &index, enforcingLifecycle: enforcingLifecycle)
        try index.verifyIdentityDomains()
        if enforcingLifecycle {
            for restore in index.restores.values
            where index.openDeletes[restore.subject] == nil
                && index.subjectPaths[restore.subject] == nil
            {
                throw ContentError(restore.path(in: index.manifest), "恢复操作缺少相应内容，且没有后续删除。")
            }
            for (key, path) in index.subjectPaths where index.openDeletes[key] != nil {
                throw ContentError(path, "这份内容仍有未解除的删除记录。请先处理冲突或创建明确的恢复操作。")
            }
        }
        guard index.subjectPaths.count + index.operationPaths.count + index.intakePaths.count <= budget.maxEntities,
            index.referenceCount <= budget.maxReferences
        else { throw CloudTransportError.capacity }
        return index
    }

    /// Parse content one file at a time. The index stores references and IDs,
    /// never Markdown bodies or attachment Data. Parent lookup is by path only
    /// until the file's actual UUID has been decoded.
    func inventory(_ snapshot: VaultSnapshot) throws -> VaultIndex {
        let manifest = try snapshot.manifest(using: objects)
        var index = VaultIndex(manifest: manifest)
        var paths = VaultPathTable()
        var folders = [[String]](repeating: [], count: 3)
        var docs = [String]()
        var registries = [String]()
        var remaining = Set<String>()
        let prefix = manifest.contentRoot + "/"
        let sync = manifest.syncRoot + "/"
        let roots = manifest.roots.map(ContentPath.key)
        for (path, blob) in snapshot.files {
            try Task.checkCancellation()
            guard manifest.manages(path) else {
                let key = ContentPath.key(path)
                guard key != ContentPath.key(VaultManifest.path), key != ".gitattributes",
                    !roots.contains(where: { key == $0 || key.hasPrefix($0 + "/") || $0.hasPrefix(key + "/") })
                else { throw ContentError(path, "非受管文件与资料库目录重名。") }
                continue
            }
            guard VaultWire.gitOID(blob.oid), blob.oid.utf8.contains(where: { $0 != 48 }), blob.size >= 0 else {
                throw CloudTransportError.invalidObject
            }
            guard index.fileCount < budget.maxFiles, index.gitBytes <= budget.maxGitBytes,
                blob.size <= budget.maxBlobBytes, blob.size <= budget.maxGitBytes - index.gitBytes
            else { throw CloudTransportError.capacity }
            index.fileCount += 1
            index.gitBytes += blob.size
            if path == ".gitattributes" || path == VaultManifest.path {
                try index.accountParsed(blob.size, budget: budget)
                guard blob.size <= budget.maxTextBytes else { throw CloudTransportError.capacity }
                continue
            }
            try paths.insert(path)
            if path.hasPrefix(manifest.inboxRoot + "/") { continue }
            guard blob.size > 0 else { throw ContentError(path, "文件为空或没有写完，已停止同步。") }
            if !path.hasPrefix(prefix) { try index.accountParsed(blob.size, budget: budget) }
            if path.hasPrefix(prefix) {
                let components = path.dropFirst(prefix.count).components(separatedBy: "/")
                guard !components.contains(where: ContentPath.ignored) else {
                    throw ContentError(path, "源码、临时文件与隐藏项不得写入课程。")
                }
                if (2...4).contains(components.count), components.last == ContentPath.metadata {
                    try index.accountParsed(blob.size, budget: budget)
                    folders[components.count - 2].append(path)
                } else if components.count == 4, path.lowercased().hasSuffix(".md") {
                    try index.accountParsed(blob.size, budget: budget)
                    docs.append(path)
                } else if components.count >= 5, components[3] == "附件" {
                    remaining.insert(path)
                } else {
                    throw ContentError(path, "课程层级或文件格式不符合 content v1。")
                }
            } else if path.hasPrefix(sync) {
                if path.hasPrefix(sync + "assets/") {
                    registries.append(path)
                } else if !["tombstones", "restores", "intake", "file-times"].contains(where: {
                    path.hasPrefix(sync + $0 + "/")
                }) {
                    throw ContentError(path, "未知同步记录，已停止改写。")
                }
            }
        }

        var directoryIDs = [String: UUID]()
        for (level, names) in folders.enumerated() {
            for path in names {
                guard let blob = snapshot.files[path] else { throw CloudTransportError.incompleteTree }
                let data = try objects.readChecked(blob, limit: budget.maxTextBytes)
                try VaultWire.checkedJSON(data)
                let header = try Header.read(data, at: path)
                let directory = (path as NSString).deletingLastPathComponent
                let ancestor = (directory as NSString).deletingLastPathComponent
                let parentID = directoryIDs[ancestor]
                guard header.version == 1, level == 0 || parentID != nil else {
                    throw ContentError(path, "目录元数据版本不受支持，或缺少上级目录的 review.json。")
                }
                directoryIDs[directory] = header.id
                try index.register(
                    .init(
                        id: header.id, kind: ["course", "unit", "lesson"][level], parentId: parentID,
                        path: path, blob: blob), limit: budget.maxEntities)
            }
        }
        for path in registries {
            guard let blob = snapshot.files[path] else { throw CloudTransportError.incompleteTree }
            let registry = try VaultRegistry.decode(objects.readChecked(blob, limit: budget.maxTextBytes))
            let id = registry.lessonId
            guard let lesson = index.entities[id], lesson.kind == "lesson",
                manifest.registryPath(id).lowercased() == path.lowercased(),
                index.registries[id] == nil
            else { throw ContentError(path, "附件表与所在课次不符或重复。") }
            index.registries[id] = registry
            index.registryPaths[id] = path
            for attachment in registry.attachments {
                let location = lesson.directory + "/" + attachment.relativePath
                guard let key = snapshot.files.index(forKey: location),
                    snapshot.files[key].key.utf8.elementsEqual(location.utf8),
                    remaining.remove(location) != nil, attachment.byteLength > 0
                else { throw ContentError(location, "附件登记与课程目录中的原件不一致。") }
                let ref = snapshot.files[key].value
                if let oid = attachment.storage.lfsOid {
                    guard manifest.assetMode == "git-lfs-hybrid", ref.size < 1024 else {
                        throw CloudTransportError.invalidPointer
                    }
                    let pointer = try LFSPointer(data: objects.readChecked(ref, limit: 1023))
                    guard pointer.oid == oid, pointer.size == attachment.byteLength else {
                        throw CloudTransportError.invalidPointer
                    }
                    try index.accountLFS(pointer.size, budget: budget)
                    try index.accountParsed(ref.size, budget: budget)
                } else {
                    guard ref.size == attachment.byteLength,
                        attachment.storage.gitBlobOid == nil || attachment.storage.gitBlobOid == ref.oid
                    else { throw ContentError(location, "普通 Git 附件的版本或原件长度不匹配。") }
                    // A potential pointer already fetched by the Git reader
                    // must not be accepted as an ordinary text attachment.
                    if ref.size < 1024, let disk = objects as? DiskVaultObjects, try disk.has(ref, verify: false) {
                        let bytes = try objects.readChecked(ref, limit: 1023)
                        guard !bytes.starts(with: "version https://git-lfs.github.com/spec/".utf8) else {
                            throw CloudTransportError.invalidPointer
                        }
                        guard Digest.of(bytes) == attachment.contentHash.hex else {
                            throw CloudTransportError.invalidObject
                        }
                    }
                }
                try index.register(
                    .init(id: attachment.id, kind: "attachment", parentId: id, path: location, blob: ref),
                    limit: budget.maxEntities)
                index.attachments[attachment.id] = attachment
                index.assetIDs[location] = attachment.id
            }
        }
        guard remaining.isEmpty else {
            throw ContentError(remaining.first ?? manifest.contentRoot, "缺少对应的附件登记。请核对原件身份。")
        }

        for path in docs {
            guard let lesson = directoryIDs[(path as NSString).deletingLastPathComponent],
                let blob = snapshot.files[path]
            else { throw ContentError(path, "文档缺少课次目录。") }
            let module = try documentFacts(blob, path: path)
            try index.register(
                .init(id: module.id, kind: "module", parentId: lesson, path: path, blob: blob),
                limit: budget.maxEntities)
            for id in module.blockIDs {
                try index.register(
                    .init(id: id, kind: "block", parentId: module.id, path: path, blob: blob),
                    limit: budget.maxEntities)
            }
            for target in module.references {
                guard let key = snapshot.files.index(forKey: target),
                    snapshot.files[key].key.utf8.elementsEqual(target.utf8)
                else { throw ContentError(path, "正文引用了未登记的同课次附件。") }
                index.references[module.id, default: []].insert(target)
                index.referenceCount += 1
                guard index.referenceCount <= budget.maxReferences else { throw CloudTransportError.capacity }
            }
        }
        if let attributes = snapshot.files[".gitattributes"] {
            // Reject malformed/edited app blocks even when no LFS file is new.
            _ = try LFSAttributes.merging(objects.readChecked(attributes, limit: budget.maxTextBytes), paths: [])
        }
        return index
    }

    func readDocument(_ blob: VaultBlob, path: String) throws -> StudyModule {
        let data = try objects.readChecked(blob, limit: budget.maxTextBytes)
        guard let source = String(data: data, encoding: .utf8) else { throw ContentError(path, "需要 UTF-8 文本。") }
        let module = try Markdown.parse(source, at: path)
        guard module.header.version == 1 else { throw ContentError(path, "未识别的课程版本。请先迁移或升级。") }
        try VaultMarkup.verifyMarkers(in: module)
        return module
    }

    /// Keep external rules byte-for-byte. Only maintain ReviewPlan's checked
    /// block. An originally present empty user file remains present.
    public func updatingAttributes(_ snapshot: VaultSnapshot) throws -> VaultSnapshot {
        try updatingAttributes(snapshot, index: inventory(snapshot))
    }

    func updatingAttributes(_ snapshot: VaultSnapshot, index: VaultIndex) throws -> VaultSnapshot {
        var result = snapshot
        let paths = index.attachments.compactMap { id, asset in
            asset.storage.kind == "lfs" ? index.entities[id]?.path : nil
        }
        let key = ".gitattributes"
        let old = try snapshot.files[key].map { try objects.readChecked($0, limit: budget.maxTextBytes) }
        let next = try LFSAttributes.merging(old, paths: paths)
        if next != old, !(old == nil && next.isEmpty) {
            result.files[key] = next.isEmpty ? nil : try objects.store(next)
        }
        return result
    }
}

private extension VaultIndex {
    /// A deleted content identity is still reserved. Operation, intake,
    /// promotion and board-copy IDs must not become aliases for each other,
    /// the vault, or an existing or tombstoned entity. State record owners
    /// intentionally refer to the original content UUID.
    func verifyIdentityDomains() throws {
        guard !operationPaths.isEmpty || !intakePaths.isEmpty || !boardIdentities.isEmpty else { return }
        var reserved = Set(entities.keys)
        var events = Set(eventBlobs.keys)
        for tombstone in tombstones.values {
            if tombstone.entityKind == "review-event" {
                events.insert(tombstone.entityId)
            } else {
                reserved.insert(tombstone.entityId)
            }
        }
        guard reserved.isDisjoint(with: events) else {
            throw ContentError("复习事件", "历史资料编号已用于其他类型，不能另作复习事件。")
        }
        reserved.formUnion(events)
        let operations = [
            Set(operationPaths.keys), Set(intakePaths.keys),
            Set(receipts.values.compactMap(\.promotionId)), boardIdentities, Set([manifest.vaultId]),
        ]
        for group in operations {
            guard reserved.isDisjoint(with: group) else {
                throw ContentError("资料库", "操作、收件箱或白板编号与已有身份重复，已停止合并。")
            }
            reserved.formUnion(group)
        }
    }
}
