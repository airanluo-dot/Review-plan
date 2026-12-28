import Foundation
import StudyCore

/// Preview one document and its typed original dependencies. It is safe to
/// materialize the listed files in between. A changed document, destination,
/// source identity, timestamp authority or shared-reference set requires review.
public struct ModuleTransfer: Sendable {
    public struct Original: Sendable, Equatable {
        public let from: String
        public let to: String
        public let keepingSource: Bool
        let oldRelative: String
        let newRelative: String
        let identity: UUID?
        let digest: String
    }
    public let moduleID: UUID
    public let sourceLesson: UUID
    public let destinationLesson: UUID
    public let source: String
    public let destination: String
    public let duplicating: Bool
    public let originals: [Original]
    public let downloads: [String]
    let moduleDigest: String
    let library: LibraryScope

    func matches(_ newer: ModuleTransfer) -> Bool {
        moduleID == newer.moduleID && sourceLesson == newer.sourceLesson
            && destinationLesson == newer.destinationLesson && source.utf8.elementsEqual(newer.source.utf8)
            && destination.utf8.elementsEqual(newer.destination.utf8) && duplicating == newer.duplicating
            && originals == newer.originals && moduleDigest == newer.moduleDigest && library == newer.library
    }
}

extension Library {
    public func planModuleTransfer(_ id: UUID, to destination: UUID, duplicating: Bool) throws -> ModuleTransfer {
        try journal.locked {
            try modulePlan(
                id: id, target: destination, copy: duplicating, snapshot: reload(), assets: cloud.assets())
        }
    }

    private func modulePlan(
        id: UUID, target: UUID, copy: Bool, snapshot: Snapshot, assets: CloudAssets
    ) throws -> ModuleTransfer {
        guard !snapshot.readOnly,
            let origin = snapshot.catalog.lessons.first(where: { $0.modules.contains(where: { $0.id == id }) }),
            let document = origin.modules.first(where: { $0.id == id }),
            let destination = snapshot.catalog.lessons.first(where: { $0.id == target }),
            !document.header.isReadOnly, copy || origin.id != destination.id
        else {
            throw ContentError("整理模块", "请选择可编辑的模块和有效的目标课次。")
        }
        var occupied = VaultNames(.init())
        occupied.keys = Set(snapshot.catalog.filesByIdentity.values.map(ContentPath.key))
        occupied.keys.formUnion(tree.loose.keys.map(ContentPath.key))
        let name = (document.path as NSString).lastPathComponent
        let proposed = copy ? (name as NSString).deletingPathExtension + " 副本.md" : name
        let next = try occupied.next(destination.path + "/" + proposed)
        let others = Set(origin.modules.filter { $0.id != id }.flatMap(\.referencedOriginals))
        let known = try assets.byKey()
        var operations = [ModuleTransfer.Original]()
        for relative in document.referencedOriginals.sorted() {
            try Task.checkCancellation()
            let path = origin.path + "/" + relative
            try ContentPath.validate(path)
            guard origin.attachments.contains(path), let digest = snapshot.assetRevisions[path] else {
                throw ContentError(document.path, "所引用的原件已移动，无法确认版本。")
            }
            let owner = known[CloudAsset.key(origin.id, relative)]
            guard owner?.transfer == nil, owner?.conversion == nil else { throw SyncIssue.protected }
            let output = try occupied.next(destination.path + "/" + relative)
            let newRelative = String(output.dropFirst(destination.path.count + 1))
            operations.append(
                .init(
                    from: path, to: output, keepingSource: copy || others.contains(relative),
                    oldRelative: relative, newRelative: newRelative, identity: owner?.id, digest: digest))
        }
        return try .init(
            moduleID: id, sourceLesson: origin.id, destinationLesson: destination.id,
            source: document.path, destination: next, duplicating: copy, originals: operations,
            downloads: operations.map(\.from).filter(snapshot.onlineAttachments.contains),
            moduleDigest: Digest.of(Data(document.source.utf8)), library: LibraryScope(root: root, home: home))
    }

    @discardableResult
    public func transferModule(_ plan: ModuleTransfer) throws -> Snapshot {
        try mutate(plan.duplicating ? "复制模块与原件" : "移动模块与原件") { current, copy in
            var assets = try cloud.assets()
            let latest = try modulePlan(
                id: plan.moduleID, target: plan.destinationLesson, copy: plan.duplicating,
                snapshot: current, assets: assets)
            guard plan.matches(latest),
                let lesson = current.catalog.lessons.first(where: { $0.id == plan.sourceLesson }),
                let document = lesson.modules.first(where: { $0.id == plan.moduleID })
            else { throw SyncIssue.stalePreview }
            guard latest.downloads.isEmpty else { throw SyncIssue.waitingForDownload(latest.downloads) }
            let mapping = Dictionary(uniqueKeysWithValues: plan.originals.map { ($0.oldRelative, $0.newRelative) })
            let bytes = try document.rebindingOriginals(mapping)
            let revised = try Markdown.parse(String(decoding: bytes, as: UTF8.self), at: plan.destination)
            let final: Data
            if plan.duplicating {
                let title = ((plan.destination as NSString).lastPathComponent as NSString).deletingPathExtension
                final = try MetadataEdit.update(revised, title: title, copy: true)
            } else {
                final = bytes
                copy.files[plan.source] = nil
                if var cursor = copy.personal.positions[plan.sourceLesson],
                    cursor.module == document.id
                        || document.blocks.contains(where: {
                            $0.id == cursor.block || $0.id == cursor.anchor
                        })
                {
                    let fallback = lesson.modules.first { $0.id != plan.moduleID }
                    cursor.module = fallback?.id
                    cursor.block = fallback?.blocks.first?.id
                    cursor.anchor = nil
                    cursor.fraction = nil
                    copy.personal.positions[plan.sourceLesson] = cursor
                }
            }
            copy.files[plan.destination] = final
            copy.times["content/" + plan.destination] = tree.stamps[plan.source]?.moment
            if tree.unknownOriginalTimes.contains(plan.source) {
                let created = try Markdown.parse(String(decoding: final, as: UTF8.self), at: plan.destination)
                copy.incomingWithoutTimes.insert("module:\(created.id)")
            }
            var changedRegistry = false
            for original in plan.originals {
                try Task.checkCancellation()
                guard tree.origin(original.from) == original.digest,
                    tree.stamps[original.from] != nil, tree.stamps[original.to] == nil
                else { throw SyncIssue.stalePreview }
                copy.files[original.to] = tree.files[original.from]
                copy.streams[original.to] = tree.streams[original.from]
                copy.times["content/" + original.to] = tree.stamps[original.from]?.moment
                let oldKey = CloudAsset.key(plan.sourceLesson, original.oldRelative)
                let newKey = CloudAsset.key(plan.destinationLesson, original.newRelative)
                if tree.unknownOriginalTimes.contains(original.from) { copy.incomingWithoutTimes.insert(newKey) }
                if original.keepingSource { continue }
                if let id = original.identity {
                    guard var item = assets.items[id], !item.removed, item.path == original.from,
                        item.attachment.contentHash.hex == original.digest
                    else { throw SyncIssue.stalePreview }
                    try verifyRemoval(item)
                    item.lessonID = plan.destinationLesson
                    item.path = original.to
                    item.attachment.relativePath = original.newRelative
                    try item.validate()
                    assets.items[id] = item
                    changedRegistry = true
                }
                copy.files[original.from] = nil
                copy.streams[original.from] = nil
                copy.assetMoves[oldKey] = newKey
                if let time = copy.personal.eventTimes?.removeValue(forKey: oldKey) {
                    guard copy.personal.eventTimes?[newKey] == nil else {
                        throw ContentError(original.to, "目标位置还有另一份个人时间，已停止移动。")
                    }
                    copy.personal.eventTimes?[newKey] = time
                    try copy.personal.observe(plan.destinationLesson, as: "folder-3")
                }
            }
            if changedRegistry {
                _ = try assets.byKey()
                copy.extraBefore[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
                copy.extraAfter[CloudPaths.assets] = try CloudFiles.encode(assets)
            }
        }
    }
}
