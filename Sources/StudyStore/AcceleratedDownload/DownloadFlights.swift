import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Only immutable provider objects may share a fetch. Authorization stays in
/// the initiating operation, never in a persisted cache key. A separate
/// provider session, vault, account or read-only credential cannot join it.
actor DownloadFlights {
    static let shared = DownloadFlights()

    struct Key: Hashable, Sendable {
        let owner: DownloadOwner?
        let scope: UUID?
        let authority: String
        let git: Bool
        let readOnly: Bool
        let oid: String
        let size: Int64
    }

    typealias Publish = @Sendable () async throws -> Void
    typealias Fetch = @Sendable (URL, @escaping Publish) async throws -> CloudResponse

    private struct Waiter {
        let destination: URL
        let folder: Stamp
        let signal: CheckedContinuation<CloudResponse, Error>
    }

    private struct Flight {
        let task: Task<Void, Never>
        var waiters: [UUID: Waiter]
        var installed: [URL: Result<Void, Error>] = [:]
        var sealed = false
    }

    private var active = [Key: Flight]()

    func receive(
        _ key: Key, destination: URL, validateSession: @escaping GitHubCloud.SessionValidator,
        fetch: @escaping Fetch
    ) async throws -> CloudResponse {
        try Task.checkCancellation()
        // Cancellation of the final subscriber drains its writer and durable
        // receipt before another worker may take over this identity.
        while let flight = active[key], flight.sealed {
            await flight.task.value
            try Task.checkCancellation()
        }
        let parent = destination.deletingLastPathComponent()
        try FileTree.directory(parent)
        let folder = try Stamp.inspect(parent, allowingDirectory: true)
        guard folder.isDirectory, !FileManager.default.fileExists(atPath: destination.path) else {
            throw CloudTransportError.disk
        }
        let subscriber = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { signal in
                let waiter = Waiter(destination: destination, folder: folder, signal: signal)
                if active[key] != nil {
                    active[key]?.waiters[subscriber] = waiter
                    return
                }
                let staging = Self.scratch(in: parent)
                let task = Task {
                    let result: Result<CloudResponse, Error>
                    do {
                        result = .success(
                            try await fetch(staging) {
                                try await self.publish(key, staging: staging, validateSession: validateSession)
                            })
                    } catch {
                        result = .failure(error)
                    }
                    self.finish(key, result: result)
                }
                active[key] = Flight(task: task, waiters: [subscriber: waiter])
            }
        } onCancel: {
            Task { await self.cancel(key, subscriber: subscriber) }
        }
    }

    private func cancel(_ key: Key, subscriber: UUID) {
        guard let flight = active[key], let waiter = flight.waiters[subscriber] else { return }
        if flight.waiters.count == 1 {
            active[key]?.sealed = true
            flight.task.cancel()
        } else {
            active[key]?.waiters[subscriber] = nil
            waiter.signal.resume(throwing: CancellationError())
        }
    }

    private func finish(_ key: Key, result: Result<CloudResponse, Error>) {
        guard let flight = active.removeValue(forKey: key) else { return }
        for waiter in flight.waiters.values {
            if let installed = flight.installed[waiter.destination] {
                waiter.signal.resume(with: installed.flatMap { result })
            } else if case .success(let status) = result, status.status == 200 {
                waiter.signal.resume(throwing: CloudTransportError.disk)
            } else {
                waiter.signal.resume(with: result)
            }
        }
    }

    /// Copy only for additional destinations. One subscriber (the common
    /// case) pays for one exclusive rename and never a second object copy.
    private func publish(
        _ key: Key, staging: URL, validateSession: GitHubCloud.SessionValidator
    ) async throws {
        let stamp = try Stamp.inspect(staging)
        defer { Self.discard(staging, stamp: stamp) }
        guard stamp.size == key.size else { throw CloudTransportError.invalidObject }
        // A session may be withdrawn while the last HTTP response is still
        // streaming. Do not deliver those bytes to a new preview or hydration.
        while active[key] != nil {
            try await validateSession()
            try Task.checkCancellation()
            guard let flight = active[key] else { throw CancellationError() }
            let pending = Set(flight.waiters.values.map(\.destination)).subtracting(flight.installed.keys)
            guard let output = pending.first else { break }
            guard currentDirectory(output, key: key) else {
                active[key]?.installed[output] = .failure(CloudTransportError.disk)
                continue
            }
            if pending.count == 1, output.deletingLastPathComponent() == staging.deletingLastPathComponent() {
                active[key]?.installed[output] = Result { try Self.install(staging, stamp: stamp, at: output) }
                break
            }
            let copy = Self.scratch(in: output.deletingLastPathComponent())
            let prepared: Stamp
            do {
                prepared = try await Self.copy(staging, to: copy, key: key)
            } catch {
                try Task.checkCancellation()
                active[key]?.installed[output] = .failure(error)
                continue
            }
            defer { Self.discard(copy, stamp: prepared) }
            try await validateSession()
            try Task.checkCancellation()
            guard active[key]?.waiters.values.contains(where: { $0.destination == output }) == true else {
                continue
            }
            guard currentDirectory(output, key: key) else {
                active[key]?.installed[output] = .failure(CloudTransportError.disk)
                continue
            }
            active[key]?.installed[output] = Result { try Self.install(copy, stamp: prepared, at: output) }
        }
        active[key]?.sealed = true
        guard
            active[key]?.installed.values.contains(where: {
                if case .success = $0 { return true }
                return false
            }) == true
        else { throw CloudTransportError.disk }
    }

    private func currentDirectory(_ output: URL, key: Key) -> Bool {
        guard let flight = active[key],
            let actual = try? Stamp.inspect(output.deletingLastPathComponent(), allowingDirectory: true),
            actual.isDirectory
        else { return false }
        return flight.waiters.values.filter { $0.destination == output }.allSatisfy {
            $0.folder.inode == actual.inode && $0.folder.device == actual.device
        }
    }

    private static func scratch(in parent: URL) -> URL {
        parent.appendingPathComponent(".review-object-\(UUID()).part")
    }

    private static func discard(_ file: URL, stamp: Stamp) {
        if (try? Stamp.inspect(file)) == stamp { _ = unlink(file.path) }
    }

    private static func install(_ file: URL, stamp: Stamp, at output: URL) throws {
        guard try Stamp.inspect(file) == stamp else { throw CloudTransportError.invalidObject }
        #if canImport(Darwin)
        guard renamex_np(file.path, output.path, UInt32(RENAME_EXCL)) == 0 else { throw CloudTransportError.disk }
        #else
        try FileManager.default.linkItem(at: file, to: output)
        try FileManager.default.removeItem(at: file)
        #endif
    }

    private static func copy(_ source: URL, to copy: URL, key: Key) async throws -> Stamp {
        // A streaming, independently verified sibling also works across volumes.
        let writer = try CloudObjectWriter(destination: copy, size: key.size, oid: key.oid, git: key.git)
        try GitBlobHash.read(
            source,
            header: { size in
                guard size == key.size else { throw CloudTransportError.invalidObject }
            }, consume: { try writer.append($0) })
        try writer.finish()
        return try Stamp.inspect(copy)
    }
}
