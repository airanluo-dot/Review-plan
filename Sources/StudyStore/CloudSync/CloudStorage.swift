import Foundation
import StudyCore

public struct CloudStorageUsage: Sendable {
    public let originals: Int64
    public let gitObjects: Int64
    public let staging: Int64
    public let journal: Int64
    public let privateState: Int64
    public let previews: Int64
    public let trash: Int64
}

extension DiskVaultObjects {
    var directory: URL {
        home.appendingPathComponent("Cloud/Data/\(namespace.uuidString.lowercased())", isDirectory: true)
    }

    /// Report allocated space inside the app's private folders only. Hidden
    /// partial writes are included. Never enumerate a user's home or follow
    /// directories linked into the inventory.
    func bytes(in directory: URL) throws -> Int64 {
        guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
        try FileTree.directory(directory)
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileAllocatedSizeKey,
        ]
        guard
            let listing = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in false })
        else {
            throw CloudTransportError.disk
        }
        var bytes: Int64 = 0
        while let item = listing.nextObject() as? URL {
            try Task.checkCancellation()
            let facts = try item.resourceValues(forKeys: keys)
            if facts.isSymbolicLink == true { listing.skipDescendants(); continue }
            if facts.isRegularFile == true, let count = facts.fileAllocatedSize {
                guard count >= 0, bytes <= Int64.max - Int64(count) else { throw CloudTransportError.capacity }
                bytes += Int64(count)
            }
        }
        return bytes
    }

    func footprint() throws -> CloudStorageUsage {
        try .init(
            originals: bytes(in: directory.appendingPathComponent("Originals")),
            gitObjects: bytes(in: directory.appendingPathComponent("Objects")),
            staging: bytes(in: directory.appendingPathComponent("Staging")),
            journal: bytes(in: home.appendingPathComponent("history")),
            privateState: bytes(in: home.appendingPathComponent("Cloud/Queue"))
                + bytes(in: home.appendingPathComponent("Cloud/PrivateRevisions")),
            previews: bytes(in: home.appendingPathComponent("Cloud/Previews/\(namespace.uuidString)")),
            trash: bytes(in: home.appendingPathComponent("trash")))
    }
}

extension Library {
    public func syncStorage() async throws -> CloudStorageUsage? {
        guard let binding = try journal.locked({ try cloud.binding() }) else { return nil }
        let objects = DiskVaultObjects(home: home, namespace: binding.id)
        let task = Task.detached(priority: .utility) { try objects.footprint() }
        return try await withTaskCancellationHandler(
            operation: { try await task.value }, onCancel: { task.cancel() })
    }
}
