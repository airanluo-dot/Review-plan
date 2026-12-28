#if os(macOS)
import CoreServices
import Darwin
import Foundation

/// A bookmark grants only the selected folder. The hidden staging directory
/// is private, on its destination volume, and pinned to the exact local task.
final class PublicFolder: @unchecked Sendable {
    let url: URL
    let descriptor: Int32
    private let scoped: Bool
    let identity: Stamp

    init(_ url: URL) throws {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil,
            !url.path.isEmpty, url.path != "/"
        else { throw DownloadJobError.chooseAgain }
        let scoped = url.startAccessingSecurityScopedResource()
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0,
            let stamp = try? Stamp.inspect(url, allowingDirectory: true), stamp.isDirectory,
            stamp.device == UInt64(truncatingIfNeeded: info.st_dev), stamp.inode == UInt64(info.st_ino)
        else {
            if descriptor >= 0 { close(descriptor) }
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw DownloadJobError.chooseAgain
        }
        self.url = url
        self.scoped = scoped
        self.descriptor = descriptor
        identity = stamp
    }

    convenience init(_ info: DownloadTargetInfo) throws {
        var stale = false
        guard
            let folder = try? URL(
                resolvingBookmarkData: info.bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale), !stale
        else { throw DownloadJobError.chooseAgain }
        try self.init(folder)
        try check(info)
    }

    deinit {
        close(descriptor)
        if scoped { url.stopAccessingSecurityScopedResource() }
    }

    func check(_ info: DownloadTargetInfo) throws {
        guard try PublicDownloadLink.filename(info.name) == info.name,
            info.device == identity.device, info.inode == identity.inode,
            let current = try? Stamp.inspect(url, allowingDirectory: true),
            current.device == identity.device, current.inode == identity.inode, current.isDirectory
        else { throw DownloadJobError.chooseAgain }
    }

    func bookmark() throws -> Data {
        guard let data = try? url.bookmarkData(options: [.withSecurityScope]), data.count < 256 << 10 else {
            throw DownloadJobError.chooseAgain
        }
        return data
    }

    private func stageName(_ id: UUID) -> String { ".reviewplan-download-" + id.uuidString.lowercased() }

    func prepare(name: String) throws -> DownloadTargetInfo {
        let bookmark = try bookmark()
        let id = UUID()
        let staging = stageName(id)
        guard mkdirat(descriptor, staging, 0o700) == 0 else { throw DownloadJobError.storage }
        var entry = stat()
        guard fstatat(descriptor, staging, &entry, AT_SYMLINK_NOFOLLOW) == 0,
            entry.st_mode & S_IFMT == S_IFDIR, entry.st_uid == getuid()
        else { throw DownloadJobError.storage }
        return DownloadTargetInfo(
            bookmark: bookmark, device: identity.device, inode: identity.inode,
            stagingID: id, stagingInode: UInt64(entry.st_ino), name: name)
    }

    func stage(_ target: DownloadTargetInfo) throws -> URL {
        try check(target)
        let name = stageName(target.stagingID)
        var entry = stat()
        guard fstatat(descriptor, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, entry.st_mode & S_IFMT == S_IFDIR,
            UInt64(truncatingIfNeeded: entry.st_dev) == target.device, UInt64(entry.st_ino) == target.stagingInode,
            entry.st_uid == getuid()
        else { throw DownloadJobError.outputChanged }
        return url.appendingPathComponent(name, isDirectory: true)
    }

    func installed(_ target: DownloadTargetInfo) throws -> URL? {
        try check(target)
        guard let file = target.fileInode, let device = target.fileDevice, let length = target.length else {
            return nil
        }
        let final = url.appendingPathComponent(target.name)
        guard let stamp = try? Stamp.inspect(final), stamp.inode == file, stamp.device == device,
            stamp.size == length
        else {
            return nil
        }
        return final
    }

    /// Neither the original address nor its query is included in quarantine
    /// attributes. A filesystem that cannot preserve quarantine is rejected.
    private func quarantine(_ file: URL) throws {
        let values: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "ReviewPlan",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        do {
            try (file as NSURL).setResourceValue(values, forKey: .quarantinePropertiesKey)
            let reread = URL(fileURLWithPath: file.path)
            guard try reread.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else {
                throw DownloadJobError.quarantine
            }
        } catch { throw DownloadJobError.quarantine }
    }

    /// Record the proposed name, digest and filesystem identity before the
    /// exclusive rename. A crash afterwards reconciles the installed inode.
    func publish(
        _ original: DownloadTargetInfo, owner: DownloadOwner, id: UUID, history: DownloadHistory,
        policy: DownloadLocationPolicy
    ) async throws {
        let directory = try stage(original)
        let input = directory.appendingPathComponent("payload")
        var target = original
        let fd = openat(descriptor, stageName(target.stagingID), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY)
        guard fd >= 0 else { throw DownloadJobError.outputChanged }
        defer { close(fd) }
        var directoryInfo = stat()
        guard fstat(fd, &directoryInfo) == 0, UInt64(directoryInfo.st_ino) == target.stagingInode,
            UInt64(truncatingIfNeeded: directoryInfo.st_dev) == target.device
        else { throw DownloadJobError.outputChanged }
        var file = stat()
        guard fstatat(fd, "payload", &file, AT_SYMLINK_NOFOLLOW) == 0,
            file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1, file.st_size > 0, file.st_size <= 5 << 30
        else { throw DownloadJobError.outputChanged }
        try quarantine(input)
        let stamp = try Stamp.inspect(input)
        guard stamp.inode == UInt64(file.st_ino), stamp.device == UInt64(truncatingIfNeeded: file.st_dev) else {
            throw DownloadJobError.outputChanged
        }
        let hash = try GitBlobHash.sha256(file: input)
        if let expected = original.sha256, expected != hash { throw DownloadJobError.outputChanged }
        target.fileDevice = stamp.device
        target.fileInode = stamp.inode
        target.length = Int64(stamp.size)
        target.sha256 = hash
        for number in 1...10_000 {
            try Task.checkCancellation()
            target.name = try PublicDownloadLink.availableName(original.name, number: number)
            // Skip occupied names cheaply. The final RENAME_EXCL still
            // protects against a different process claiming a free name.
            var existing = stat()
            if fstatat(descriptor, target.name, &existing, AT_SYMLINK_NOFOLLOW) == 0 { continue }
            guard errno == ENOENT else { throw DownloadJobError.storage }
            // Folder registration can change while this request is in
            // flight or paused. Check again at the publication boundary.
            try await policy.validate(self)
            try await history.publishing(id, owner: owner, target: target)
            guard try stage(target) == directory, try Stamp.inspect(input) == stamp,
                fstatat(fd, "payload", &file, AT_SYMLINK_NOFOLLOW) == 0, file.st_nlink == 1
            else { throw DownloadJobError.outputChanged }
            if renameatx_np(fd, "payload", descriptor, target.name, UInt32(RENAME_EXCL)) == 0 {
                _ = fsync(descriptor)
                guard try installed(target) != nil else { throw DownloadJobError.outputChanged }
                return
            }
            guard errno == EEXIST else { throw DownloadJobError.storage }
        }
        throw DownloadJobError.invalidName
    }

    /// Removes only artifacts of this operation, never a published item.
    func cleanup(_ target: DownloadTargetInfo, identity: String) throws {
        try check(target)
        var current = stat()
        if fstatat(descriptor, stageName(target.stagingID), &current, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT {
            return
        }
        let directory = try stage(target)
        let files = try DownloadFiles(staging: directory.appendingPathComponent(".review-" + identity))
        do {
            let lease = try DownloadStagingLease(files)
            defer { withExtendedLifetime(lease) {} }
            try files.cleanRanges()
            let parent = files.staging.deletingLastPathComponent()
            for name in try FileManager.default.contentsOfDirectory(atPath: parent.path)
            where DownloadStaging.isAbandonedCandidate(name) {
                try files.remove(parent.appendingPathComponent(name))
            }
            try files.remove(parent.appendingPathComponent("payload"))
        }
        guard try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty,
            unlinkat(descriptor, stageName(target.stagingID), AT_REMOVEDIR) == 0 || errno == ENOENT
        else { throw DownloadJobError.storage }
    }
}

public actor PublicDownloads {
    public static let shared = PublicDownloads()
    private let history: DownloadHistory
    private let sourceStorage: any DownloadSourceKeeping
    private let makeDownload: @Sendable (PublicDownloadLink) async throws -> PublicHTTPDownload
    private var links = [UUID: PublicDownloadLink]()
    private var operations = [UUID: Task<Void, Never>]()
    private var contexts = [UUID: DownloadOwner]()
    private var cleanupTimers = [DownloadOwner: Task<Void, Never>]()
    private var epochs = [DownloadOwner: UUID]()
    private var resuming = Set<UUID>()

    init(
        history: DownloadHistory = .shared,
        sourceStorage: any DownloadSourceKeeping = DownloadLinkKeychain(),
        factory: @escaping @Sendable (PublicDownloadLink) async throws -> PublicHTTPDownload = {
            try await PublicHTTPDownload(link: $0)
        }
    ) {
        self.history = history
        self.sourceStorage = sourceStorage
        self.makeDownload = factory
    }

    /// An account transition also forgets signed query parameters. A fresh
    /// user grant and explicit source are required to resume after the switch.
    public func freeze(_ owner: DownloadOwner, forgetRemembered: Bool = true) async {
        epochs[owner] = UUID()
        cleanupTimers.removeValue(forKey: owner)?.cancel()
        for (id, context) in contexts where context == owner {
            links[id] = nil
            if let running = operations[id] {
                try? await history.pause(id, owner: owner)
                running.cancel()
                await running.value
            }
            contexts[id] = nil
        }
        if forgetRemembered, let saved = try? await history.rememberedIDs(owner) {
            for id in saved { try? await forgetLink(id, owner: owner) }
        }
    }

    public func forgetLink(_ id: UUID, owner: DownloadOwner) async throws {
        try await history.updateSource(id, owner: owner, link: nil, storage: sourceStorage)
    }

    public func enqueue(
        _ link: PublicDownloadLink, destination: URL, filename: String?, owner: DownloadOwner,
        selection: DownloadDirectory? = nil, policy: DownloadLocationPolicy = .init(), rememberLink: Bool = false
    ) async throws -> UUID {
        let epoch = epochs[owner]
        let name = try PublicDownloadLink.filename(filename ?? link.suggestedName)
        let folder = try PublicFolder(destination)
        guard selection?.matches(folder) != false else { throw DownloadJobError.chooseAgain }
        try await policy.validate(folder)
        guard epochs[owner] == epoch else { throw CancellationError() }
        let target = try folder.prepare(name: name)
        do {
            let id = try await history.enqueueLink(target, identity: link.identity, owner: owner)
            do {
                if rememberLink {
                    try await history.updateSource(id, owner: owner, link: link, storage: sourceStorage)
                }
                guard epochs[owner] == epoch else { throw CancellationError() }
                try Task.checkCancellation()
            } catch {
                try? await history.cancel(id, owner: owner)
                if rememberLink { try? await forgetLink(id, owner: owner) }
                throw error
            }
            links[id] = link
            launch(id, owner: owner, folder: folder, policy: policy)
            return id
        } catch {
            try? folder.cleanup(target, identity: link.identity)
            throw error
        }
    }

    public func resume(
        _ id: UUID, owner: DownloadOwner, link: PublicDownloadLink? = nil, reauthorize: URL? = nil,
        policy: DownloadLocationPolicy = .init(), rememberLink: Bool? = nil
    ) async throws {
        guard resuming.insert(id).inserted else { throw DownloadJobError.busy }
        defer { resuming.remove(id) }
        let epoch = epochs[owner]
        let job = try await history.job(id, owner: owner)
        guard epochs[owner] == epoch else { throw CancellationError() }
        guard let info = job.target, !job.state.terminal, contexts[id] == nil || contexts[id] == owner else {
            throw DownloadJobError.unknown
        }
        if let link, link.identity != job.identity { throw DownloadJobError.wrongLink }
        var source = link ?? links[id]
        if source == nil, job.remembersLink, info.fileInode == nil {
            source = try sourceStorage.read(id, owner: owner)
            guard source?.identity == job.identity else { throw DownloadJobError.missingLink }
        }
        func configureSource() async throws {
            if let link, rememberLink == true || (rememberLink == nil && job.remembersLink) {
                try await history.updateSource(id, owner: owner, link: link, storage: sourceStorage)
            } else if rememberLink == false && job.remembersLink {
                try await forgetLink(id, owner: owner)
            }
            guard epochs[owner] == epoch else {
                if rememberLink == true || job.remembersLink { try? await forgetLink(id, owner: owner) }
                throw CancellationError()
            }
        }
        if operations[id] != nil {
            try await policy.validate(PublicFolder(info))
            guard epochs[owner] == epoch else { throw CancellationError() }
            guard job.state == .paused, contexts[id] == owner else { throw DownloadJobError.busy }
            try await configureSource()
            let previous = links[id]
            if let source { links[id] = source }
            do {
                _ = try await history.resume(id, owner: owner)
            } catch {
                if epochs[owner] == epoch, contexts[id] == owner, links[id]?.url == link?.url {
                    links[id] = previous
                }
                throw error
            }
            return
        }
        let folder: PublicFolder
        if let reauthorize {
            folder = try PublicFolder(reauthorize)
            try folder.check(info)
        } else {
            folder = try PublicFolder(info)
        }
        try await policy.validate(folder)
        guard epochs[owner] == epoch else { throw CancellationError() }
        if reauthorize != nil { try await history.replaceBookmark(id, owner: owner, bookmark: folder.bookmark()) }
        guard source != nil || info.fileInode != nil else { throw DownloadJobError.missingLink }
        try await configureSource()
        _ = try await history.resume(id, owner: owner)
        guard epochs[owner] == epoch else { throw CancellationError() }
        if let source { links[id] = source }
        launch(id, owner: owner, folder: folder, policy: policy)
    }

    public func cancel(_ id: UUID, owner: DownloadOwner) async throws {
        let job = try await history.job(id, owner: owner)
        guard let target = job.target, contexts[id] == nil || contexts[id] == owner else {
            throw DownloadJobError.unknown
        }
        try await history.cancel(id, owner: owner)
        await operations[id]?.value
        links[id] = nil
        contexts[id] = nil
        do {
            if job.savedSource == true { try await forgetLink(id, owner: owner) }
            try PublicFolder(target).cleanup(target, identity: job.identity)
            try await history.cleaned(id, owner: owner)
        } catch { scheduleCleanup(owner) }
    }

    public func retryCleanup(_ owner: DownloadOwner) async {
        var retry = false
        if let requested = try? await history.rememberedIDs(owner, awaitingErase: true) {
            for id in requested {
                do { try await forgetLink(id, owner: owner) } catch { retry = true }
            }
        }
        guard let pending = try? await history.outstandingCleanup(owner) else { return }
        for job in pending {
            guard let target = job.target else { continue }
            do {
                if job.savedSource == true { try await forgetLink(job.id, owner: owner) }
                try PublicFolder(target).cleanup(target, identity: job.identity)
                try await history.cleaned(job.id, owner: owner)
            } catch { retry = true }
        }
        if retry { scheduleCleanup(owner) }
    }

    private func scheduleCleanup(_ owner: DownloadOwner) {
        guard cleanupTimers[owner] == nil else { return }
        cleanupTimers[owner] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            await self?.checkCleanup(owner)
        }
    }

    private func checkCleanup(_ owner: DownloadOwner) async {
        cleanupTimers[owner] = nil
        await retryCleanup(owner)
    }

    public func reveal(
        _ id: UUID, owner: DownloadOwner, show: @escaping @MainActor @Sendable (URL) -> Void
    ) async throws {
        let job = try await history.job(id, owner: owner)
        guard job.canReveal, let target = job.target else { throw DownloadJobError.unknown }
        let folder = try PublicFolder(target)
        defer { withExtendedLifetime(folder) {} }
        guard let installed = try folder.installed(target) else { throw DownloadJobError.outputChanged }
        await show(installed)
    }

    private func source(_ id: UUID, owner: DownloadOwner) -> PublicDownloadLink? {
        contexts[id] == owner ? links[id] : nil
    }

    private func launch(_ id: UUID, owner: DownloadOwner, folder: PublicFolder, policy: DownloadLocationPolicy) {
        guard operations[id] == nil else { return }
        contexts[id] = owner
        operations[id] = Task { [history, makeDownload] in
            defer { operations[id] = nil }
            do {
                _ = try await history.run(id, owner: owner) { _ in
                    let row = try await history.job(id, owner: owner)
                    guard let target = row.target else { throw DownloadJobError.unknown }
                    if let final = try folder.installed(target) {
                        guard try GitBlobHash.sha256(file: final) == target.sha256 else {
                            throw DownloadJobError.outputChanged
                        }
                        return CloudResponse(status: 200)
                    }
                    try await policy.validate(folder)
                    let stage = try folder.stage(target)
                    let payload = stage.appendingPathComponent("payload")
                    if target.fileInode != nil {
                        guard let stamp = try? Stamp.inspect(payload), stamp.inode == target.fileInode,
                            stamp.device == target.fileDevice
                        else { throw DownloadJobError.outputChanged }
                    } else {
                        // A paused operation can outlive a URL grant. Resolve
                        // the currently authorized link on every fresh worker.
                        guard let source = await self.source(id, owner: owner), source.identity == row.identity
                        else {
                            throw DownloadJobError.missingLink
                        }
                        // An interrupted install with no publication checkpoint
                        // must never be inferred from an untrusted file name.
                        if FileManager.default.fileExists(atPath: payload.path) {
                            let files = try DownloadFiles(staging: payload)
                            try files.remove(files.staging)
                        }
                        let result = try await AcceleratedDownload.execute(
                            run: id, owner: owner, git: false, history: history
                        ) { observation in
                            // Resolve only after admission. A queued transfer
                            // must not open sockets or keep stale DNS answers.
                            await observation.stage(.checking)
                            let download = try await makeDownload(source)
                            return try await download.transfer(to: payload, observation: observation)
                        }
                        guard result.status == 200 else { throw CloudTransportError.http(result.status) }
                    }
                    try Task.checkCancellation()
                    try await folder.publish(target, owner: owner, id: id, history: history, policy: policy)
                    return CloudResponse(status: 200)
                }
                links[id] = nil
                contexts[id] = nil
                if let job = try? await history.job(id, owner: owner), let target = job.target {
                    do {
                        if job.savedSource == true { try await forgetLink(job.id, owner: owner) }
                        try folder.cleanup(target, identity: job.identity)
                        try await history.cleaned(job.id, owner: owner)
                    } catch { scheduleCleanup(owner) }
                }
            } catch {
                // The task's state and redacted diagnostic are persisted by run().
                // A user retry always re-opens the same checked destination.
            }
        }
    }
}
#endif
