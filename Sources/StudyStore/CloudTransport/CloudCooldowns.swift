import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A GitHub rate deadline follows the numeric account across vaults and
/// app launches. The private record has no token, login, URL, branch, headers,
/// request, repository or poll key. A longer deadline always wins.
struct CloudCooldowns: Sendable {
    private struct Record: Codable {
        let version: Int
        let retryAt: Date
    }

    let directory: URL

    static var applicationDirectory: URL? {
        #if os(macOS)
        // SwiftPM, command-line tools and standalone tests must never write
        // the real app container. In-app UI tests use the configured profile.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        #if DEBUG
        if CloudAuthConfiguration.isolatedTestProfile == nil {
            let environment = ProcessInfo.processInfo.environment
            guard environment["XCTestConfigurationFilePath"] == nil, environment["REVIEW_PLAN_TEST_PROFILE"] == nil
            else { return nil }
        }
        #endif
        return CloudAuthConfiguration.configurationURL.deletingLastPathComponent()
            .appendingPathComponent("GitHubCooldowns", isDirectory: true)
        #else
        return nil
        #endif
    }

    private func location(_ userID: Int64) -> URL {
        let name = Digest.of(Data("ReviewPlan/github-account-cooldown/v1\n\(userID)".utf8))
        return directory.appendingPathComponent(name + ".json")
    }

    /// Reading an account with no active record costs one metadata lookup
    /// and creates no file. Existing records and all saves take the lock.
    func deadline(userID: Int64, now: Date, extending requested: Date? = nil) throws -> Date? {
        guard directory.isFileURL, (directory.host ?? "").isEmpty, directory.query == nil,
            directory.fragment == nil, now.timeIntervalSinceReferenceDate.isFinite,
            requested?.timeIntervalSinceReferenceDate.isFinite != false
        else { throw CloudTransportError.disk }
        let path = location(userID)
        if requested == nil {
            var entry = stat()
            if lstat(path.path, &entry) != 0 {
                if errno == ENOENT { return nil }
                throw CloudTransportError.disk
            }
        } else {
            try FileTree.ensure(directory)
        }
        let files = try DownloadFiles(staging: path)
        let lock = files.staging.deletingLastPathComponent().appendingPathComponent("budget.lock")
        let handle = try files.open(lock, updating: true)
        defer { try? handle.close() }
        guard flock(handle.fileDescriptor, LOCK_EX) == 0 else { throw CloudTransportError.disk }
        defer { _ = flock(handle.fileDescriptor, LOCK_UN) }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, info.st_nlink == 1, info.st_size == 0,
            let entry = try? Stamp.inspect(lock), entry.inode == UInt64(info.st_ino),
            entry.device == UInt64(truncatingIfNeeded: info.st_dev)
        else { throw CloudTransportError.disk }

        var stored: Date?
        if let bytes = try files.read(files.staging, maximum: 512) {
            guard let row = try? JSONDecoder().decode(Record.self, from: bytes), row.version == 1,
                row.retryAt.timeIntervalSinceReferenceDate.isFinite
            else { throw CloudTransportError.disk }
            stored = row.retryAt
        }
        let value = max(stored ?? .distantPast, requested ?? .distantPast)
        if value <= now {
            if stored != nil { try files.remove(files.staging) }
            return nil
        }
        if value != stored {
            // Preserve the server's hint even when the initiating caller
            // is cancelled at the same time as its response arrives.
            try files.write(Record(version: 1, retryAt: value), to: files.staging, cancellable: false)
        }
        return value
    }
}
