import Foundation
import StudyCore

/// Undo only the original identities touched by this transaction. A snapshot
/// of the entire old registry would also roll back newer pins, cache state and
/// unrelated originals, including those received from another computer.
struct OriginalUndo: Codable, Sendable {
    let id: UUID
    let before: CloudAsset?
    let after: CloudAsset?

    private static func visible(_ value: CloudAsset?) -> CloudAsset? {
        value?.removed == false ? value : nil
    }

    private static func same(_ lhs: CloudAsset?, _ rhs: CloudAsset?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (let a?, let b?):
            return a.id == b.id && a.lessonID == b.lessonID && a.path.utf8.elementsEqual(b.path.utf8)
                && a.blob == b.blob && a.attachment == b.attachment
        default: return false
        }
    }

    static func changes(before: Data?, after: Data?) throws -> [Self]? {
        guard before != after else { return nil }
        let decoder = JSONDecoder()
        let left = try before.map { try decoder.decode(CloudAssets.self, from: $0) } ?? CloudAssets()
        let right = try after.map { try decoder.decode(CloudAssets.self, from: $0) } ?? CloudAssets()
        var updates = [Self]()
        for id in Set(left.items.keys).union(right.items.keys) {
            let prior = visible(left.items[id]), proposed = visible(right.items[id])
            guard !same(prior, proposed) else { continue }
            updates.append(.init(id: id, before: prior, after: proposed))
        }
        return updates.isEmpty ? nil : updates.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func apply(
        to table: inout CloudAssets, copy: inout WorkingCopy, library: Library,
        tree: Tree, physicalPaths: Set<String>, preimages: [String: String], options: SyncOptions
    ) throws {
        let live = Self.visible(table.items[id])
        guard Self.same(live, after), live?.transfer == nil, live?.conversion == nil,
            before == nil || before?.id == id, after == nil || after?.id == id
        else {
            throw ContentError(after?.path ?? before?.path ?? "附件", "这个附件已有更新，无法直接撤销。请先核对原件版本。")
        }
        if let live { try library.verifyRemoval(live) }
        guard var previous = before else {
            if let live, !physicalPaths.contains(live.path), tree.stamps[live.path] != nil {
                guard tree.origin(live.path) == live.attachment.contentHash.hex else { throw SyncIssue.protected }
                if after?.isLocal != true {
                    // This was a logical-only restoration, hydrated later.
                    guard live.canEvict else { throw SyncIssue.protected }
                    copy.files[live.path] = nil
                    copy.streams[live.path] = nil
                }
                // A UUID first assigned to a pre-existing resident file has
                // no physical inverse. Its only original must stay on disk.
            }
            table.items[id]?.removed = true
            return
        }
        try previous.validate()
        if let live, live.key != previous.key { copy.assetMoves[live.key] = previous.key }
        if let live, live.path != previous.path {
            if !physicalPaths.contains(live.path), tree.stamps[live.path] != nil {
                // A remote-only rename was followed by a download. The
                // verified resident file now follows the same UUID back.
                guard live.attachment.contentHash == previous.attachment.contentHash,
                    tree.origin(live.path) == previous.attachment.contentHash.hex,
                    copy.files[previous.path] == nil, copy.streams[previous.path] == nil
                else { throw SyncIssue.protected }
                copy.files[previous.path] = copy.files.removeValue(forKey: live.path)
                copy.streams[previous.path] = copy.streams.removeValue(forKey: live.path)
                copy.times["content/" + previous.path] = tree.stamps[live.path]?.moment
            }
        }
        previous.transfer = nil
        previous.error = nil
        previous.pinned = live?.pinned ?? previous.pinned
        previous.lastAccess = live?.lastAccess ?? previous.lastAccess
        let resident = copy.files[previous.path] != nil || copy.streams[previous.path] != nil
        if resident {
            let digest = copy.streams[previous.path]?.sha256 ?? copy.files[previous.path].map(Digest.of)
            if digest != previous.attachment.contentHash.hex {
                // An external save may have preceded the user's journaled
                // rename/removal while the ledger still held its last synced
                // hash. Only the exact verified journal preimage can supersede it.
                guard let digest, preimages[previous.path] == digest else { throw SyncIssue.protected }
                previous = try CloudAsset.localVersion(
                    lesson: previous.lessonID, path: previous.path, data: copy.files[previous.path],
                    stream: copy.streams[previous.path], options: options,
                    moment: copy.times["content/" + previous.path], prior: previous)
            }
            previous.availability = previous.confirmed ? .available : .locallyModified
            previous.cacheCopy = live?.cacheCopy == true && previous.confirmed
        } else {
            guard previous.confirmed else { throw SyncIssue.missing(previous.path) }
            previous.availability = .remoteOnly
            previous.cacheCopy = false
        }
        table.items[id] = previous
    }
}

extension Library {
    func restoreOriginalIdentities(in transaction: Transaction, copy: inout WorkingCopy) throws {
        if let state = transaction.changes.first(where: { $0.path == Journal.state }),
            try journal.current(Journal.state).map(Digest.of) != state.after
        {
            // Recovery.undo has merged unrelated newer progress. Apply the
            // same per-key rule to the detached part of the private timeline.
            guard let after = try FileTree.value("state-after.json", root: journal.history(transaction.point.id)),
                Digest.of(after) == state.after
            else { throw SyncIssue.changed }
            let original =
                try Personal.decode(journal.preimage(state, in: transaction)).detachedAttachmentTimes ?? [:]
            let changed = try Personal.decode(after).detachedAttachmentTimes ?? [:]
            var current = copy.personal.detachedAttachmentTimes ?? [:]
            for id in Set(original.keys).union(changed.keys) where original[id] != changed[id] {
                guard current[id] == changed[id] else {
                    throw ContentError("个人时间", "这个附件的个人时间已有更新。已保留新记录，请先核对。")
                }
                current[id] = original[id]
            }
            copy.personal.detachedAttachmentTimes = current.isEmpty ? nil : current
        }
        guard let changes = transaction.originals, !changes.isEmpty else { return }
        let binding = try cloud.binding()
        guard binding?.id == transaction.owner else { throw SyncIssue.changed }
        let before = try cloud.bytes(CloudPaths.assets)
        var table = try cloud.assets()
        let physical = Set(
            transaction.changes.compactMap { change -> String? in
                change.path.hasPrefix("content/") ? String(change.path.dropFirst(8)) : nil
            })
        var preimages = [String: String]()
        for change in transaction.changes where change.path.hasPrefix("content/") {
            preimages[String(change.path.dropFirst(8))] = change.before
        }
        var seen = Set<UUID>()
        for item in changes {
            guard seen.insert(item.id).inserted else { throw CloudTransportError.invalidObject }
            try item.apply(
                to: &table, copy: &copy, library: self, tree: tree, physicalPaths: physical,
                preimages: preimages, options: binding?.options ?? .init())
        }
        _ = try table.byKey()
        copy.extraBefore[CloudPaths.assets] = before
        copy.extraAfter[CloudPaths.assets] = try CloudFiles.encode(table)
    }
}
