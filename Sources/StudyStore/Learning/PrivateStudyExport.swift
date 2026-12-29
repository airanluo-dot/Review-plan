import Foundation
import StudyCore

#if os(macOS)
import Darwin
#endif

/// Export a user-requested plaintext copy to a new file in a verified local
/// folder. App callers also check registered (including closed) libraries.
public struct PrivateStudyExport: Sendable {
    private let folder: URL
    private let excluded: [URL]
    private let original: Stamp

    public init(folder: URL, excluding roots: [URL]) throws {
        try Self.check(folder, excluding: roots)
        self.folder = folder
        self.excluded = roots
        self.original = try Stamp.inspect(folder, allowingDirectory: true)
    }

    private static func check(_ folder: URL, excluding roots: [URL]) throws {
        try BackupLocation.check(folder)
        let target = ContentPath.key(folder.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
        for root in roots {
            let protected = ContentPath.key(root.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
            guard !target.hasPrefix(protected) else {
                throw ContentError("私人导出", "请选择资料库和私人记录目录之外的文件夹。")
            }
        }
    }

    private func recheck() throws {
        try Self.check(folder, excluding: excluded)
        let observed = try Stamp.inspect(folder, allowingDirectory: true)
        guard observed.isDirectory, original.inode == observed.inode, original.device == observed.device else {
            throw ContentError("私人导出", "所选目录已变化，请重新选择。")
        }
    }

    @discardableResult
    public func write(_ data: Data, name: String) throws -> URL {
        guard !name.contains("/"), !name.hasPrefix("."), !name.isEmpty, !data.isEmpty,
            data.count <= ContentPath.maxFile
        else { throw ContentError("私人导出", "文件名无效、文件为空或超过 128 MiB。") }
        return try publish(name: name) { temporary in
            try data.write(to: temporary, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard try FileTree.readFile(temporary, limit: data.count) == data else {
                throw ContentError("私人导出", "导出内容未通过回读校验。")
            }
        }
    }

    /// Copy only a media UUID already verified by the library. Keep the
    /// original byte-for-byte and stream it regardless of recording length.
    func write(_ file: DiskFile, media: LearningMedia) throws -> URL {
        let name = "ReviewPlan-" + media.id.uuidString.prefix(12) + "." + media.fileExtension
        try media.verify(file)
        return try publish(name: String(name)) { temporary in
            try file.copy(to: temporary)
            try media.verify(DiskFile(temporary, expected: media.sha256))
        }
    }

    private func publish(name: String, writer: (URL) throws -> Void) throws -> URL {
        try Task.checkCancellation()
        try recheck()
        let manager = FileManager.default
        let destination = try FileTree.target(name, root: folder)
        guard !manager.fileExists(atPath: destination.path) else {
            throw ContentError("私人导出", "已经存在同名文件，请选择其他名称或位置。")
        }
        let staging = folder.appendingPathComponent(".reviewplan-export-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(
            at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let identity = try CloudRelocation.directoryID(staging)
        let temporary = staging.appendingPathComponent("data")
        defer {
            if (try? CloudRelocation.directoryID(staging)) == identity {
                try? manager.removeItem(at: staging)
            }
        }
        try writer(temporary)
        try Task.checkCancellation()
        try recheck()
        guard try CloudRelocation.directoryID(staging) == identity else { throw SyncIssue.changed }
        #if os(macOS)
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ContentError("私人导出", "无法提交副本，请检查名称、目录权限和可用空间。")
        }
        #else
        try manager.moveItem(at: temporary, to: destination)
        #endif
        return destination
    }
}
