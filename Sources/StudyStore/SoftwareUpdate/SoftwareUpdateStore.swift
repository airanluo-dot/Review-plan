#if os(macOS)
import Foundation
import StudyCore

public struct ReadySoftwareUpdate: Sendable {
    public let release: SoftwareRelease
    public let envelope: Data
    public let archive: Data
}

/// One application-level store, independent of all accounts and libraries.
/// A recorded release is a candidate, never proof that its archive is ready.
public actor SoftwareUpdateStore {
    public static let shared = SoftwareUpdateStore()
    private let directory: URL
    private let channel: UpdateChannel
    private var fetching = false
    private let highest = "latest-signed.json"

    init(
        directory: URL = URL.applicationSupportDirectory.appendingPathComponent("ReviewPlan/SoftwareUpdates"),
        channel: UpdateChannel = .shared
    ) {
        self.directory = directory
        self.channel = channel
    }

    private func root() throws -> URL {
        try FileTree.ensure(directory)
        return directory
    }

    private func saved() throws -> (SoftwareRelease, Data)? {
        let file = try FileTree.target(highest, root: root())
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let bytes = try FileTree.readFile(file, limit: SoftwareRelease.feedLimit)
        return try (SoftwareRelease.verified(bytes), bytes)
    }

    private func staged(_ release: SoftwareRelease) throws -> URL {
        try FileTree.target(release.asset, root: root())
    }

    public func cached(after build: Int) throws -> SoftwareRelease? {
        guard let (release, _) = try saved() else { return nil }
        if release.build <= build {
            // Only the exact verified archive, never an adjacent document.
            if let file = try? staged(release), (try? checked(file, release)) != nil {
                try? FileManager.default.removeItem(at: file)
            }
            return nil
        }
        try release.requireNewer(than: build)
        return release
    }

    private func checked(_ url: URL, _ item: SoftwareRelease) throws -> Data {
        let stamp = try Stamp.inspect(url)
        guard stamp.size == item.length else { throw SoftwareUpdateFailure.archive }
        let data = try FileTree.bytes(url, matching: stamp, limit: SoftwareRelease.maximumBytes, cancellable: true)
        try item.validateArchive(data)
        return data
    }

    public func isReady(_ item: SoftwareRelease) -> Bool {
        guard let entry = try? saved(), entry.0 == item else { return false }
        return (try? checked(staged(item), item)) != nil
    }

    public func check(after build: Int) async throws -> SoftwareRelease? {
        let raw = try await channel.check()
        try Task.checkCancellation()
        let release = try SoftwareRelease.verified(raw)
        let previous = try? saved()?.0
        if let previous {
            guard release.build >= previous.build,
                release.build != previous.build || release == previous
            else { throw SoftwareUpdateFailure.signature }
        }
        guard release.build >= build else { throw SoftwareUpdateFailure.notNewer }
        try FileTree.write(raw, path: highest, root: root())
        if let previous, previous.build < release.build, let url = try? staged(previous),
            (try? checked(url, previous)) != nil
        {
            try? FileManager.default.removeItem(at: url)
        }
        if release.build == build { return nil }
        try release.requireNewer(than: build)
        return release
    }

    public func download(
        _ item: SoftwareRelease, after build: Int,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard !fetching else { throw SoftwareUpdateFailure.busy }
        guard let (stored, _) = try saved(), stored == item else { throw SoftwareUpdateFailure.signature }
        try item.requireNewer(than: build)
        let location = try staged(item)
        if isReady(item) { progress(item.length, item.length); return }
        fetching = true
        defer { fetching = false }
        try DiskVaultObjects.checkSpace(item.length * 3, in: directory)
        let temporary = try FileTree.target("download-" + UUID().uuidString, root: directory)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await channel.download(item, to: temporary, progress: progress)
        try Task.checkCancellation()
        _ = try checked(temporary, item)
        guard try saved()?.0 == item else { throw SoftwareUpdateFailure.uncertain }
        if FileManager.default.fileExists(atPath: location.path) {
            // Replace only the known cache file. FileTree rejects links and
            // special entries. Corrupt downloads are never used for install.
            guard try Stamp.inspect(location).isDirectory == false else { throw SoftwareUpdateFailure.archive }
            _ = try FileManager.default.replaceItemAt(location, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: location)
        }
        guard isReady(item) else { throw SoftwareUpdateFailure.archive }
    }

    public func prepared(_ item: SoftwareRelease, after build: Int) throws -> ReadySoftwareUpdate {
        guard let (current, data) = try saved(), current == item else { throw SoftwareUpdateFailure.signature }
        try current.requireNewer(than: build)
        return try .init(release: current, envelope: data, archive: checked(staged(current), current))
    }
}
#endif
