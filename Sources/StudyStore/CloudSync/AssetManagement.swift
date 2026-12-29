import Foundation
import StudyCore

extension CloudAsset {
    /// Allocate only when there is no identity yet. In particular, changing
    /// a threshold or editing a file across it cannot silently convert it.
    static func localVersion(
        lesson: UUID, path: String, data: Data?, stream: DiskFile?, options: SyncOptions,
        moment: FileMoment?, prior: CloudAsset? = nil
    ) throws -> CloudAsset {
        let parts = path.split(separator: "/")
        guard parts.count >= 5, parts[3] == "附件", (stream == nil) != (data == nil),
            prior == nil || prior?.lessonID == lesson
        else { throw CloudTransportError.invalidObject }
        let size = stream?.size ?? Int64(data?.count ?? 0)
        guard size > 0, let digest = stream?.sha256 ?? data.map(Digest.of) else {
            throw CloudTransportError.invalidObject
        }
        let selected = prior?.pendingStorageChoice == true ? nil : prior?.attachment.storage.kind
        let mode = prior?.conversion ?? selected ?? (size > options.gitThreshold ? "lfs" : "git")
        let lfs = mode == "lfs"
        let blob: VaultBlob
        if lfs {
            let pointer = try LFSPointer(oid: digest, size: size).data
            blob = VaultBlob(oid: GitBlobHash.oid(pointer), size: Int64(pointer.count))
        } else if let stream {
            blob = VaultBlob(oid: try GitBlobHash.oid(file: stream.url), size: size)
        } else if let data {
            blob = VaultBlob(oid: GitBlobHash.oid(data), size: size)
        } else {
            throw CloudTransportError.invalidObject
        }
        let relative = parts.dropFirst(3).joined(separator: "/")
        var attachment =
            prior?.attachment
            ?? VaultAttachment(
                attachmentId: UUID(), relativePath: relative, byteLength: size,
                mediaType: VaultFormat.mediaType(for: (path as NSString).pathExtension),
                sha256: digest, storage: .git())
        attachment.relativePath = relative
        attachment.byteLength = size
        attachment.contentHash.hex = digest
        let extra = attachment.storage.additional
        attachment.storage = lfs ? .lfs(digest) : .git(blob.oid)
        attachment.storage.additional = extra
        var value = CloudAsset(
            lessonID: lesson, path: path, attachment: attachment, blob: blob,
            availability: .locallyModified, pinned: prior?.pinned ?? false, moment: moment ?? prior?.moment,
            conversion: prior?.conversion, pendingStorageChoice: prior?.pendingStorageChoice)
        if !lfs && size > options.budget.maxBlobBytes {
            value.error = "原件超过普通 Git 单文件上限。请核对用量后明确转换为 Git LFS。"
        } else if lfs && size > options.lfsObjectLimit {
            value.error = "原件超过本机设置的 LFS 单文件上限。请检查套餐和本机限制。"
        }
        try value.validate()
        return value
    }
}

extension WorkingCopy {
    /// Paths come from the user's completed edit, never from a directory
    /// event. An external disappearance cannot reach this branch.
    mutating func adjustedAssets(current: Snapshot, tree: Tree, cloud: CloudFiles) throws -> CloudAssets {
        let original = try cloud.assets()
        var assets =
            try extraAfter[CloudPaths.assets].map { try JSONDecoder().decode(CloudAssets.self, from: $0) }
            ?? original
        let supplied = extraAfter[CloudPaths.assets] != nil
        let binding = try cloud.binding()
        guard binding != nil || !original.items.isEmpty || extraAfter[CloudPaths.assets] != nil else {
            return assets
        }
        let options = binding?.options ?? .init()
        let folders = try CloudAssets.lessons(in: files)
        let previous = Dictionary(uniqueKeysWithValues: current.catalog.lessons.map { ($0.id, $0.path) })
        for (id, var item) in assets.items {
            let prior = original.items[id]
            let oldPath = prior?.path ?? item.path
            guard let directory = folders[item.lessonID] else {
                if previous[item.lessonID] != nil { assets.items[id]?.removed = true }
                continue
            }
            item.path = directory + "/" + item.attachment.relativePath
            let present = files[item.path] != nil || streams[item.path] != nil
            // Only a verified archive or the exact journal inverse may make
            // a removed UUID visible. A reused path proves no such intent.
            if !present && (tree.files[oldPath] != nil || tree.streams[oldPath] != nil) {
                item.removed = true
            }
            if present, !item.removed, !supplied, binding == nil,
                let prior, !prior.removed, tree.stamps[oldPath] == nil
            {
                // An unbound ledger is not a virtual file source. If a local
                // original was lost and the user now imports a new file with
                // that name, the old identity must not silently follow it.
                try personal.detachTime(of: prior)
                item.removed = true
            }
            if present && !item.removed {
                let modified =
                    files[item.path] != tree.files[oldPath]
                    || streams[item.path]?.sha256 != tree.streams[oldPath]?.sha256
                let movedEditedFile =
                    prior?.removed == false && oldPath != item.path
                    && current.assetRevisions[oldPath] != item.attachment.contentHash.hex
                if modified || movedEditedFile {
                    let digest = streams[item.path]?.sha256 ?? files[item.path].map(Digest.of)
                    if !supplied || digest != item.attachment.contentHash.hex {
                        item = try CloudAsset.localVersion(
                            lesson: item.lessonID, path: item.path, data: files[item.path],
                            stream: streams[item.path],
                            options: options, moment: times["content/" + item.path] ?? item.moment, prior: item)
                    }
                }
                if incomingWithoutTimes.contains(item.key)
                    || (mutationKind != .restore && tree.unknownOriginalTimes.contains(oldPath)
                        && prior?.id == item.id
                        && tree.origin(oldPath) == item.attachment.contentHash.hex)
                {
                    item.moment = nil
                }
            }
            assets.items[id] = item
        }
        // A brand-new local attachment gets an identity and a visible,
        // non-evictable state in the *same* transaction as its original.
        let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.value, $0.key) })
        var reserved = Set(assets.items.values.filter { !$0.removed }.map(\.path))
        for path in Set(files.keys).union(streams.keys) {
            let parts = path.split(separator: "/")
            guard parts.count >= 5, parts[3] == "附件", !reserved.contains(path),
                tree.files[path] == nil, tree.streams[path] == nil,
                let lesson = parents[parts.prefix(3).joined(separator: "/")]
            else { continue }
            var entry = try CloudAsset.localVersion(
                lesson: lesson, path: path, data: files[path], stream: streams[path], options: options,
                moment: times["content/" + path] ?? streams[path]?.stamp.moment)
            if binding == nil { entry.pendingStorageChoice = true }
            if incomingWithoutTimes.contains(entry.key) { entry.moment = nil }
            assets.items[entry.id] = entry
            reserved.insert(path)
        }
        _ = try assets.byKey()
        if original != assets {
            extraBefore[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
            extraAfter[CloudPaths.assets] = try CloudFiles.encode(assets)
        }
        return assets
    }
}

extension Library {
    public func renameOriginal(_ id: UUID, to name: String) throws -> Snapshot {
        try updateOriginal(id, to: name)
    }

    public func deleteOriginal(_ id: UUID) throws -> Snapshot {
        try updateOriginal(id, to: nil)
    }

    /// Rewrite only real local link targets and the typed source field. Code
    /// examples remain byte-identical and optional header fields are kept.
    /// Deletion leaves the original label in the authored text.
    private func updateOriginal(_ id: UUID, to name: String?) throws -> Snapshot {
        try mutate(name == nil ? "移除附件" : "重命名附件") { current, copy in
            var table = try cloud.assets()
            guard var item = table.items[id], !item.removed, item.transfer == nil,
                let lesson = current.catalog.lessons.first(where: { $0.id == item.lessonID }),
                lesson.attachments.contains(item.path)
            else { throw SyncIssue.changed }
            guard
                tree.stamps[item.path] != nil
                    || (tree.virtual[item.path]?.id == item.id
                        && tree.virtual[item.path]?.availability != .missing && item.confirmed)
            else {
                throw SyncIssue.missing(item.path)
            }
            try verifyRemoval(item)
            var trashed: TrashEntry?
            let old = item.attachment.relativePath
            let oldKey = item.key
            let new: String?
            if let name {
                let name = try VaultNames.name(name)
                guard (name as NSString).pathExtension.lowercased() == (old as NSString).pathExtension.lowercased()
                else {
                    throw ContentError(name, "请保留原件扩展名")
                }
                let replacement = (old as NSString).deletingLastPathComponent + "/" + name
                if old == replacement { return }
                let destination = lesson.path + "/" + replacement
                guard !lesson.attachments.contains(where: { ContentPath.key($0) == ContentPath.key(destination) })
                else {
                    throw ContentError(name, "已有同名原件，或名称仅大小写不同")
                }
                try ContentPath.validate(destination)
                copy.files[destination] = copy.files[item.path]
                copy.streams[destination] = copy.streams[item.path]
                copy.times["content/" + destination] = tree.stamps[item.path]?.moment
                item.attachment.relativePath = replacement
                copy.assetMoves[oldKey] = item.key
                if let date = copy.personal.eventTimes?.removeValue(forKey: oldKey) {
                    guard copy.personal.eventTimes?[item.key].map({ $0 == date }) ?? true else {
                        throw ContentError(name, "这个位置已有另一份个人时间，请先核对原件。")
                    }
                    copy.personal.eventTimes?[item.key] = date
                }
                new = replacement
            } else {
                copy.mutationKind = .remove
                trashed = try archiveAttachment(item, lesson: lesson, current: current, copy: &copy)
                try copy.personal.detachTime(of: item)
                item.removed = true
                new = nil
            }
            for document in lesson.modules {
                let data = try document.rebindingOriginals(
                    new.map { [old: $0] } ?? [:], removing: new == nil ? old : nil)
                if !data.elementsEqual(document.source.utf8) {
                    if var record = trashed {
                        try archiveBytes(document.path, token: record.id, saved: &record.files, copy: &copy)
                        record.archive?.links.append(
                            .init(module: document.id, path: document.path, cleaned: Digest.of(data)))
                        trashed = record
                    }
                    copy.files[document.path] = data
                    copy.times["content/" + document.path] = tree.stamps[document.path]?.moment
                }
            }
            if var trashed {
                trashed.archive?.undated = missingTimeKeys(
                    for: Set(trashed.files.keys).union([item.path]), in: current)
                try trashed.validateArchive()
                copy.personal.trash.append(trashed)
            }
            copy.files[item.path] = nil
            copy.streams[item.path] = nil
            if let new { item.path = lesson.path + "/" + new }
            table.items[id] = item
            copy.extraBefore[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
            copy.extraAfter[CloudPaths.assets] = try CloudFiles.encode(table)
        }
    }
}

extension StudyModule {
    /// Body links are URL targets. The typed source in the JSON header
    /// contains the original relative filename without URL encoding.
    var referencedOriginals: Set<String> {
        let prefix = (path as NSString).deletingLastPathComponent.count + 1
        var result = Set(blocks.flatMap(\.attachments).map { String($0.dropFirst(prefix)) })
        if let source = header.source, source.hasPrefix("附件/") { result.insert(source) }
        return result
    }

    /// Use a single mapping against the old version. Sequential replacements
    /// can silently point both links at the same UUID when names are swapped.
    func rebindingOriginals(_ moved: [String: String], removing: String? = nil) throws -> Data {
        var updated = self
        for block in blocks where !block.attachments.isEmpty {
            let body = block.text
            let text = NSMutableString(string: body)
            var edited = false
            for range in try Markdown.localTargets(in: body).reversed() {
                guard let target = (body as NSString).substring(with: range).removingPercentEncoding else {
                    throw ContentError(path, "附件引用无法解码。")
                }
                if target == removing {
                    // Leave the authored label and surrounding text intact.
                    text.replaceCharacters(
                        in: NSRange(location: range.location - 1, length: range.length + 2), with: "")
                } else if let name = moved[target], !target.utf8.elementsEqual(name.utf8) {
                    text.replaceCharacters(in: range, with: VaultFormat.escapedLink(name))
                } else {
                    continue
                }
                edited = true
            }
            if edited { updated = try updated.replacing(block.id, with: text as String) }
        }
        var text = updated.source
        if let old = header.source, removing == old || moved[old].map({ !$0.utf8.elementsEqual(old.utf8) }) == true
        {
            let first = String(text.prefix { !$0.isNewline })
            guard !header.isReadOnly, let start = first.firstIndex(of: "{"),
                let end = first.lastIndex(of: "}"), start < end
            else {
                throw ContentError(path, "模块来源字段无法安全改写")
            }
            var fields = try VaultWire.fields(Data(first[start...end].utf8))
            fields["source"] = moved[old].map(VaultValue.text)
            let json = try VaultWire.encode(fields)
            text =
                String(first[..<start]) + String(decoding: json, as: UTF8.self)
                + String(first[first.index(after: end)...]) + String(text.dropFirst(first.count))
            guard try Markdown.parse(text, at: path).id == id else { throw SyncIssue.changed }
        }
        return Data(text.utf8)
    }
}
