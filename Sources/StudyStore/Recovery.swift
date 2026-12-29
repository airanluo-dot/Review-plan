import Foundation
import StudyCore

extension Library {
    public func history() throws -> [RestorePoint] {
        try journal.locked {
            let url = home.appendingPathComponent("history")
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            try FileTree.directory(url)
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            return names.compactMap { name -> RestorePoint? in
                guard let id = UUID(uuidString: name), let tx = try? journal.load(id) else { return nil }
                var point = tx.point
                point.rolledBack = FileManager.default.fileExists(
                    atPath: journal.history(id).appendingPathComponent("rollback").path)
                guard point.rolledBack == true || tx.rollbackOnly != true else { return nil }
                return point
            }.sorted { $0.date > $1.date }
        }
    }

    /// Preview and commit both rehearse the same inverse against a fresh
    /// library snapshot. A preview never writes content or consumes a point.
    public func previewUndo(_ point: RestorePoint) throws -> UndoPlan {
        try journal.locked {
            let current = try reload()
            var copy = WorkingCopy(files: tree.files, personal: current.personal, streams: tree.streams)
            let (tx, data) = try prepareInverse(point, expected: nil, current: current, copy: &copy)
            try copy.personal.mergeReviewEvents(current.personal.reviewEvents.values)
            let learning = try copy.proposedLearning(current)
            if !learning.identifiers.isEmpty {
                if copy.files == tree.files, copy.streams == tree.streams, copy.extraAfter[CloudPaths.assets] == nil
                {
                    try learning.checkOwnership(
                        in: current.catalog, personal: copy.personal, assets: cloud.assets())
                } else {
                    _ = try validatedCatalog(for: &copy, current: current, learning: learning)
                }
            }
            return UndoPlan(
                scope: current.libraryScope, point: point, transaction: tx, manifest: data,
                binding: try cloud.binding(), current: current.personal, proposed: copy.personal)
        }
    }

    public func undo(_ plan: UndoPlan) throws -> Snapshot {
        try applyInverse(plan.point, expected: plan)
    }

    /// Direct keyboard Undo is limited to the action registered by the
    /// current window. Manual selection from history uses the reviewed plan.
    public func undo(_ point: RestorePoint) throws -> Snapshot {
        try applyInverse(point, expected: nil)
    }

    private func applyInverse(_ point: RestorePoint, expected: UndoPlan?) throws -> Snapshot {
        try mutate("撤销「\(point.title)」") { current, copy in
            _ = try prepareInverse(point, expected: expected, current: current, copy: &copy)
        }
    }

    private func prepareInverse(
        _ point: RestorePoint, expected: UndoPlan?, current: Snapshot, copy: inout WorkingCopy
    ) throws -> (Transaction, Data) {
        guard
            !FileManager.default.fileExists(
                atPath: journal.history(point.id).appendingPathComponent("rollback").path)
        else {
            throw ContentError(point.title, "此操作已经回滚。")
        }
        let (tx, data) = try journal.readTransaction(point.id)
        guard tx.rollbackOnly != true, point.rolledBack != true,
            tx.point.title.utf8.elementsEqual(point.title.utf8), tx.point.date == point.date,
            Set(tx.changes.map(\.path)).count == tx.changes.count
        else { throw SyncIssue.protected }
        if let expected {
            try expected.check(scope: current.libraryScope, manifest: data, binding: cloud.binding())
        }
        copy.mutationKind = .restore
        for change in tx.changes {
            try Task.checkCancellation()
            // Undo is a fresh local edit. Never roll back acknowledgements,
            // credentials, queue revisions or a previously published head.
            if CloudPaths.isControl(change.path) && change.path != CloudPaths.provenance { continue }
            if change.streamed == true {
                let now = try journal.diskFile(change.path)
                guard now?.sha256 == change.after,
                    change.afterTime == nil || now?.stamp.moment == change.afterTime
                else {
                    throw ContentError(change.path, "原件已更改，无法撤销")
                }
                let prior = try journal.originalFile(change, in: tx, cancellable: true)
                if change.path.hasPrefix("content/") {
                    let path = String(change.path.dropFirst(8))
                    if path.split(separator: "/").count <= 4 {
                        copy.files[path] = try prior.map { try FileTree.readFile($0.url) }
                    } else {
                        copy.files[path] = nil
                        copy.streams[path] = prior
                    }
                } else {
                    copy.streamPatches[change.path] = .init(before: now, after: prior)
                }
                copy.times[change.path] = change.beforeTime
                continue
            }
            let bytes = try journal.current(change.path)
            let prior = try journal.preimage(change, in: tx)
            if change.path == Journal.state {
                let old = try Personal.decode(prior)
                if bytes.map(Digest.of) == change.after {
                    copy.personal = old
                } else {
                    guard let after = try FileTree.value("state-after.json", root: journal.history(point.id)),
                        Digest.of(after) == change.after
                    else { throw ContentError("个人记录", "已更改，无法安全撤销") }
                    var new = try Personal.decode(after)
                    guard new.sources == current.personal.sources, new.imports == current.personal.imports,
                        new.trash == current.personal.trash, new.entries == old.entries,
                        new.boards == old.boards, new.boardCopies == old.boardCopies,
                        new.positions == old.positions, new.recent == old.recent
                    else {
                        throw ContentError("个人记录", "恢复后又有修改。已保留当前版本，请先备份。")
                    }
                    let changes = Set((old.eventTimes ?? [:]).keys).union((new.eventTimes ?? [:]).keys)
                    var times = current.personal.eventTimes ?? [:]
                    for key in changes where old.eventTimes?[key] != new.eventTimes?[key] {
                        guard times[key] == new.eventTimes?[key] else {
                            throw ContentError("时间线", "撤销后将覆盖较新的个人时间，请先核对版本")
                        }
                        times[key] = old.eventTimes?[key]
                    }
                    new = current.personal
                    new.eventTimes = times.isEmpty ? nil : times
                    new.sources = old.sources
                    new.imports = old.imports
                    new.trash = old.trash
                    copy.personal = new
                }
                continue
            }
            guard bytes.map(Digest.of) == change.after,
                try change.afterTime == nil || journal.moment(change.path) == change.afterTime
            else {
                throw ContentError(change.path, "文件又被修改，不能用旧版本直接覆盖。请先核对更改。")
            }
            copy.times[change.path] = change.beforeTime
            if change.path.hasPrefix("content/") {
                copy.files[String(change.path.dropFirst(8))] = prior
            } else {
                copy.extraBefore[change.path] = bytes
                copy.extraAfter[change.path] = prior
                copy.expectedTimes[change.path] = change.afterTime
            }
        }
        try restoreOriginalIdentities(in: tx, copy: &copy)
        return (tx, data)
    }
}
