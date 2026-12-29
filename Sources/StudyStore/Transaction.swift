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
    var streamed: Bool? = nil

    var isTimeOnly: Bool {
        before != nil && before == after && beforeTime != nil && afterTime != nil
    }
}

struct Transaction: Codable, Sendable {
    let point: RestorePoint
    let changes: [Change]
    /// Internal state transitions and residency changes are recoverable until
    /// commit. A later "undo" must never roll back a remote acknowledgement or
    /// turn cache eviction into a user deletion.
    var rollbackOnly: Bool?
    var installedDownloads: [InstalledDownload]?
    var owner: UUID?
    var originals: [OriginalUndo]?
}

/// A verified staging inode, never a user-selected or server-supplied path.
/// If the process exits immediately after installation, the next journal owner
/// can still reclaim this exact temporary copy without touching newer bytes.
struct InstalledDownload: Codable, Sendable {
    let namespace: UUID
    let id: UUID
    let stamp: Stamp

    func release(in home: URL) {
        let relative = "Cloud/Data/" + namespace.uuidString.lowercased() + "/Staging/" + id.uuidString.lowercased()
        guard let file = try? FileTree.target(relative, root: home),
            (try? Stamp.inspect(file)) == stamp
        else { return }
        try? FileManager.default.removeItem(at: file)
    }
}

enum TestInterruption: Error { case crash }

/// An immutable preimage and a small atomic intent file. Only files named in the
/// verified manifest can be touched, including during a crash recovery.
struct Journal {
    let root: URL
    let home: URL
    var failAfter: Int?
    #if DEBUG
    /// Tests can observe durable boundaries without changing their order.
    /// No environment switch or externally controlled hook exists in Release.
    @TaskLocal static var boundary: (@Sendable (String) -> Void)?
    #endif

    @inline(__always)
    private func reached(_ name: @autoclosure () -> String) {
        #if DEBUG
        Self.boundary?(name())
        #endif
    }
    private let fm = FileManager.default
    static let state = "private/personal.json"
    private var intent: URL { home.appendingPathComponent("pending") }
    private var preparing: URL { home.appendingPathComponent("journal-preparing-v1") }
    private var finished: URL { home.appendingPathComponent("journal-finished-v1") }

    func locked<T>(_ body: () throws -> T) throws -> T {
        try FileTree.disjoint(home, root)
        try FileTree.ensure(home)
        let fd = open(home.appendingPathComponent("write.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ContentError(home.path, "无法打开资料库锁。请检查私人目录权限。") }
        defer { _ = close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw ContentError(home.path, "无法锁定资料库") }
        defer { _ = flock(fd, LOCK_UN) }
        try CloudRelocation.requireCurrent(root, home: home)
        try recover()
        return try body()
    }

    func history(_ id: UUID) -> URL {
        home.appendingPathComponent("history").appendingPathComponent(id.uuidString)
    }

    func load(_ id: UUID) throws -> Transaction {
        try readTransaction(id).record
    }

    func readTransaction(_ id: UUID) throws -> (record: Transaction, data: Data) {
        let folder = history(id)
        try FileTree.directory(folder)
        guard let bytes = try FileTree.value("transaction.json", root: folder) else {
            throw ContentError(folder.path, "找不到恢复点清单")
        }
        let tx = try JSONDecoder().decode(Transaction.self, from: bytes)
        guard tx.point.id == id else { throw ContentError(folder.path, "恢复点编号不符") }
        return (tx, bytes)
    }

    func resolve(_ path: String) throws -> (relative: String, root: URL) {
        if path.hasPrefix("loose/") { return (String(path.dropFirst(6)), root) }
        if path.hasPrefix("content/") { return (String(path.dropFirst(8)), root) }
        if path == Self.state || path.hasPrefix("private/trash/") || CloudPaths.isControl(path)
            || LearningArchive.validPath(path)
        {
            return (String(path.dropFirst(8)), home)
        }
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

    /// Preparation and rollback-only cleanup each have a single UUID marker.
    /// Its rename into / out of "pending" is atomic inside this directory.
    /// A crash before intent has made no writes to the library. After a
    /// rollback-only commit, only an app-created disposable record remains.
    /// Never infer this state from an old restore point's age or contents.
    private func cleanBoundary(_ marker: URL, assembling: Bool) throws {
        guard fm.fileExists(atPath: marker.path) else { return }
        guard let raw = try FileTree.value(marker.lastPathComponent, root: home),
            let id = UUID(uuidString: String(decoding: raw, as: UTF8.self)),
            Data(id.uuidString.utf8) == raw
        else {
            throw ContentError("恢复点", "事务标记无法识别。已保留原资料和暂存目录。")
        }
        let folder = history(id)
        try FileTree.directory(home.appendingPathComponent("history"))
        if fm.fileExists(atPath: folder.path) {
            try FileTree.directory(folder)
            let items = Set(try fm.contentsOfDirectory(atPath: folder.path))
            let allowed: Set<String> = [
                "before", "incoming", "stage", "state-after.json",
                "transaction.json", "constructing",
            ]
            let record = assembling ? nil : try? load(id)
            let owned =
                assembling
                ? try FileTree.value("constructing", root: folder) == raw
                : record?.rollbackOnly == true
            // Keep unknown material, external edits and rolled-back evidence.
            if (owned || items.isEmpty) && items.isSubset(of: allowed) {
                if record?.rollbackOnly == true {
                    for file in record?.installedDownloads ?? [] { file.release(in: home) }
                }
                try fm.removeItem(at: folder)
            }
        }
        try fm.removeItem(at: marker)
    }

    private func recover() throws {
        guard let pending = try FileTree.value("pending", root: home) else {
            try cleanBoundary(preparing, assembling: true)
            try cleanBoundary(finished, assembling: false)
            return
        }
        guard let id = UUID(uuidString: String(decoding: pending, as: UTF8.self)) else {
            throw ContentError(intent.path, "恢复日志损坏。原文件与恢复点已保留。")
        }
        let tx = try load(id)
        // A writer outside the app may have changed a file after the crash.
        // Save that third version separately before restoring the consistent snapshot.
        // Validate every preimage before the first rollback write, but do
        // not keep an entire interrupted import's contents in memory.
        var writes = [(Change, String?, FileMoment?)]()
        var streams = [(Change, DiskFile?, Stamp?)]()
        var keptExternal = false
        for change in tx.changes.reversed() {
            if change.streamed == true {
                let existing = try diskFile(change.path, cancellable: false)
                if existing?.sha256 == change.before
                    && (change.beforeTime == nil || existing?.stamp.moment == change.beforeTime)
                {
                    continue
                }
                if let existing,
                    existing.sha256 != change.after
                        || (change.afterTime != nil && existing.stamp.moment != change.afterTime)
                {
                    let saved = try FileTree.target(
                        "external/\(UUID())/" + change.path, root: history(id), create: true)
                    try existing.copy(to: saved, cancellable: false)
                }
                let prior = try originalFile(change, in: tx)
                streams.append((change, prior, existing?.stamp))
                continue
            }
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
            _ = try preimage(change, in: tx)
            writes.append((change, digest, stamp))
        }
        for (index, entry) in writes.enumerated() {
            let (change, expected, stamp) = entry
            try boundedFileWork {
                try install(
                    preimage(change, in: tx), at: change.path, time: change.beforeTime,
                    expecting: expected, priorTime: stamp, timeOnly: change.isTimeOnly)
            }
            reached("rollback-\(index)")
        }
        for (index, entry) in streams.enumerated() {
            let (change, prior, expected) = entry
            try installStream(prior, at: change.path, time: change.beforeTime, replacing: expected)
            reached("rollback-stream-\(index)")
        }
        try Data("rolled-back".utf8).write(to: history(id).appendingPathComponent("rollback"), options: .atomic)
        let extra = fm.fileExists(atPath: history(id).appendingPathComponent("external").path)
        var report = "上次「\(tx.point.title)」被中断，已恢复到操作前的版本。"
        if keptExternal { report += "另有原件在更改时间时发生变化，已保留外部修改。" }
        if extra { report += "发现额外修改，已保存到本次恢复点的 external 文件夹。请在「文件 → 查看恢复点」核对。" }
        try FileTree.write(Data(report.utf8), path: "recovery.txt", root: home)
        try fm.removeItem(at: intent)
        let stage = history(id).appendingPathComponent("stage")
        if fm.fileExists(atPath: stage.path), (try? FileTree.directory(stage)) != nil {
            try? fm.removeItem(at: stage)
        }
        reached("rolled-back")
    }

    @discardableResult
    func commit(
        title: String, before: Files, after: Files, alternate: Files = [:], times: FileMoments = [:],
        originalTimes: FileMoments = [:], streams: [String: StreamPatch] = [:],
        alternateStreams: [String: DiskFile] = [:], recordSync: Bool = true, residencyOnly: Bool = false,
        installedDownloads: [InstalledDownload] = [], appendOnlyReviews: Bool = false,
        mutationKind: CloudMutation.Kind? = nil, assetMoves: [String: String] = [:]
    ) throws -> RestorePoint? {
        var before = before, after = after
        if recordSync {
            try includeOutbox(
                before: &before, after: &after, streams: streams, times: times,
                kind: mutationKind, assetMoves: assetMoves)
        }
        reached("objects-ready")
        guard times.keys.allSatisfy({ after[$0] != nil || streams[$0]?.after != nil }) else {
            throw ContentError("时间线", "缺少对应文件的恢复记录，已停止写入")
        }
        let paths = Set(before.keys).union(after.keys).union(streams.keys).filter {
            streams[$0] != nil || before[$0] != after[$0] || (times[$0] != nil && times[$0] != originalTimes[$0])
        }.sorted()
        guard !paths.isEmpty else { return nil }
        let point = RestorePoint(id: UUID(), date: Date(), title: title)
        let folder = history(point.id)
        try FileTree.ensure(home.appendingPathComponent("history"))
        let temporaryOnly =
            appendOnlyReviews || (!recordSync && (residencyOnly || paths.allSatisfy(CloudPaths.isControl)))
        if appendOnlyReviews {
            guard !residencyOnly, streams.isEmpty, alternate.isEmpty, alternateStreams.isEmpty,
                paths.contains(Self.state), paths.allSatisfy({ $0 == Self.state || CloudPaths.isControl($0) })
            else {
                throw ContentError("复习记录", "无法核对需要保存的更改。")
            }
        }
        if residencyOnly {
            let original =
                paths.contains(CloudPaths.assets)
                && paths.allSatisfy {
                    CloudPaths.isControl($0) || ($0.hasPrefix("content/") && streams[$0] != nil)
                }
            let archived =
                paths.contains(Self.state) && paths.count == 2
                && paths.allSatisfy {
                    $0 == Self.state
                        || ($0.hasPrefix("private/trash/") && streams[$0]?.after != nil
                            && streams[$0]?.before == nil)
                }
            guard !recordSync, alternate.isEmpty, alternateStreams.isEmpty, original || archived else {
                throw ContentError("恢复点", "附件缓存事务包含未预期的更改")
            }
        } else if !installedDownloads.isEmpty {
            throw CloudTransportError.invalidObject
        }
        var changes = [Change]()
        var staged = [String: DiskFile]()
        let temporary = folder.appendingPathComponent("stage")
        defer { if fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) } }
        do {
            let marker = Data(point.id.uuidString.utf8)
            try FileTree.write(marker, path: preparing.lastPathComponent, root: home)
            try FileTree.ensure(folder)
            try FileTree.write(marker, path: "constructing", root: folder)
            reached("preparing")
            for path in paths {
                try Task.checkCancellation()
                if let stream = streams[path] {
                    let old = try diskFile(path)
                    guard old?.sha256 == (stream.before?.sha256 ?? before[path].map(Digest.of)),
                        originalTimes[path] == nil || old?.stamp.moment == originalTimes[path],
                        stream.before == nil || old?.stamp == stream.before?.stamp
                    else { throw ContentError(path, "原件已在其他窗口或外部修改，请重新扫描") }
                    if let old {
                        try old.copy(to: FileTree.target("before/" + path, root: folder, create: true))
                    }
                    let replacement: FileMoment?
                    if stream.immutableSource, let file = stream.after, !recordSync {
                        // Verified private Git objects are never written in
                        // place and remain pinned by the durable batch.
                        staged[path] = file
                        replacement = times[path] ?? FileMoment(date: point.date)
                    } else if let file = stream.after {
                        let url = try FileTree.target("stage/" + path, root: folder, create: true)
                        try file.copy(to: url)
                        staged[path] = try DiskFile(url, expected: file.sha256)
                        replacement = times[path] ?? file.stamp.moment
                    } else if let data = after[path] {
                        try FileTree.write(data, path: "stage/" + path, root: folder)
                        staged[path] = try DiskFile(
                            FileTree.target("stage/" + path, root: folder), expected: Digest.of(data))
                        replacement = times[path] ?? FileMoment(date: point.date)
                    } else {
                        replacement = nil
                    }
                    changes.append(
                        Change(
                            path: path, before: old?.sha256, after: staged[path]?.sha256,
                            beforeTime: old?.stamp.moment, afterTime: replacement, streamed: true))
                    continue
                }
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
            reached("preimages-ready")
            for (path, data) in alternate { try FileTree.write(data, path: "incoming/" + path, root: folder) }
            for (path, file) in alternateStreams {
                guard alternate[path] == nil else { throw CloudTransportError.invalidObject }
                try file.copy(to: FileTree.target("incoming/" + path, root: folder, create: true))
            }
            let originals =
                temporaryOnly
                ? nil
                : try OriginalUndo.changes(
                    before: before[CloudPaths.assets], after: after[CloudPaths.assets])
            let owner = originals == nil ? nil : try CloudFiles(home: home).binding()?.id
            let tx = Transaction(
                point: point, changes: changes, rollbackOnly: temporaryOnly ? true : nil,
                installedDownloads: installedDownloads.isEmpty ? nil : installedDownloads,
                owner: owner, originals: originals)
            if let state = after[Self.state] { try FileTree.write(state, path: "state-after.json", root: folder) }
            try FileTree.write(try JSONEncoder().encode(tx), path: "transaction.json", root: folder)
            reached("manifest-ready")
            try Task.checkCancellation()
            try fm.moveItem(at: preparing, to: intent)
            reached("intent-ready")
            try FileTree.write(nil, path: "constructing", root: folder)
            for (index, change) in changes.enumerated() {
                if index == failAfter { throw TestInterruption.crash }
                reached("install-\(index)")
                if change.streamed == true {
                    let prior = try diskFile(change.path, cancellable: false)
                    guard prior?.sha256 == change.before, prior?.stamp.moment == change.beforeTime else {
                        throw ContentError(change.path, "原件在写入前已改变")
                    }
                    try installStream(
                        staged[change.path], at: change.path, time: change.afterTime, replacing: prior?.stamp)
                    continue
                }
                try install(
                    after[change.path], at: change.path, time: change.afterTime, expecting: change.before,
                    priorTime: change.beforeTime, timeOnly: change.isTimeOnly)
            }
            reached("writes-ready")
            if failAfter == changes.count { throw TestInterruption.crash }
            if fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) }
            if temporaryOnly {
                try fm.moveItem(at: intent, to: finished)
                reached("committed")
                // A failed cleanup after this point is not a failed save.
                // The next holder of write.lock will resume it before work.
                try? cleanBoundary(finished, assembling: false)
                return nil
            }
            try fm.removeItem(at: intent)
            reached("committed")
            return point
        } catch TestInterruption.crash {
            throw TestInterruption.crash  // Simulate immediate process death with the intent still on disk.
        } catch {
            try recover()
            throw error
        }
    }
}
