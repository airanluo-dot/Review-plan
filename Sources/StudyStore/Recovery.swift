import Foundation
import StudyCore

extension Library {
    public func trash(_ ids: Set<UUID>) throws -> Snapshot {
        try mutate("移入回收站") { current, copy in
            for id in ids {
                guard let item = current.catalog.lessons.first(where: { $0.id == id }) else {
                    throw ContentError("", "选择的课次已经移动或删除")
                }
                let token = UUID()
                var saved = [String: String]()
                for (path, data) in copy.files where path.hasPrefix(item.path + "/") {
                    let archived = "private/trash/\(token)/" + path
                    copy.extraAfter[archived] = data
                    copy.times[archived] = tree.stamps[path]?.moment
                    saved[path] = Digest.of(data)
                    copy.files[path] = nil
                }
                copy.personal.trash.append(
                    TrashEntry(
                        id: token, lesson: id, title: item.title,
                        date: Date(), directory: item.path, files: saved))
            }
        }
    }

    public func recoverTrash(_ token: UUID, to unit: UUID? = nil) throws -> Snapshot {
        try mutate("恢复课次") { current, copy in
            guard let entry = current.personal.trash.first(where: { $0.id == token }) else {
                throw ContentError("", "课次已恢复，请刷新")
            }
            let selected =
                current.catalog.units.first { $0.id == unit }
                ?? current.catalog.units.first {
                    $0.path == (entry.directory as NSString).deletingLastPathComponent
                }
            guard let selected else { throw ContentError(entry.title, "原单元已移动，请另选恢复位置") }
            let destination = Self.nextDirectory(
                selected.path + "/" + (entry.directory as NSString).lastPathComponent, in: copy.files)
            for (path, digest) in entry.files {
                let privatePath = "private/trash/\(token)/" + path
                guard let originalTime = try journal.moment(privatePath),
                    let data = try journal.current(privatePath), Digest.of(data) == digest
                else {
                    throw ContentError(path, "回收站文件已损坏。请从备份恢复。")
                }
                let target = destination + path.dropFirst(entry.directory.count)
                copy.files[target] = data
                copy.times["content/" + target] = originalTime
                copy.expectedTimes[privatePath] = originalTime
                copy.extraBefore[privatePath] = data
            }
            copy.personal.trash.removeAll { $0.id == token }
        }
    }

    public func history() throws -> [RestorePoint] {
        try journal.locked {
            let url = home.appendingPathComponent("history")
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            try FileTree.directory(url)
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            return names.compactMap { name -> RestorePoint? in
                guard let id = UUID(uuidString: name), var point = try? journal.load(id).point else { return nil }
                point.rolledBack = FileManager.default.fileExists(
                    atPath: journal.history(id).appendingPathComponent("rollback").path)
                return point
            }.sorted { $0.date > $1.date }
        }
    }

    /// Apply an inverse only if the edited files still have the post-commit versions.
    /// Unrelated progress written since a content operation must stay intact.
    public func undo(_ point: RestorePoint) throws -> Snapshot {
        try mutate("撤销「\(point.title)」") { current, copy in
            guard
                !FileManager.default.fileExists(
                    atPath: journal.history(point.id).appendingPathComponent("rollback").path)
            else {
                throw ContentError(point.title, "此操作已经回滚。")
            }
            let tx = try journal.load(point.id)
            for change in tx.changes {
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
        }
    }
}
