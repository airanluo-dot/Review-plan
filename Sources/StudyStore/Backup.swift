import Foundation
import StudyCore

#if os(macOS)
import Darwin
#endif

/// Encrypted jobs have to supply a credential. Unlock failure must never turn
/// an encrypted job into an ordinary, readable export.
public enum BackupProtection: Sendable {
    case unencrypted
    case password(String)
}

private struct BackupManifest: Codable {
    let version: Int
    let created: Date
    let checksums: [String: String]
    var missingOriginalTimes: TimeProvenance?
    /// Optional v1 extension. Never serialize CloudAssets itself: it carries
    /// device settings and transfer/cache state unrelated to the original.
    var originals: [ArchivedOriginal]?
    var originalsDigest: String?
}

/// v1 uses the hash of the original bytes for every entry, regardless of
/// whether it fits in a content Data value or must be copied as a stream.
struct BackupInventory {
    var files = Files()
    var streams = [String: DiskFile]()
    var paths: Set<String> { Set(files.keys).union(streams.keys) }

    var checksums: [String: String] {
        files.mapValues(Digest.of).merging(streams.mapValues(\.sha256)) { first, _ in first }
    }

    func verify(_ expected: [String: String]) throws {
        let hashes = checksums
        guard hashes.count == files.count + streams.count, hashes.count == expected.count,
            hashes.allSatisfy({ path, hash in
                guard let index = expected.index(forKey: path) else { return false }
                return expected[index].key.utf8.elementsEqual(path.utf8) && expected[index].value == hash
            })
        else { throw ContentError("备份", "备份校验失败。未替换现有资料，请换用其他备份。") }
    }

    func verifyTrash(_ personal: Personal) throws {
        for entry in personal.trash {
            for original in entry.archive?.originals ?? [] {
                let path = entry.privatePath(original.path)
                try original.verify(data: files[path], stream: streams[path])
            }
        }
    }

    /// Require a one-to-one correspondence between the optional private
    /// inventory and the actual catalog. An old v1 archive lacks both fields.
    fileprivate func restoredAssets(
        manifest: BackupManifest, catalog: Catalog, personal: Personal, dates: FileMoments,
        exactDates: Bool, prior: CloudAssets, options: SyncOptions, unbound: Bool
    ) throws -> CloudAssets {
        let invalid = ContentError("备份", "原件编号、所属课次、内容或时间与备份不符，已保留当前资料。")
        var indexed = [String: ArchivedOriginal]()
        var seen = Set<UUID>()
        if let originals = manifest.originals {
            guard try Digest.of(VaultWire.encode(originals)) == manifest.originalsDigest else { throw invalid }
            for original in originals {
                guard indexed.updateValue(original, forKey: original.path) == nil,
                    seen.insert(original.item.id).inserted, catalog.identities[original.item.id] == nil,
                    personal.detachedAttachmentTimes?[original.item.id] == nil,
                    personal.reviewEvents[original.item.id] == nil,
                    personal.roles?[original.item.id].map({ $0 == "attachment" }) ?? true
                else {
                    throw invalid
                }
            }
        } else if manifest.originalsDigest != nil {
            throw invalid
        }
        var result = CloudAssets()
        let established = try prior.byKey()
        for lesson in catalog.lessons {
            for path in lesson.attachments {
                try Task.checkCancellation()
                let relative = String(path.dropFirst(lesson.path.count + 1))
                let key = CloudAsset.key(lesson.id, relative)
                let unknown = manifest.missingOriginalTimes?.unknown[key] != nil
                guard let time = dates["content/" + path] else { throw invalid }
                let moment = unknown ? nil : time
                var restored: CloudAsset
                if manifest.originals != nil {
                    guard let original = indexed.removeValue(forKey: path), original.lesson == lesson.id,
                        original.path.utf8.elementsEqual(path.utf8),
                        original.item.relativePath.utf8.elementsEqual(relative.utf8),
                        !exactDates || original.time == moment
                    else { throw invalid }
                    try original.verify(data: files[path], stream: streams[path])
                    restored = original.asset(at: path, online: false)
                } else {
                    // A legacy backup cannot prove a path belongs to an absent
                    // UUID. Only an unchanged *active* version can be reused.
                    let digest = streams[path]?.sha256 ?? files[path].map(Digest.of)
                    let same = established[key].flatMap { $0.attachment.contentHash.hex == digest ? $0 : nil }
                    restored = try CloudAsset.localVersion(
                        lesson: lesson.id, path: path, data: files[path], stream: streams[path],
                        options: options, moment: moment, prior: same)
                    if same == nil && unbound { restored.pendingStorageChoice = true }
                    try ArchivedOriginal(restored).verify(data: files[path], stream: streams[path])
                }
                restored.moment = moment
                guard result.items.updateValue(restored, forKey: restored.id) == nil else { throw invalid }
            }
        }
        guard indexed.isEmpty else { throw invalid }
        _ = try result.byKey()
        return result
    }

    func write(to folder: URL, times: FileMoments, privateArchive: Bool) throws {
        let space = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
        let size =
            streams.values.reduce(Int64(0)) { $0 + $1.size } + files.values.reduce(0) { $0 + Int64($1.count) }
        if let available = (space[.systemFreeSize] as? NSNumber)?.int64Value, available < size {
            throw CloudTransportError.disk
        }
        try FileTree.writeNew(files, to: folder, times: times)
        for (path, file) in streams {
            try Task.checkCancellation()
            let destination = try FileTree.target(path, root: folder, create: true)
            try file.copy(to: destination, time: times[path])
        }
        let saved = try FileTree.list(folder, includeAll: privateArchive, streaming: true)
        guard saved.loose.isEmpty else { throw ContentError("资料包", "导出后发现无法归类的资料。") }
        try BackupInventory(files: saved.files, streams: saved.streams).verify(checksums)
    }
}

public struct RestorePlan: Identifiable, Sendable {
    public var looseCount: Int { loose.count }
    public var personalTimeCount: Int { personal.eventTimes?.count ?? 0 }
    public var reviewCount: Int { personal.reviewEvents.count }
    public var retainedReviews: Int { oldState.reviewEvents.keys.filter { personal.reviewEvents[$0] == nil }.count }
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
    let libraryScope: LibraryScope
    let current: Files
    let oldState: Personal
    let priorLearningFiles: Files
    let incomingLearning: LearningBackup?
    let content: Files
    let personal: Personal
    let loose: Files
    let trashFiles: Files
    let times: FileMoments
    let priorStamps: [String: Stamp]
    let priorTrashTimes: FileMoments
    let priorOnline: [String: String]
    let priorProvenance: TimeProvenance
    let priorAssets: CloudAssets
    let priorBinding: UUID?
    let restoredAssets: CloudAssets
    let provenance: TimeProvenance
    let contentStreams: [String: DiskFile]
    let trashStreams: [String: DiskFile]
    let archive: URL
    let archiveStamps: [String: Stamp]
    let selection: ImportSelection
    let extraction: BackupExtraction?
}

extension Library {
    private func trashFiles(_ state: Personal) throws -> BackupInventory {
        var inventory = BackupInventory()
        for item in state.trash {
            for (key, hash) in item.files {
                try Task.checkCancellation()
                let path = "private/trash/\(item.id)/" + key
                let file = try FileTree.target(String(path.dropFirst(8)), root: home)
                let stamp = try Stamp.inspect(file)
                if ImportBatch.stream(path, size: stamp.size, importing: false, archive: true) {
                    let original = try DiskFile(file, expected: hash)
                    try original.validateAttachment(path: key)
                    inventory.streams[path] = original
                } else {
                    guard let data = try journal.current(path), Digest.of(data) == hash else {
                        throw ContentError(key, "回收站内容损坏，无法完整备份")
                    }
                    inventory.files[path] = data
                }
            }
        }
        return inventory
    }

    /// Stable IDs are part of a private backup even before first connection.
    /// Persist newly assigned IDs locally so repeated backups remain consistent.
    private func backupOriginals(_ current: Snapshot) throws -> [ArchivedOriginal] {
        let baseline = try cloud.assets()
        let binding = try cloud.binding()
        let options = binding?.options ?? .init()
        let indexed = try baseline.byKey()
        var table = baseline
        var versions = [ArchivedOriginal]()
        var seen = Set<UUID>()
        for lesson in current.catalog.lessons {
            for path in lesson.attachments {
                try Task.checkCancellation()
                let item = try archiveIdentity(
                    lesson: lesson.id, path: path, indexed: indexed, options: options, unbound: binding == nil)
                guard seen.insert(item.id).inserted, current.catalog.identities[item.id] == nil,
                    current.personal.detachedAttachmentTimes?[item.id] == nil
                else {
                    throw ContentError(path, "原件编号与其他资料冲突，未生成不完整的私人备份。")
                }
                versions.append(try archivedVersion(item, current: current))
                if table.items[item.id] == nil { table.items[item.id] = item }
            }
        }
        if let missing = indexed.values.first(where: { !seen.contains($0.id) }) {
            throw SyncIssue.missing(missing.path)
        }
        if baseline != table {
            let prior = try cloud.bytes(CloudPaths.assets).map { [CloudPaths.assets: $0] } ?? [:]
            _ = try journal.commit(
                title: "为私人备份登记原件编号", before: prior,
                after: [CloudPaths.assets: CloudFiles.encode(table)], recordSync: false)
        }
        return versions.sorted { $0.item.id.uuidString < $1.item.id.uuidString }
    }

    /// Destination must be new. Assemble a sibling first, verify it, then rename.
    public func export(to destination: URL, includePersonal: Bool) throws {
        _ = try writeArchive(to: destination, includePersonal: includePersonal, protection: .unencrypted)
    }

    public func exportBackup(
        to destination: URL, protection: BackupProtection,
        validateBoard: @Sendable (Data) throws -> Void = { _ in }
    ) throws {
        _ = try writeArchive(
            to: destination, includePersonal: true, protection: protection, validateBoard: validateBoard)
    }

    /// The revision excludes only the creation time. Compute it from exactly
    /// the snapshot being exported so a concurrent edit is never marked saved.
    func writeArchive(
        to destination: URL, includePersonal: Bool, protection: BackupProtection,
        skipping revision: String? = nil, validateBoard: @Sendable (Data) throws -> Void = { _ in }
    ) throws -> String? {
        try FileTree.disjoint(destination, root)
        try FileTree.disjoint(destination, home)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw ContentError(destination.path, "请使用新名称，已有文件不会覆盖")
        }
        if case .password(let password) = protection, !(1...4096).contains(password.utf8.count) {
            throw BackupCipher.rejected
        }
        let parent = destination.deletingLastPathComponent()
        if includePersonal { try BackupLocation.check(parent) }
        let parentID = try CloudRelocation.directoryID(parent)
        let (output, times, version) = try journal.locked { () -> (BackupInventory, FileMoments, String) in
            let current = try reload(rebuild: true)
            let required =
                tree.virtual.keys.sorted()
                + (includePersonal
                    ? current.personal.pendingTrashDownloads.map(\.originalPath) : [])
            guard required.isEmpty else { throw SyncIssue.waitingForDownload(required) }
            for lesson in current.catalog.lessons {
                for path in lesson.attachments {
                    if let bytes = tree.files[path], bytes.count < 1024,
                        bytes.starts(with: "version https://git-lfs.github.com/spec/".utf8)
                    {
                        throw CloudTransportError.invalidPointer
                    }
                }
            }
            if !includePersonal {
                let inventory = BackupInventory(files: tree.files, streams: tree.streams)
                return (inventory, tree.stamps.mapValues(\.moment), "")
            }
            for board in current.personal.boards.values { try validateBoard(board) }
            for copy in current.personal.boardCopies { try validateBoard(copy.data) }
            var backup = try trashFiles(current.personal)
            try backup.verifyTrash(current.personal)
            try LearningBackup(current, journal: journal).append(to: &backup)
            let originals = try backupOriginals(current)
            var dates = FileMoments()
            for name in backup.paths { dates[name] = try journal.moment(name) }
            for (path, data) in tree.loose {
                backup.files["loose/" + path] = data
                dates["loose/" + path] = tree.stamps[path]?.moment
            }
            for (path, data) in tree.files {
                backup.files["content/" + path] = data
                dates["content/" + path] = tree.stamps[path]?.moment
            }
            for (path, file) in tree.streams {
                backup.streams["content/" + path] = file
                dates["content/" + path] = file.stamp.moment
            }
            guard dates.count == backup.paths.count, dates.values.allSatisfy(\.isValid) else {
                throw ContentError(destination.path, "文件时间已改变或超出范围，请重新检查")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            backup.files["private/file-times.json"] = try encoder.encode(dates)
            backup.files[Journal.state] = try current.personal.encoded()
            let provenance = try TimeProvenance.forBackup(tree: tree, snapshot: current)
            let manifest = BackupManifest(
                version: 1, created: Date(), checksums: backup.checksums,
                missingOriginalTimes: provenance.unknown.isEmpty ? nil : provenance,
                originals: originals, originalsDigest: try Digest.of(VaultWire.encode(originals)))
            let stable = BackupManifest(
                version: manifest.version, created: .distantPast, checksums: manifest.checksums,
                missingOriginalTimes: manifest.missingOriginalTimes,
                originals: manifest.originals, originalsDigest: manifest.originalsDigest)
            backup.files["backup.json"] = try encoder.encode(manifest)
            return (backup, dates, try Digest.of(encoder.encode(stable)))
        }
        if revision == version { return nil }
        let directory = parent.appendingPathComponent(".review-\(UUID())")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let identity = try CloudRelocation.directoryID(directory)
        defer {
            if (try? CloudRelocation.directoryID(directory)) == identity {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let temp: URL
        switch protection {
        case .unencrypted:
            temp = directory
            try output.write(to: directory, times: times, privateArchive: includePersonal)
        case .password(let password):
            temp = directory.appendingPathComponent("payload")
            try EncryptedBackup.seal(output, password: password, to: temp)
        }
        try Task.checkCancellation()
        if includePersonal { try BackupLocation.check(parent) }
        guard try CloudRelocation.directoryID(parent) == parentID,
            try CloudRelocation.directoryID(directory) == identity
        else { throw SyncIssue.changed }
        #if os(macOS)
        guard renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ContentError("备份", "无法提交副本，请检查名称、磁盘及目录权限。原有文件未覆盖。")
        }
        #else
        try FileManager.default.moveItem(at: temp, to: destination)
        #endif
        return version
    }

    public func previewRestore(from source: URL, password: String? = nil) throws -> RestorePlan {
        let selection = ImportSelection([source])
        try FileTree.disjoint(source, root)
        try FileTree.disjoint(source, home)
        let extraction = try password.map { try BackupExtraction(source: source, password: $0) }
        let backup = extraction?.url ?? source
        let (now, priorTrashTimes, priorProvenance, priorAssets, binding) = try journal.locked {
            () -> (Snapshot, FileMoments, TimeProvenance, CloudAssets, CloudBinding?) in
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
            return try (now, trashTimes, cloud.provenance(), cloud.assets(), cloud.binding())
        }
        let archive = try FileTree.list(backup, includeAll: true, streaming: true)
        var material = BackupInventory(files: archive.files, streams: archive.streams)
        guard let descriptor = material.files.removeValue(forKey: "backup.json") else {
            throw ContentError(backup.path, "请选择完整私人备份")
        }
        try VaultWire.checkedJSON(descriptor, maximumValues: descriptor.count)
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: descriptor)
        guard manifest.version == 1 else { throw ContentError(backup.path, "不支持此备份版本。") }
        try material.verify(manifest.checksums)
        guard let state = material.files.removeValue(forKey: Journal.state) else {
            throw ContentError(backup.path, "缺少个人记录，无法恢复此备份。")
        }
        let dates: FileMoments
        let exactDates = material.files["private/file-times.json"] != nil
        if let data = material.files.removeValue(forKey: "private/file-times.json") {
            try VaultWire.checkedJSON(data, maximumValues: data.count)
            dates = try JSONDecoder().decode(FileMoments.self, from: data)
            guard Set(dates.keys) == material.paths, dates.values.allSatisfy(\.isValid) else {
                throw ContentError(backup.path, "备份中的文件时间损坏或缺失")
            }
        } else {
            // Older v1 backups carried timestamps only on the archived filesystem.
            let paths = material.paths
            dates = archive.stamps.filter { paths.contains($0.key) }.mapValues(\.moment)
        }
        let personal = try Personal.decode(state)
        guard personal.pendingTrashDownloads.isEmpty else {
            throw ContentError("回收站", "这份备份缺少尚在云端的原件，无法完整恢复。")
        }
        var trash = BackupInventory()
        for item in personal.trash {
            for (key, hash) in item.files {
                let path = "private/trash/\(item.id)/" + key
                if let original = material.streams.removeValue(forKey: path), original.sha256 == hash {
                    trash.streams[path] = original
                } else if let data = material.files.removeValue(forKey: path), Digest.of(data) == hash {
                    trash.files[path] = data
                } else {
                    throw ContentError(path, "备份中的回收站内容损坏")
                }
            }
        }
        try trash.verifyTrash(personal)
        let learning = try LearningBackup(reading: &material)
        if now.learningIssue != nil, learning != nil { throw LearningArchive.invalid }
        var content = BackupInventory()
        var loose = Files()
        for (path, data) in material.files {
            if path.hasPrefix("loose/") {
                let raw = String(path.dropFirst(6))
                try ContentPath.validate(raw)
                guard try FileTree.isLoose(raw, data: data) else { throw ContentError(raw, "散件格式不正确") }
                loose[raw] = data
                continue
            }
            guard path.hasPrefix("content/") else { throw ContentError(path, "未知的私人备份条目") }
            content.files[String(path.dropFirst(8))] = data
        }
        for (path, stream) in material.streams {
            guard path.hasPrefix("content/") else { throw ContentError(path, "备份原件不在课次或回收站内。") }
            content.streams[String(path.dropFirst(8))] = stream
        }
        let all = try content.files.merging(loose) { _, _ in throw ContentError("", "散件和受管资料重名") }
        let logical = Set(content.streams.keys)
        try ContentPath.validateFiles(all, logicalAttachments: logical)
        let catalog = try Catalog(files: content.files, logicalAttachments: logical)
        var merged = personal
        try merged.mergeReviewEvents(now.personal.reviewEvents.values)
        try merged.checkRoles(in: catalog)
        let restoredProvenance = manifest.missingOriginalTimes ?? TimeProvenance()
        if !restoredProvenance.unknown.isEmpty {
            let originals = catalog.lessons.flatMap(\.attachments)
            var revisions = [String: String]()
            for path in originals {
                revisions[path] = content.streams[path]?.sha256 ?? content.files[path].map(Digest.of)
            }
            let matching = try restoredProvenance.unresolved(
                catalog, tree: Tree(files: content.files), revisions: revisions)
            guard matching.count == restoredProvenance.unknown.count else {
                throw ContentError("备份", "原始时间的来源信息与备份文件不符。未替换本机内容。")
            }
        }
        let originals = try content.restoredAssets(
            manifest: manifest, catalog: catalog, personal: merged, dates: dates,
            exactDates: exactDates, prior: priorAssets, options: binding?.options ?? .init(),
            unbound: binding == nil)
        try (learning?.archive ?? now.learningArchive).checkOwnership(
            in: catalog, personal: merged, assets: originals)
        let retimed = loose.reduce(into: 0) { count, entry in
            let (path, data) = entry
            if tree.loose[path] == data, tree.stamps[path]?.moment != dates["loose/" + path] { count += 1 }
        }
        let pending = tree.virtual.compactMap { path, asset -> String? in
            guard manifest.originals != nil, let restored = originals.items[asset.id],
                restored.attachment.contentHash.hex == asset.attachment.contentHash.hex
            else { return path }
            return nil
        }
        if !pending.isEmpty { throw SyncIssue.waitingForDownload(pending.sorted()) }
        return RestorePlan(
            retimedOriginals: retimed, date: manifest.created, existingLessons: now.catalog.lessons.count,
            restoredLessons: catalog.lessons.count, entries: personal.entries.count,
            boards: personal.boards.count, trash: personal.trash.count,
            boardData: Array(personal.boards.values) + personal.boardCopies.map(\.data),
            root: root, libraryScope: now.libraryScope, current: tree.files, oldState: now.personal,
            priorLearningFiles: now.learningArchive.files, incomingLearning: learning, content: content.files,
            personal: personal, loose: loose, trashFiles: trash.files, times: dates, priorStamps: tree.stamps,
            priorTrashTimes: priorTrashTimes, priorOnline: tree.virtual.mapValues(\.attachment.contentHash.hex),
            priorProvenance: priorProvenance, priorAssets: priorAssets, priorBinding: binding?.id,
            restoredAssets: originals, provenance: restoredProvenance,
            contentStreams: content.streams, trashStreams: trash.streams, archive: backup,
            archiveStamps: archive.stamps, selection: selection, extraction: extraction)
    }

    public func restore(_ plan: RestorePlan) throws -> Snapshot {
        defer { withExtendedLifetime(plan) {} }
        return try mutate("恢复完整私人备份") { current, copy in
            guard current.libraryScope == plan.libraryScope, plan.current == tree.files,
                tree.matchesStamps(plan.priorStamps), current.personal == plan.oldState,
                plan.incomingLearning == nil
                    || (current.learningIssue == nil && current.learningArchive.files == plan.priorLearningFiles),
                try cloud.provenance() == plan.priorProvenance, try cloud.assets() == plan.priorAssets,
                try cloud.binding()?.id == plan.priorBinding,
                tree.virtual.mapValues(\.attachment.contentHash.hex) == plan.priorOnline
            else {
                throw ContentError(root.path, "预览后资料或个人记录已更新，请重新预览")
            }
            try plan.extraction?.checkSource()
            guard try FileTree.matchesGeneration(plan.archive, expected: plan.archiveStamps, privateArchive: true)
            else {
                throw ContentError("备份", "预览后备份已更新，请重新检查。")
            }
            copy.mutationKind = .restore
            copy.files = plan.content
            copy.streams = plan.contentStreams
            copy.times = plan.times
            // Preserve an existing inode when the bytes and file time match.
            for (path, file) in plan.contentStreams {
                let key = "content/" + path
                if let old = tree.streams[path], old.sha256 == file.sha256, old.stamp.moment == plan.times[key] {
                    copy.streams[path] = old
                    copy.times[key] = nil
                }
            }
            copy.expectedTimes = plan.priorTrashTimes
            let oldTrash = try trashFiles(current.personal)
            copy.extraBefore = oldTrash.files
            copy.extraAfter = plan.trashFiles
            try plan.incomingLearning?.restore(replacing: current, journal: journal, into: &copy)
            var assets = plan.priorAssets
            for (id, item) in plan.priorAssets.items where !item.removed {
                let restored = plan.restoredAssets.items[id]
                if restored?.path != item.path || restored?.attachment != item.attachment
                    || restored?.lessonID != item.lessonID || restored?.moment != item.moment || !item.isLocal
                {
                    try verifyRemoval(item)
                }
                assets.items[id]?.removed = true
            }
            for (id, var item) in plan.restoredAssets.items {
                if let active = plan.priorAssets.items[id], !active.removed {
                    if active.path == item.path && active.attachment == item.attachment && active.blob == item.blob
                        && active.lessonID == item.lessonID && active.moment == item.moment && active.isLocal
                        && active.pendingStorageChoice == item.pendingStorageChoice
                    {
                        item = active
                    } else {
                        // Pins and access metadata belong only to this device.
                        item.pinned = active.pinned
                        item.lastAccess = active.lastAccess
                        if item.key != active.key { copy.assetMoves[active.key] = item.key }
                    }
                }
                assets.items[id] = item
            }
            if assets != plan.priorAssets {
                _ = try assets.byKey()
                copy.extraBefore[CloudPaths.assets] = try cloud.bytes(CloudPaths.assets)
                copy.extraAfter[CloudPaths.assets] = try CloudFiles.encode(assets)
            }
            copy.incomingWithoutTimes.formUnion(plan.provenance.unknown.keys)
            if plan.priorProvenance != plan.provenance {
                copy.extraBefore[CloudPaths.provenance] = try cloud.bytes(CloudPaths.provenance)
                copy.extraAfter[CloudPaths.provenance] = try plan.provenance.data()
            }
            for path in Set(oldTrash.streams.keys).union(plan.trashStreams.keys) {
                let old = oldTrash.streams[path]
                let new = plan.trashStreams[path]
                if let old, old.stamp.moment != plan.priorTrashTimes[path] {
                    throw ContentError(path, "预览后回收站原件时间已更改，请重新检查。")
                }
                if let old, old.sha256 == new?.sha256, old.stamp.moment == plan.times[path] {
                    copy.times[path] = nil
                } else {
                    copy.streamPatches[path] = StreamPatch(before: old, after: new)
                }
            }
            for (path, data) in plan.loose {
                let key = "loose/" + path
                if let raw = tree.loose[path] {
                    guard raw == data else { throw ContentError(path, "已有不同的散件，恢复不会覆盖原件") }
                    // Even identical bytes may need a timestamp-only transaction.
                    copy.extraBefore[key] = raw
                } else {
                    guard tree.files[path] == nil, tree.streams[path] == nil, tree.virtual[path] == nil else {
                        throw ContentError(path, "散件与现有课程文件重名")
                    }
                }
                copy.extraAfter[key] = data
            }
            copy.personal = plan.personal
        }
    }
}
