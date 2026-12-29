import Foundation

#if os(macOS)
import Darwin
#else
import Glibc
#endif

/// The only place where a protected archive is extracted. A live preview
/// holds a lease. After interruption the next launch can identify and remove
/// this exact directory without touching another process's open preview.
final class BackupScratch: Sendable {
    static var parent: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-Backup-v1-\(getuid())")
    }
    private let base: URL
    private let identity: String
    private let lease: FileHandle
    let data: URL

    private static func privateDirectory(_ folder: URL) -> Bool {
        guard let info = try? FileManager.default.attributesOfItem(atPath: folder.path),
            info[.type] as? FileAttributeType == .typeDirectory,
            (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
            (info[.posixPermissions] as? NSNumber)?.intValue == 0o700
        else { return false }
        return true
    }

    private static func acquire(_ base: URL, creating: Bool) throws -> FileHandle {
        let path = base.appendingPathComponent("lease").path
        let fd = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (creating ? O_CREAT | O_EXCL : 0), 0o600)
        guard fd >= 0 else { throw CloudTransportError.disk }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            info.st_uid == getuid(), info.st_nlink == 1,
            flock(fd, LOCK_EX | LOCK_NB) == 0
        else { throw CloudTransportError.disk }
        return file
    }

    init(in parent: URL = BackupScratch.parent) throws {
        try FileTree.ensure(parent)
        guard Self.privateDirectory(parent) else { throw CloudTransportError.disk }
        base = parent.appendingPathComponent(UUID().uuidString)
        data = base.appendingPathComponent("data")
        try FileManager.default.createDirectory(
            at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            identity = try CloudRelocation.directoryID(base)
            lease = try Self.acquire(base, creating: true)
            try lease.write(contentsOf: Data(identity.utf8))
            try lease.synchronize()
            try FileTree.ensure(data)
        } catch {
            try? FileManager.default.removeItem(at: base)
            throw error
        }
    }

    deinit {
        if (try? CloudRelocation.directoryID(base)) == identity { try? FileManager.default.removeItem(at: base) }
        try? lease.close()
    }

    static func removeAbandoned(in parent: URL) {
        guard privateDirectory(parent),
            let children = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
        else { return }
        for item in children where UUID(uuidString: item.lastPathComponent)?.uuidString == item.lastPathComponent {
            guard privateDirectory(item), let lock = try? acquire(item, creating: false) else { continue }
            defer { try? lock.close() }
            guard let identity = try? CloudRelocation.directoryID(item),
                (try? lock.read(upToCount: 65)) == Data(identity.utf8),
                let names = try? FileManager.default.contentsOfDirectory(atPath: item.path),
                Set(names).isSubset(of: ["lease", "data"])
            else { continue }
            try? FileManager.default.removeItem(at: item)
        }
    }
}

extension BackupVerification {
    public static func removeInterruptedPreviews() {
        BackupScratch.removeAbandoned(in: BackupScratch.parent)
    }
}
