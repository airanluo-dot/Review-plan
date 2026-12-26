import Foundation
import StudyCore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct RestorePoint: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let date: Date
    public let title: String
    public internal(set) var rolledBack: Bool?
}

struct Change: Codable, Sendable {
    let path: String
    let before: String?
    let after: String?
    let beforeTime: FileMoment?
    let afterTime: FileMoment?

    var isTimeOnly: Bool {
        before != nil && before == after && beforeTime != nil && afterTime != nil
    }
}

struct Transaction: Codable, Sendable {
    let point: RestorePoint
    let changes: [Change]
}

enum TestInterruption: Error { case crash }

/// An immutable preimage and a small atomic intent file. Only files named in the
/// verified manifest can be touched, including during a crash recovery.
struct Journal {
    let root: URL
    let home: URL
    var failAfter: Int?
    private let fm = FileManager.default
    static let state = "private/personal.json"
    private var intent: URL { home.appendingPathComponent("pending") }

    func locked<T>(_ body: () throws -> T) throws -> T {
        try FileTree.disjoint(home, root)
        try FileTree.ensure(home)
        let fd = open(home.appendingPathComponent("write.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ContentError(home.path, "无法打开资料库锁。请检查私人目录权限。") }
        defer { _ = close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw ContentError(home.path, "无法锁定资料库") }
        defer { _ = flock(fd, LOCK_UN) }
        try recover()
        return try body()
    }

    func history(_ id: UUID) -> URL {
        home.appendingPathComponent("history").appendingPathComponent(id.uuidString)
    }

    func load(_ id: UUID) throws -> Transaction {
        let folder = history(id)
        try FileTree.directory(folder)
        guard let bytes = try FileTree.value("transaction.json", root: folder) else {
            throw ContentError(folder.path, "找不到恢复点清单")
        }
        let tx = try JSONDecoder().decode(Transaction.self, from: bytes)
        guard tx.point.id == id else { throw ContentError(folder.path, "恢复点编号不符") }
        return tx
    }

    private func resolve(_ path: String) throws -> (relative: String, root: URL) {
        if path.hasPrefix("loose/") { return (String(path.dropFirst(6)), root) }
        if path.hasPrefix("content/") { return (String(path.dropFirst(8)), root) }
        if path == Self.state || path.hasPrefix("private/trash/") { return (String(path.dropFirst(8)), home) }
        throw ContentError(path, "无效恢复路径")
    }

    func current(_ path: String) throws -> Data? {
        let file = try resolve(path)
        return try FileTree.value(file.relative, root: file.root)
    }

    func moment(_ path: String) throws -> FileMoment? {
        let item = try resolve(path)
        let file = try FileTree.target(item.relative, root: item.root)
        guard fm.fileExists(atPath: file.path) else { return nil }
        return try Stamp.inspect(file).moment
    }

    private func install(
        _ bytes: Data?, at path: String, time: FileMoment?, expecting digest: String?, priorTime: FileMoment?,
        timeOnly: Bool
    ) throws {
        let file = try resolve(path)
        if timeOnly {
            // Preserve the original inode, permissions and Finder metadata.
            let url = try FileTree.target(file.relative, root: file.root)
            let stamp = try Stamp.inspect(url)
            guard let time, let bytes, stamp.moment == priorTime, Digest.of(bytes) == digest,
                try FileTree.bytes(url, matching: stamp, limit: ContentPath.maxFile, cancellable: false) == bytes
            else { throw ContentError(path, "原件或时间已变化，已停止更改时间") }
            try time.install(on: url, matching: stamp)
            return
        }
        guard try current(path).map(Digest.of) == digest, try priorTime == nil || moment(path) == priorTime else {
            throw ContentError(path, "检查后文件又发生变化。已停止写入，请重新扫描并核对版本。")
        }
        try FileTree.write(bytes, path: file.relative, root: file.root, time: time)
    }

    func preimage(_ change: Change, in tx: Transaction) throws -> Data? {
        guard let hash = change.before else { return nil }
        let folder = history(tx.point.id)
        guard let value = try FileTree.value("before/" + change.path, root: folder), Digest.of(value) == hash else {
            throw ContentError(change.path, "恢复点损坏。保留现状，请从完整备份恢复。")
        }
        return value
    }

    private func recover() throws {
        guard let pending = try FileTree.value("pending", root: home) else { return }
        guard let id = UUID(uuidString: String(decoding: pending, as: UTF8.self)) else {
            throw ContentError(intent.path, "恢复日志损坏。原文件与恢复点已保留。")
        }
        let tx = try load(id)
        // A writer outside the app may have changed a file after the crash.
        // Save that third version separately before restoring the consistent snapshot.
        var writes = [(Change, Data?, String?, FileMoment?)]()
        var keptExternal = false
        for change in tx.changes.reversed() {
            let existing = try current(change.path)
            let digest = existing.map(Digest.of)
            let stamp = try moment(change.path)
            if digest == change.before && (change.beforeTime == nil || stamp == change.beforeTime) { continue }
            if change.isTimeOnly, digest != change.after || stamp != change.afterTime {
                // This operation never changed any bytes. Rolling back an unrelated
                // edit, deletion or timestamp here would clobber a newer original.
                keptExternal = true
                continue
            }
            if let existing, digest != change.after || (change.afterTime != nil && change.afterTime != stamp) {
                try FileTree.write(
                    existing, path: "external/\(UUID())/" + change.path, root: history(id), time: stamp)
            }
            writes.append((change, try preimage(change, in: tx), digest, stamp))
        }
        for (change, data, expected, stamp) in writes {
            try install(
                data, at: change.path, time: change.beforeTime, expecting: expected, priorTime: stamp,
                timeOnly: change.isTimeOnly)
        }
        try Data("rolled-back".utf8).write(to: history(id).appendingPathComponent("rollback"), options: .atomic)
        let extra = fm.fileExists(atPath: history(id).appendingPathComponent("external").path)
        var report = "上次「\(tx.point.title)」被中断，已恢复到操作前的版本。"
        if keptExternal { report += "另有原件在更改时间时发生变化，已保留外部修改。" }
        if extra { report += "发现额外修改，已保存到本次恢复点的 external 文件夹。请在「文件 → 查看恢复点」核对。" }
        try FileTree.write(Data(report.utf8), path: "recovery.txt", root: home)
        try fm.removeItem(at: intent)
    }

    @discardableResult
    func commit(
        title: String, before: Files, after: Files, alternate: Files = [:], times: FileMoments = [:],
        originalTimes: FileMoments = [:]
    ) throws -> RestorePoint? {
        guard times.keys.allSatisfy({ after[$0] != nil }) else {
            throw ContentError("时间线", "缺少对应文件的恢复记录，已停止写入")
        }
        let paths = Set(before.keys).union(after.keys).filter {
            before[$0] != after[$0] || (times[$0] != nil && times[$0] != originalTimes[$0])
        }.sorted()
        guard !paths.isEmpty else { return nil }
        let point = RestorePoint(id: UUID(), date: Date(), title: title)
        let folder = history(point.id)
        try FileTree.ensure(home.appendingPathComponent("history"))
        try FileTree.ensure(folder)
        var changes = [Change]()
        do {
            for path in paths {
                try Task.checkCancellation()
                guard try current(path) == before[path] else { throw ContentError(path, "文件已在其他窗口或外部修改，请重新扫描") }
                if let old = before[path] { try FileTree.write(old, path: "before/" + path, root: folder) }
                let previous = try moment(path)
                if let expected = originalTimes[path], expected != previous {
                    throw ContentError(path, "文件时间在操作期间已变更。请重新扫描。")
                }
                let replacement =
                    after[path] == nil || path == Self.state ? nil : times[path] ?? FileMoment(date: point.date)
                changes.append(
                    Change(
                        path: path, before: before[path].map(Digest.of), after: after[path].map(Digest.of),
                        beforeTime: previous, afterTime: replacement))
            }
            for (path, data) in alternate { try FileTree.write(data, path: "incoming/" + path, root: folder) }
            let tx = Transaction(point: point, changes: changes)
            if let state = after[Self.state] { try FileTree.write(state, path: "state-after.json", root: folder) }
            try FileTree.write(try JSONEncoder().encode(tx), path: "transaction.json", root: folder)
            try Task.checkCancellation()
            try Data(point.id.uuidString.utf8).write(to: intent, options: .atomic)
            for (index, change) in changes.enumerated() {
                if index == failAfter { throw TestInterruption.crash }
                try install(
                    after[change.path], at: change.path, time: change.afterTime, expecting: change.before,
                    priorTime: change.beforeTime, timeOnly: change.isTimeOnly)
            }
            try fm.removeItem(at: intent)
            return point
        } catch TestInterruption.crash {
            throw TestInterruption.crash  // Simulate immediate process death with the intent still on disk.
        } catch {
            try recover()
            throw error
        }
    }
}
