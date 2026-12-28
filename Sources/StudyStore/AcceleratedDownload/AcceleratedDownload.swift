// Adapted for ReviewPlan from DropSpace ParallelHttpFileDownloader and
// AdaptiveDownloadScheduler (Apache-2.0). See Docs/Sync/ThirdParty.
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Does not retain URLs, Authorization, signed action parameters or file names.
/// The UI groups observations by the active vault rather than by a shared host.
public struct DownloadActivity: Identifiable, Sendable {
    public let id: UUID
    public let scope: UUID?
    public let git: Bool
    public let started: Date
    public var metrics: DownloadMetrics
    public var finished: Bool
    public var failed: Bool
}

public actor DownloadActivityCenter {
    public static let shared = DownloadActivityCenter()
    private var records = [UUID: DownloadActivity]()
    public func recent(scope: UUID?, limit: Int = 50) -> [DownloadActivity] {
        var shown = 0
        return records.values.filter { $0.scope == scope }.sorted { $0.started > $1.started }.filter {
            if $0.finished { shown += 1; return shown <= limit }
            return true
        }
    }
    public func clearHistory(scope: UUID?) {
        records = records.filter { $0.value.scope != scope || !$0.value.finished }
    }
    func note(_ id: UUID, scope: UUID?, git: Bool, date: Date, metrics: DownloadMetrics) {
        if let record = records[id], record.metrics.sequence >= metrics.sequence || record.finished { return }
        records[id] = .init(
            id: id, scope: scope, git: git, started: date, metrics: metrics, finished: false, failed: false)
    }
    func finish(_ id: UUID, failed: Bool) {
        records[id]?.finished = true
        records[id]?.failed = failed
        if records.count > 1024 {
            let oldest = records.values.filter(\.finished).sorted { $0.started < $1.started }.prefix(256)
            for event in oldest { records[event.id] = nil }
        }
    }
}

enum AcceleratedDownload {
    typealias Send = @Sendable (URLRequest, CloudSink) async throws -> CloudResponse
    @TaskLocal static var flow: DownloadFlow?
    @TaskLocal static var scope: UUID?
    static var budget: DownloadBudget { .shared }

    /// All GETs share admission, throttling, cancellation and retry policy.
    /// Only Git/LFS objects have a trusted, immutable byte count and digest.
    // The caller of a credential refresh may already own the last file
    // connection. A single, strictly scoped /user proof can still progress.
    private static let proofSlot = DownloadPermitPool(limit: 1)
    static func metadata(
        _ request: URLRequest, limit: Int, credentialProof: Bool = false, send: @escaping Send
    ) async throws -> CloudResponse {
        guard request.httpMethod == "GET", limit >= 0 else { throw CloudTransportError.unsafeRoute }
        if credentialProof {
            guard request.url?.absoluteString == "https://api.github.com/user", limit == 256 * 1024 else {
                throw CloudTransportError.unsafeRoute
            }
        }
        return try await retry {
            try await connection(credentialProof: credentialProof) {
                try await $flow.withValue(DownloadFlow()) {
                    try await send(request, .bytes(limit))
                }
            }
        }
    }

    static func transfer(
        _ request: URLRequest, destination: URL, size: Int64, oid: String, git: Bool, readOnly: Bool = false,
        session: UUID? = nil,
        validateSession: @escaping GitHubCloud.SessionValidator = { try Task.checkCancellation() },
        send: @escaping Send
    ) async throws -> CloudResponse {
        guard request.httpMethod == "GET", let url = request.url, url.scheme == "https" else {
            throw CloudTransportError.unsafeRoute
        }
        // Used only by the in-memory coalescer. Never derive any persistent
        // identifier from bearer credentials, API keys or an action URL.
        let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let authority = Digest.of(Data("\(session?.uuidString ?? "")\n\(url.absoluteString)\n\(header)".utf8))
        return try await tracked(
            destination: destination, size: size, oid: oid, git: git, readOnly: readOnly, authority: authority,
            validateSession: validateSession
        ) { output, observation in
            try await ObjectDownload(
                request: request, output: output, length: size, oid: oid, git: git,
                observation: observation, send: send
            ).run()
        }
    }

    /// Each resume restarts the operation inside the user-control boundary.
    /// In particular no LFS object permit or signed action spans a pause.
    static func tracked(
        destination: URL, size: Int64, oid: String, git: Bool, readOnly: Bool = false, authority: String,
        validateSession: @escaping GitHubCloud.SessionValidator,
        fetch: @escaping @Sendable (URL, DownloadObservation) async throws -> CloudResponse
    ) async throws -> CloudResponse {
        guard destination.isFileURL, (destination.host ?? "").isEmpty, destination.query == nil,
            !["", ".", ".."].contains(destination.lastPathComponent),
            destination.fragment == nil, size >= 0, size <= 5 << 30,
            GitBlobHash.valid(oid, length: git ? 40 : 64)
        else { throw CloudTransportError.invalidObject }
        let owner = DownloadOwner.current
        let key = DownloadFlights.Key(
            owner: owner, scope: scope, authority: authority, git: git, readOnly: readOnly, oid: oid, size: size)
        return try await DownloadFlights.shared.receive(
            key, destination: destination, validateSession: validateSession
        ) { output, publish in
            let operation: @Sendable (UUID) async throws -> CloudResponse = { id in
                try await execute(run: id, owner: owner, git: git) { observation in
                    let response = try await fetch(output, observation)
                    if response.status == 200 { try await publish() }
                    return response
                }
            }
            if let owner {
                return try await DownloadHistory.shared.transport(
                    owner: owner, git: git, oid: oid, size: size, readOnly: readOnly, operation: operation)
            }
            return try await operation(UUID())
        }
    }

    static func execute(
        run: UUID, owner: DownloadOwner?, git: Bool, history: DownloadHistory = .shared,
        operation: @Sendable (DownloadObservation) async throws -> CloudResponse
    ) async throws -> CloudResponse {
        let started = Date(), scope = scope
        let observer = UUID()
        if let owner { await history.beginObservation(run, owner: owner, observer: observer) }
        let observation = DownloadObservation { metrics in
            if let owner {
                await history.observe(run, owner: owner, observer: observer, metrics: metrics)
            } else {
                await DownloadActivityCenter.shared.note(
                    run, scope: scope, git: git, date: started, metrics: metrics)
            }
        }
        await observation.stage(.queued)
        let slot: UUID
        do { slot = try await budget.transfers.acquire(deadline: .now.advanced(by: .seconds(1800))) } catch {
            await DownloadActivityCenter.shared.finish(run, failed: true)
            throw error
        }
        do {
            try Task.checkCancellation()
            let result = try await operation(observation)
            await observation.finish(completed: result.status == 200)
            await DownloadActivityCenter.shared.finish(run, failed: result.status != 200)
            await budget.transfers.release(slot)
            return result
        } catch {
            await observation.finish(completed: false)
            await DownloadActivityCenter.shared.finish(run, failed: true)
            await budget.transfers.release(slot)
            throw error
        }
    }

    static func connection<T: Sendable>(
        owner: UUID? = nil, observation: DownloadObservation? = nil, credentialProof: Bool = false,
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        let pool = credentialProof ? proofSlot : budget.connections
        let lease = try await pool.acquire(deadline: .now.advanced(by: .seconds(1800)), owner: owner)
        await observation?.connected(1)
        do {
            try Task.checkCancellation()
            let value = try await operation()
            await observation?.connected(-1)
            await pool.release(lease)
            return value
        } catch {
            await observation?.connected(-1)
            await pool.release(lease)
            throw error
        }
    }

    static func retry(
        observation: DownloadObservation? = nil, ledger: DownloadRangeLedger? = nil,
        initialDelay: Double = 1,
        _ operation: @escaping @Sendable () async throws -> CloudResponse
    ) async throws -> CloudResponse {
        do {
            return try await DownloadRetry.run(
                initialDelay: initialDelay,
                retrying: { attempt in
                    await observation?.stage(.retryWaiting, attempt: attempt)
                },
                backPressure: { status, delay in
                    await ledger?.retry(status: status, delay: delay)
                }
            ) {
                let result = try await operation()
                if result.status == 408 || result.status == 429 || (500...599).contains(result.status) {
                    throw DownloadHTTPFailure(result)
                }
                return result
            }
        } catch let failure as DownloadHTTPFailure {
            if let delay = failure.retryAfter, delay > 0 {
                throw CloudTransportError.rateLimited(until: Date().addingTimeInterval(delay))
            }
            throw CloudTransportError.http(failure.status)
        }
    }
}

struct ObjectDownload: Sendable {
    let request: URLRequest
    let output: URL
    let length: Int64
    let oid: String
    let git: Bool
    let observation: DownloadObservation
    let send: AcceleratedDownload.Send
    var publicProbe: String? = nil
    var budget: DownloadBudget { .shared }
    enum Event: Sendable { case tick, worker }
    struct ProviderFailure: Error { let response: CloudResponse }

    func run() async throws -> CloudResponse {
        let directory = output.deletingLastPathComponent()
        try FileTree.directory(directory)
        let parent = directory.resolvingSymlinksInPath()
        await DownloadMaintenance.shared.visit(parent)
        guard !FileManager.default.fileExists(atPath: output.path) else { throw CloudTransportError.disk }
        let capacity = await budget.connections.capacity()
        let minimum: Int64 = capacity.automatic || publicProbe != nil ? 1 << 20 : 2 << 20
        let staging = parent.appendingPathComponent(".review-\(oid)")
        let files = try DownloadFiles(staging: staging)
        guard
            publicProbe != nil || length >= minimum * 2 || FileManager.default.fileExists(atPath: files.ranges.path)
        else {
            return try await sequential()
        }
        // A concurrent download of identical bytes must not own the same hole
        // journal. The normal cross-process vault lease excludes this case.
        let lock = try DownloadStagingLease(files)
        defer { withExtendedLifetime(lock) {} }
        var tag: String? = publicProbe
        if publicProbe == nil {
            // Release the probe before long-lived range workers start. A hard
            // process exit cannot run the surrounding operation's defer.
            let probe = parent.appendingPathComponent(".review-probe-\(UUID())")
            defer { _ = unlink(probe.path) }
            do {
                let fallback: DownloadFlow.ProbeFallback? =
                    FileManager.default.fileExists(atPath: files.ranges.path)
                    ? nil : .init(output: output, oid: oid, git: git)
                let result = try await AcceleratedDownload.retry(observation: observation) {
                    try await AcceleratedDownload.connection(observation: observation) {
                        await observation.stage(.probing)
                        var read = request
                        read.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                        let flow = DownloadFlow(fallback: fallback)
                        let watcher = watch(flow, probing: true)
                        defer { watcher.cancel() }
                        return try await AcceleratedDownload.$flow.withValue(flow) {
                            try await send(read, .range(destination: probe, start: 0, end: 0, size: length))
                        }
                    }
                }
                if result.status == 200, fallback != nil,
                    try files.size(parent.appendingPathComponent(output.lastPathComponent)) == length
                {
                    await observation.bytes(length, total: length)
                    return result
                }
                if result.status == 206, try files.size(probe) == 1,
                    result.headers["content-range"] == "bytes 0-0/\(length)",
                    result.headers["content-encoding"]?.lowercased() ?? "identity" == "identity"
                {
                    tag = HTTPResumeMetadata.strongETag(result.headers["etag"])
                } else if result.status != 200 && result.status != 416 && result.status != 206 {
                    return result
                }
            } catch CloudTransportError.invalidObject {
                tag = nil
            }
        }
        if let tag {
            do {
                try await parallel(files, etag: tag, minimum: minimum)
                try? files.cleanRanges()
                return CloudResponse(status: 200)
            } catch is RangeRejected {
                try Task.checkCancellation()
                try files.cleanRanges()
            } catch let failure as ProviderFailure {
                return failure.response
            } catch CloudTransportError.invalidObject {
                try files.cleanRanges()
                throw CloudTransportError.invalidObject
            }
        }
        let response = try await sequential(locked: true)
        if response.status == 200 { try? files.cleanRanges() }
        return response
    }

    private func watch(_ flow: DownloadFlow, probing: Bool = false) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                let count = flow.received
                if !probing || count > 1 { await observation.bytes(count, total: length) }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
        }
    }

    func sequential(locked: Bool = false) async throws -> CloudResponse {
        try await AcceleratedDownload.retry(observation: observation, initialDelay: publicProbe == nil ? 1 : 0.2) {
            try await AcceleratedDownload.connection(observation: observation) {
                let flow = DownloadFlow(ownsStagingLease: locked)
                await observation.begin(bytes: 0, total: length)
                let watcher = watch(flow)
                defer { watcher.cancel() }
                let response = try await AcceleratedDownload.$flow.withValue(flow) {
                    try await send(request, .object(destination: output, size: length, oid: oid, git: git))
                }
                if response.status == 200 { await observation.bytes(length, total: length) }
                return response
            }
        }
    }

    func capacity(_ owner: UUID) async -> DownloadPermitPool.Capacity {
        let actual = await budget.connections.capacity(owner)
        // GitHub REST counts range requests against the same API quota.
        guard git else { return actual }
        return .init(
            automatic: actual.automatic, limit: min(4, actual.limit),
            free: min(max(0, 4 - actual.current), actual.free), current: actual.current)
    }

    func parallel(_ files: DownloadFiles, etag: String, minimum: Int64) async throws {
        let owner = UUID()
        let planned = await capacity(owner).limit
        // Git and LFS can resume a reissued action against a trusted OID. An
        // arbitrary public source has no such anchor. Even an unchanged ETag
        // must not join ranges from two differently authorized URLs.
        let source = publicProbe == nil ? "" : request.url?.absoluteString ?? ""
        let file = try DownloadRangeFile(
            files: files, oid: oid, etag: etag, length: length, source: source)
        defer { try? file.handle.close() }
        let initial = file.plan.written
        // The Windows range file allows up to four waves on large objects.
        // Keep live reader admission separate from the number of queued holes.
        let pieces = planned == 1 ? 1 : min(256, planned * 4, max(planned, Int(length / (8 << 20))))
        let intervals = try file.plan.resuming(
            connections: initial == 0 ? pieces : planned, minimum: initial > 0 ? 256 * 1024 : minimum)
        let ledger = DownloadRangeLedger(file: file, ranges: intervals)
        await observation.begin(bytes: initial, total: length)
        do {
            try await schedule(ledger, file: file, owner: owner, tag: etag, initial: initial, planned: planned)
            try Task.checkCancellation()
            guard await ledger.received == length else { throw CloudTransportError.invalidObject }
            await budget.connections.setTarget(nil, for: owner)
            await observation.bytes(length, total: length)
            await observation.stage(.verifying)
            if publicProbe != nil {
                try file.finishPublic(to: output)
            } else {
                try file.finish(to: output, oid: oid, git: git)
            }
        } catch {
            await budget.connections.setTarget(nil, for: owner)
            if await ledger.rejected { throw RangeRejected() }
            if await ledger.received < length {
                // Joining the group precedes the final durable receipt, even
                // when the initiating task has already been cancelled.
                try await Task { try await ledger.save() }.value
                await observation.bytes(await ledger.received, total: length)
            }
            throw error
        }
    }

    func schedule(
        _ ledger: DownloadRangeLedger, file: DownloadRangeFile, owner: UUID, tag: String,
        initial: Int64, planned: Int
    ) async throws {
        let start = ContinuousClock.now
        var controller = DownloadConcurrency(length: length, userFile: !git)
        var previous = initial, originalLimit = planned
        try await withThrowingTaskGroup(of: Event.self) { group in
            var live = 0, tick = true
            defer { group.cancelAll() }
            while true {
                try Task.checkCancellation()
                if tick {
                    let elapsed = start.duration(to: .now).components
                    let ms = Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
                    let state = await ledger.snapshot()
                    let capacity = await capacity(owner)
                    let speed = await budget.bandwidth.status()
                    let target = controller.update(
                        time: ms, bytes: state.bytes,
                        canGrow: state.pending && state.bytes > previous, workers: live, capacity: capacity,
                        transfers: await budget.transfers.activeCount, bandwidth: speed,
                        retries: state.retries, busyWait: state.busy)
                    await budget.connections.setTarget(target, for: owner)
                    await observation.bytes(state.bytes, total: length)
                    previous = state.bytes
                    if capacity.limit > originalLimit && !speed.throttled {
                        try await ledger.expand(to: capacity.limit)
                        originalLimit = capacity.limit
                    } else if !state.pending && !speed.throttled && live > 0 {
                        let workers = max(1, min(target, state.planned))
                        let rate = Double(state.bytes - initial) * 1000 / Double(max(1, ms)) / Double(workers)
                        let nearEnd = length - state.bytes <= length / 100
                        let free =
                            live < (nearEnd ? target : workers) ? max(0, min(target - live, capacity.free)) : 0
                        await ledger.rebalance(spare: free, peerRate: rate, nearEnd: nearEnd)
                    }
                    try await ledger.save(dueOnly: true)
                    tick = false
                    group.addTask {
                        try await Task.sleep(for: .milliseconds(50)); return .tick
                    }
                }
                while live < controller.target, let id = try await ledger.claim(slots: controller.target - live) {
                    live += 1
                    group.addTask {
                        do {
                            try await part(id, ledger: ledger, file: file, owner: owner, etag: tag)
                            try await ledger.complete(id)
                        } catch is RangeRejected { await ledger.reject(); throw RangeRejected() }
                        return .worker
                    }
                }
                guard live > 0, let event = try await group.next() else { return }
                switch event {
                case .worker: live -= 1
                case .tick: tick = true
                }
            }
        }
    }

    func part(_ id: Int, ledger: DownloadRangeLedger, file: DownloadRangeFile, owner: UUID, etag: String)
        async throws
    {
        _ = try await AcceleratedDownload.retry(
            observation: observation, ledger: ledger, initialDelay: publicProbe == nil ? 1 : 0.2
        ) {
            guard let interval = await ledger.interval(id) else { return CloudResponse(status: 206) }
            return try await AcceleratedDownload.connection(owner: owner, observation: observation) {
                let flow = DownloadFlow(file: file, span: interval, validator: etag)
                let target = file.files.ranges.appendingPathComponent("slice-\(UUID())")
                defer { try? FileManager.default.removeItem(at: target) }
                await ledger.reading(id, task: flow)
                do {
                    let http = try await AcceleratedDownload.$flow.withValue(flow) {
                        var read = request
                        read.setValue("bytes=\(interval.from)-\(interval.to)", forHTTPHeaderField: "Range")
                        read.setValue(etag, forHTTPHeaderField: "If-Range")
                        return try await send(
                            read,
                            .range(
                                destination: target, start: interval.from,
                                end: interval.to, size: length))
                    }
                    await ledger.reading(id, task: nil)
                    if http.status == 200 || http.status == 416 { throw RangeRejected() }
                    if http.status == 408 || http.status == 429 || http.status >= 500 { return http }
                    guard http.status == 206 else { throw ProviderFailure(response: http) }
                    guard http.headers["etag"] == etag,
                        http.headers["content-range"] == "bytes \(interval.from)-\(interval.to)/\(length)",
                        flow.received == interval.length
                    else { throw RangeRejected() }
                    return http
                } catch {
                    await ledger.reading(id, task: nil)
                    try Task.checkCancellation()
                    if await ledger.replacing(id) { return CloudResponse(status: 206) }
                    if (error as? CloudTransportError) == .invalidObject { throw RangeRejected() }
                    throw error
                }
            }
        }
    }
}
