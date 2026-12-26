import Foundation
import StudyCore

private struct BackupManifest: Codable {
    let version: Int
    let created: Date
    let checksums: [String: String]
}

public struct RestorePlan: Identifiable, Sendable {
    public var looseCount: Int { loose.count }
    public var personalTimeCount: Int { personal.eventTimes?.count ?? 0 }
    public let retimedOriginals: Int
    public var rootDescription: String { root.path }
    public let id = UUID()
    public let date: Date
    public let existingLessons: Int
    public let restoredLessons: Int
    public let entries: Int
    public let boards: Int
    public let trash: Int
    public let boardData: [Data]
    let root: URL
    let home: URL
    let current: Files
    let oldState: Personal
    let content: Files
    let personal: Personal
    let loose: Files
    let trashFiles: Files
    let times: FileMoments
    let priorStamps: [String: Stamp]
    let priorTrashTimes: FileMoments
}

extension Library {
    private func trashFiles(_ state: Personal) throws -> Files {
        var files = Files()
        for item in state.trash {
            for (key, hash) in item.files {
                let path = "private/trash/\(item.id)/" + key
                guard let data = try journal.current(path), Digest.of(data) == hash else {
                    throw ContentError(key, "回收站内容损坏，无法完整备份")
                }
                files[path] = data
            }
        }
        return files
    }

    /// Destination must be new. Assemble a sibling first, verify it, then rename.
    public func export(to destination: URL, includePersonal: Bool) throws {
        try FileTree.disjoint(destination, root)
        try FileTree.disjoint(destination, home)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw ContentError(destination.path, "请使用新名称，已有文件不会覆盖")
        }
        let (output, times) = try journal.locked { () -> (Files, FileMoments) in
            let current = try reload(rebuild: true)
            if !includePersonal { return (tree.files, tree.stamps.mapValues(\.moment)) }
            var backup = try trashFiles(current.personal)
            var dates = FileMoments()
            for name in backup.keys { dates[name] = try journal.moment(name) }
            for (path, data) in tree.loose {
                backup["loose/" + path] = data
                dates["loose/" + path] = tree.stamps[path]?.moment
            }
            for (path, data) in tree.files {
                backup["content/" + path] = data
                dates["content/" + path] = tree.stamps[path]?.moment
            }
            guard dates.count == backup.count, dates.values.allSatisfy(\.isValid) else {
                throw ContentError(destination.path, "文件时间已改变或超出范围，请重新检查")
            }
            backup["private/file-times.json"] = try JSONEncoder().encode(dates)
            backup[Journal.state] = try current.personal.encoded()
            let manifest = BackupManifest(version: 1, created: Date(), checksums: backup.mapValues(Digest.of))
            backup["backup.json"] = try JSONEncoder().encode(manifest)
            return (backup, dates)
        }
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".review-\(UUID())")
        try FileManager.default.createDirectory(
            at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileTree.writeNew(output, to: temp, times: times)
        guard try FileTree.list(temp, includeAll: true).files == output else {
            throw ContentError(temp.path, "备份回读失败")
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temp, to: destination)
    }

    public func previewRestore(from backup: URL) throws -> RestorePlan {
        try FileTree.disjoint(backup, root)
        let (now, priorTrashTimes) = try journal.locked { () -> (Snapshot, FileMoments) in
            let now = try reload(rebuild: true)
            var trashTimes = FileMoments()
            for item in now.personal.trash {
                for key in item.files.keys {
                    let path = "private/trash/\(item.id)/" + key
                    guard let time = try journal.moment(path) else {
                        throw ContentError(key, "回收站原件缺失，已停止恢复")
                    }
                    trashTimes[path] = time
                }
            }
            return (now, trashTimes)
        }
        let archive = try FileTree.list(backup, includeAll: true)
        var files = archive.files
        guard let descriptor = files.removeValue(forKey: "backup.json") else {
            throw ContentError(backup.path, "请选择完整私人备份")
        }
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: descriptor)
        guard manifest.version == 1, files.mapValues(Digest.of) == manifest.checksums,
            let state = files.removeValue(forKey: Journal.state)
        else {
            throw ContentError(backup.path, "备份校验失败。未替换现有资料，请换用其他备份。")
        }
        let dates: FileMoments
        if let data = files.removeValue(forKey: "private/file-times.json") {
            dates = try JSONDecoder().decode(FileMoments.self, from: data)
            guard Set(dates.keys) == Set(files.keys), dates.values.allSatisfy(\.isValid) else {
                throw ContentError(backup.path, "备份中的文件时间损坏或缺失")
            }
        } else {
            // Older v1 backups carried timestamps only on the archived filesystem.
            dates = archive.stamps.filter { files[$0.key] != nil }.mapValues(\.moment)
        }
        let personal = try Personal.decode(state)
        var trash = Files()
        for item in personal.trash {
            for (key, hash) in item.files {
                let path = "private/trash/\(item.id)/" + key
                guard let data = files.removeValue(forKey: path), Digest.of(data) == hash else {
                    throw ContentError(path, "备份中的回收站内容损坏")
                }
                trash[path] = data
            }
        }
        var content = Files()
        var loose = Files()
        for (path, data) in files {
            if path.hasPrefix("loose/") {
                let raw = String(path.dropFirst(6))
                try ContentPath.validate(raw)
                guard try FileTree.isLoose(raw, data: data) else { throw ContentError(raw, "散件格式不正确") }
                loose[raw] = data
                continue
            }
            guard path.hasPrefix("content/") else { throw ContentError(path, "未知的私人备份条目") }
            content[String(path.dropFirst(8))] = data
        }
        let all = try content.merging(loose) { _, _ in throw ContentError("", "散件和受管资料重名") }
        try ContentPath.validateFiles(all)
        let catalog = try Catalog(files: content)
        try personal.checkRoles(in: catalog)
        let retimed = loose.reduce(into: 0) { count, entry in
            let (path, data) = entry
            if tree.loose[path] == data, tree.stamps[path]?.moment != dates["loose/" + path] { count += 1 }
        }
        return RestorePlan(
            retimedOriginals: retimed, date: manifest.created, existingLessons: now.catalog.lessons.count,
            restoredLessons: catalog.lessons.count, entries: personal.entries.count,
            boards: personal.boards.count, trash: personal.trash.count,
            boardData: Array(personal.boards.values) + personal.boardCopies.map(\.data),
            root: root, home: home, current: tree.files, oldState: now.personal, content: content,
            personal: personal, loose: loose, trashFiles: trash, times: dates, priorStamps: tree.stamps,
            priorTrashTimes: priorTrashTimes)
    }

    public func restore(_ plan: RestorePlan) throws -> Snapshot {
        try mutate("恢复完整私人备份") { current, copy in
            guard root == plan.root, home == plan.home, plan.current == tree.files,
                tree.matchesStamps(plan.priorStamps),
                current.personal == plan.oldState
            else {
                throw ContentError(root.path, "预览后资料或个人记录已更新，请重新预览")
            }
            copy.files = plan.content
            copy.times = plan.times
            copy.expectedTimes = plan.priorTrashTimes
            copy.extraBefore = try trashFiles(current.personal)
            copy.extraAfter = plan.trashFiles
            for (path, data) in plan.loose {
                let key = "loose/" + path
                if let raw = tree.loose[path] {
                    guard raw == data else { throw ContentError(path, "已有不同的散件，恢复不会覆盖原件") }
                    // Even identical bytes may need a timestamp-only transaction.
                    copy.extraBefore[key] = raw
                } else {
                    guard tree.files[path] == nil else { throw ContentError(path, "散件与现有课程文件重名") }
                }
                copy.extraAfter[key] = data
            }
            copy.personal = plan.personal
        }
    }
}
