#if os(macOS)
import Foundation
import StudyCore

/// A chosen folder carries its own scoped access until the picker or job
/// releases it. Never silently follow a path to a different directory.
public final class DownloadDirectory: Sendable {
    let folder: PublicFolder
    public var url: URL { folder.url }

    public init(_ url: URL) throws { folder = try PublicFolder(url) }

    func matches(_ other: PublicFolder) -> Bool {
        folder.identity.inode == other.identity.inode && folder.identity.device == other.identity.device
    }

    func recheck() throws {
        let current = try PublicFolder(url)
        guard matches(current) else { throw DownloadJobError.chooseAgain }
    }
}

/// The application supplies its complete library registry, including external
/// locations without an open window. Tests can model a registry change while
/// a transfer is paused. Application Support is always protected.
public struct DownloadLocationPolicy: Sendable {
    private let additional: (@Sendable (URL) async throws -> Void)?

    public init(check: (@Sendable (URL) async throws -> Void)? = nil) { additional = check }

    public static func check(_ location: URL, outside protected: [URL]) throws {
        let target = ContentPath.key(location.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
        for parent in protected {
            let root = ContentPath.key(parent.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
            guard !target.hasPrefix(root) else { throw DownloadJobError.protectedFolder }
        }
    }

    static func checkApplicationData(_ directory: URL) throws {
        // The old library namespace and the newer account/configuration
        // namespace are distinct. Neither may accept untrusted downloads.
        let protected = ["Review plan", "ReviewPlan"].map {
            URL.applicationSupportDirectory.appendingPathComponent($0, isDirectory: true)
        }
        try Self.check(directory, outside: protected)
    }

    func validate(_ folder: PublicFolder) async throws {
        try Task.checkCancellation()
        try Self.checkApplicationData(folder.url)
        try await additional?(folder.url)
        try Task.checkCancellation()
        let current = try Stamp.inspect(folder.url, allowingDirectory: true)
        guard current.isDirectory, current.inode == folder.identity.inode,
            current.device == folder.identity.device
        else { throw DownloadJobError.chooseAgain }
    }
}

/// A default is scoped like download history. It grants no access to another
/// profile, vault, account, or a renamed replacement at the same path.
public actor DownloadLocations {
    public static let shared = DownloadLocations()
    private static let file = "destination.plist"

    private struct Saved: Codable {
        let version: Int
        let owner: String
        let bookmark: Data
        let device: UInt64
        let inode: UInt64
    }

    public func save(
        _ selected: DownloadDirectory, for owner: DownloadOwner,
        policy: DownloadLocationPolicy = .init()
    ) async throws {
        try await policy.validate(selected.folder)
        try selected.recheck()
        let identity = selected.folder.identity
        let saved = Saved(
            version: 1, owner: owner.key, bookmark: try selected.folder.bookmark(),
            device: identity.device, inode: identity.inode)
        let bytes = try PropertyListEncoder().encode(saved)
        guard bytes.count <= 512 << 10 else { throw DownloadJobError.storage }
        try FileTree.ensure(owner.directory)
        try FileTree.write(bytes, path: Self.file, root: owner.directory)
    }

    public func resolve(for owner: DownloadOwner, policy: DownloadLocationPolicy = .init()) async throws
        -> DownloadDirectory?
    {
        guard FileManager.default.fileExists(atPath: owner.directory.path) else { return nil }
        let file = try FileTree.target(Self.file, root: owner.directory)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var stale = false
        guard let data = try? FileTree.readFile(file, limit: 512 << 10),
            let record = try? PropertyListDecoder().decode(Saved.self, from: data),
            record.version == 1, record.owner == owner.key, record.bookmark.count < 256 << 10,
            let url = try? URL(
                resolvingBookmarkData: record.bookmark,
                options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale), !stale
        else {
            throw DownloadJobError.chooseAgain
        }
        let selection = try DownloadDirectory(url)
        guard selection.folder.identity.inode == record.inode, selection.folder.identity.device == record.device
        else {
            throw DownloadJobError.chooseAgain
        }
        try await policy.validate(selection.folder)
        guard try FileTree.readFile(file, limit: 512 << 10) == data else { throw DownloadJobError.chooseAgain }
        return selection
    }

    public func forget(for owner: DownloadOwner) throws {
        guard FileManager.default.fileExists(atPath: owner.directory.path) else { return }
        try FileTree.write(nil, path: Self.file, root: owner.directory)
    }
}
#endif
