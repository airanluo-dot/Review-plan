import Foundation
import StudyCore

#if os(macOS)
import Darwin
#else
import Glibc
#endif

public enum BackupLocation {
    /// Also check the app's registered library roots before calling this.
    /// A selected folder may have moved under a repository since selection.
    public static func check(_ folder: URL) throws {
        let invalid = ContentError("备份位置", "请选择独立的本机目录或受保护的外接磁盘，避开资料库、同步目录和源码仓库。")
        guard folder.isFileURL, (folder.host ?? "").isEmpty, folder.query == nil, folder.fragment == nil else {
            throw invalid
        }
        try FileTree.directory(folder)
        #if os(macOS)
        guard !FileManager.default.isUbiquitousItem(at: folder) else { throw invalid }
        #endif
        var parent = folder.standardizedFileURL.resolvingSymlinksInPath()
        let markers = [".git", ".svn", ".hg", "reviewplan-vault.json", "backup.json", ContentPath.metadata]
        while parent.path != "/" && !parent.path.isEmpty {
            let name = parent.lastPathComponent.lowercased()
            if name.hasSuffix(".reviewbackup") || name.hasPrefix("onedrive")
                || ["cloudstorage", "mobile documents", "dropbox", "google drive", "icloud drive"].contains(name)
                || markers.contains(where: {
                    FileManager.default.fileExists(atPath: parent.appendingPathComponent($0).path)
                })
            {
                throw invalid
            }
            let next = parent.deletingLastPathComponent()
            guard next.path != parent.path else { throw invalid }
            parent = next
        }
    }
}

public enum BackupFrequency: String, Codable, Sendable, CaseIterable {
    case sixHours, daily, weekly

    public func next(after date: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .sixHours: return date.addingTimeInterval(6 * 3600)
        case .daily, .weekly:
            let days = self == .daily ? 1 : 7
            return calendar.date(byAdding: .day, value: days, to: date)
                ?? date.addingTimeInterval(TimeInterval(days * 86400))
        }
    }
}

/// The settings contain dates only. File ownership receipts remain in the
/// private library directory and are not part of a portable archive.
public struct BackupStatus: Codable, Equatable, Sendable {
    public let checked: Date
    public let succeeded: Date
    public let unchanged: Bool
    public let retainedModifiedCopies: Int
}

private struct BackupReceipt: Codable {
    let id: UUID
    let date: Date
    let location: String
    let revision: String
    let protection: UUID
    let encrypted: Bool
    let stamp: String

    static func url(in parent: URL, id: UUID, date: Date) -> URL {
        let time = date.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        return parent.appendingPathComponent("ReviewPlan 自动备份 \(time) \(id).reviewbackup")
    }

    func url(in parent: URL) -> URL { Self.url(in: parent, id: id, date: date) }

    /// Never delete a manual backup, a renamed replacement, a symlink, or a
    /// directory into which a user has placed additional files.
    static func fingerprint(_ url: URL) throws -> String {
        var all = [String: Stamp]()
        func visit(_ file: URL, relative: String) throws {
            try Task.checkCancellation()
            let stamp = try Stamp.inspect(file, allowingDirectory: true)
            guard all.count <= ContentPath.maxFiles * 6, all.updateValue(stamp, forKey: relative) == nil else {
                throw SyncIssue.changed
            }
            if stamp.isDirectory {
                for child in try FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil)
                {
                    let path = relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent
                    try ContentPath.validate(path, internalPath: true)
                    try visit(child, relative: path)
                }
            }
        }
        try visit(url, relative: "")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try Digest.of(encoder.encode(all))
    }

    func matches(_ parent: URL) -> Bool {
        (try? Self.fingerprint(url(in: parent))) == stamp
    }
}

private struct BackupLedger: Codable {
    var version = 1
    var copies: [BackupReceipt] = []
}

extension Library {
    /// Check a missed interval once on launch. A stable content revision still
    /// gets a fresh archive when the latest copy is gone or the key changed.
    public func automaticBackup(
        in folder: URL, retaining count: Int, protection: BackupProtection, protectionID: UUID,
        force: Bool = false, now: Date = .now, validateBoard: @Sendable (Data) throws -> Void = { _ in }
    ) throws -> BackupStatus {
        guard (1...90).contains(count), EventClock.valid(now) else { throw BackupCipher.invalid }
        try BackupLocation.check(folder)
        let location = try CloudRelocation.directoryID(folder)
        try FileTree.ensure(home)
        let lock = open(home.appendingPathComponent("backup.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw CloudTransportError.disk }
        defer { _ = close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw ContentError("备份", "另一个窗口正在备份这个资料库，请稍后重试。")
        }
        let ledger = "backup-history.json"
        let previous = try FileTree.value(ledger, root: home)
        let history = try previous.map { try JSONDecoder().decode(BackupLedger.self, from: $0) } ?? BackupLedger()
        guard history.version == 1 else { throw BackupCipher.invalid }
        let encrypted: Bool
        switch protection {
        case .password: encrypted = true
        case .unencrypted: encrypted = false
        }
        let eligible = history.copies.filter { $0.location == location }
        let latest = eligible.last
        var skip: String?
        if !force, let latest, latest.protection == protectionID, latest.encrypted == encrypted,
            latest.matches(folder)
        {
            skip = latest.revision
        }
        let id = UUID()
        let output = BackupReceipt.url(in: folder, id: id, date: now)
        let revision = try writeArchive(
            to: output, includePersonal: true, protection: protection, skipping: skip, validateBoard: validateBoard)
        guard try CloudRelocation.directoryID(folder) == location else { throw SyncIssue.changed }
        guard let revision else {
            guard let latest, latest.matches(folder) else { throw SyncIssue.changed }
            return BackupStatus(checked: now, succeeded: latest.date, unchanged: true, retainedModifiedCopies: 0)
        }
        let created = BackupReceipt(
            id: id, date: now, location: location, revision: revision, protection: protectionID,
            encrypted: encrypted, stamp: try BackupReceipt.fingerprint(output))
        let all = eligible + [created]
        let saved = history.copies.filter { $0.location != location } + all.suffix(count)
        // A failed/cancelled build or failed history write cannot prune the
        // previous good copy. Only recorded copies at THIS destination qualify.
        try Task.checkCancellation()
        guard try FileTree.value(ledger, root: home) == previous else { throw SyncIssue.changed }
        try FileTree.write(JSONEncoder().encode(BackupLedger(copies: saved)), path: ledger, root: home)
        var retained = 0
        for old in all.dropLast(count) {
            do {
                try Task.checkCancellation()
                try BackupLocation.check(folder)
                guard try CloudRelocation.directoryID(folder) == location, created.matches(folder),
                    old.matches(folder)
                else { throw SyncIssue.changed }
                try FileManager.default.removeItem(at: old.url(in: folder))
            } catch { retained += 1 }
        }
        return BackupStatus(checked: now, succeeded: now, unchanged: false, retainedModifiedCopies: retained)
    }
}

/// Validate against a completely independent, empty destination. A live user
/// library, its account, and its sync queue do not participate in this check.
public struct BackupVerification: Sendable {
    public let date: Date
    public let lessons: Int
    public let originals: Int
    public let records: Int
    public let reviews: Int
    public let boards: Int

    public static func check(
        _ source: URL, password: String? = nil, validateBoard: @Sendable (Data) throws -> Void = { _ in }
    ) async throws -> Self {
        let scratch = try BackupScratch()
        defer { withExtendedLifetime(scratch) {} }
        let base = scratch.data
        let root = base.appendingPathComponent("Content")
        try FileTree.ensure(root)
        let target = Library(root: root, home: base.appendingPathComponent("Private"))
        let plan = try await target.previewRestore(from: source, password: password)
        for data in plan.boardData { try validateBoard(data) }
        try plan.extraction?.checkSource()
        guard try FileTree.matchesGeneration(plan.archive, expected: plan.archiveStamps, privateArchive: true)
        else {
            throw SyncIssue.changed
        }
        return Self(
            date: plan.date, lessons: plan.restoredLessons, originals: plan.restoredAssets.items.count,
            records: plan.entries, reviews: plan.reviewCount, boards: plan.boards)
    }
}
