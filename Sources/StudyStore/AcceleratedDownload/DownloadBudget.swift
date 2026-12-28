// Adapted for ReviewPlan from DropSpace 762419298d (Apache-2.0).
// Original download engine derived from NovaClip (MIT). See Docs/Sync/ThirdParty.
// Modified for scoped GitHub/LFS requests, pinned objects and native backpressure.
import Foundation

/// Admit the oldest eligible waiter. A rate-limited transfer cannot block
/// another owner. Lowering a ceiling never interrupts a request already writing.
public actor DownloadPermitPool {
    private struct Waiter {
        let id: UUID, owner: UUID?
        let deadline: ContinuousClock.Instant?
        let continuation: CheckedContinuation<UUID, any Error>
    }
    struct Capacity: Sendable {
        let automatic: Bool, limit: Int, free: Int, current: Int
    }
    private var limit: Int
    private var automatic = false
    private var active = Set<UUID>()
    private var owners: [UUID: UUID] = [:]
    private var counts: [UUID: Int] = [:]
    private var targets: [UUID: Int] = [:]
    private var waiting: [Waiter] = []
    private let now: @Sendable () -> ContinuousClock.Instant
    public init(limit: Int) {
        self.limit = max(1, limit)
        now = { .now }
    }
    init(limit: Int, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.limit = max(1, limit)
        self.now = now
    }
    var queuedCount: Int { waiting.count }
    public var activeCount: Int { active.count }
    public var configuredLimit: Int { limit }
    public func setLimit(_ value: Int, automatic: Bool = false) throws {
        guard (1...256).contains(value) else { throw CloudTransportError.invalidObject }
        self.automatic = automatic; limit = automatic ? 256 : value; admit()
    }
    func capacity(_ owner: UUID? = nil) -> Capacity {
        .init(
            automatic: automatic, limit: limit, free: max(0, limit - active.count),
            current: owner.flatMap { counts[$0] } ?? 0)
    }
    func setTarget(_ target: Int?, for owner: UUID) {
        targets[owner] = target; admit()
    }
    private func eligible(_ owner: UUID?) -> Bool {
        guard let owner, let target = targets[owner] else { return true }
        return counts[owner, default: 0] < target
    }
    private func reserve(_ id: UUID, owner: UUID?) {
        active.insert(id)
        if let owner { owners[id] = owner; counts[owner, default: 0] += 1 }
    }
    public func acquire(deadline: ContinuousClock.Instant? = nil, owner: UUID? = nil) async throws -> UUID {
        try Task.checkCancellation(); let id = UUID()
        if let deadline, now() >= deadline { throw URLError(.timedOut) }
        if active.count < limit && eligible(owner) { reserve(id, owner: owner); return id }
        let expiry = deadline.map { deadline in
            Task {
                do { try await Task.sleep(until: deadline, clock: .continuous); cancel(id, timedOut: true) } catch {
                }
            }
        }
        defer { expiry?.cancel() }
        let granted: UUID = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(.init(id: id, owner: owner, deadline: deadline, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        // Cancellation can race the delivery of an already reserved permit.
        // The next eligible waiter must be admitted even in this interval.
        guard !Task.isCancelled else {
            release(granted)
            throw CancellationError()
        }
        return granted
    }
    public func release(_ id: UUID) {
        active.remove(id)
        if let owner = owners.removeValue(forKey: id) {
            counts[owner, default: 1] -= 1
            if counts[owner] == 0 { counts[owner] = nil }
        }
        admit()
    }
    private func cancel(_ id: UUID, timedOut: Bool = false) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        let continuation = waiting.remove(at: index).continuation
        if timedOut {
            continuation.resume(throwing: URLError(.timedOut))
        } else {
            continuation.resume(throwing: CancellationError())
        }
    }
    private func admit() {
        while active.count < limit, let index = waiting.firstIndex(where: { eligible($0.owner) }) {
            let waiter = waiting.remove(at: index)
            // A sleeping timer can resume late under heavy I/O or after
            // system sleep. Check the deadline on the grant path as well.
            if let deadline = waiter.deadline, now() >= deadline {
                waiter.continuation.resume(throwing: URLError(.timedOut))
                continue
            }
            reserve(waiter.id, owner: waiter.owner); waiter.continuation.resume(returning: waiter.id)
        }
    }
}

/// A single FIFO token bucket shared by all requests, vaults and read-only sources.
/// Only the head of the queue schedules a wakeup, even at 256 connections.
public actor DownloadBandwidth {
    private struct Waiter {
        let id: UUID
        var remaining: Int
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var rate: Int64 = 0
    private var tokens: Double = 1
    private var updated = ContinuousClock.now
    private var lastWait: ContinuousClock.Instant?
    private var waiting: [Waiter] = []
    private var timer: Task<Void, Never>?
    private let sharedReceiver: Bool
    public init() { sharedReceiver = false }
    fileprivate init(sharedReceiver: Bool) { self.sharedReceiver = sharedReceiver }
    private var capacity: Double { max(1, Double(rate) / 10) }
    func status() -> (rate: Int64, throttled: Bool) {
        (rate, lastWait.map { $0.duration(to: .now) < .seconds(1) } ?? false)
    }
    public func setLimit(_ value: Int64) throws {
        guard (0...1_073_741_824).contains(value) else { throw CloudTransportError.invalidObject }
        guard value != rate else { return }
        rate = value; tokens = capacity; updated = .now; lastWait = nil
        if sharedReceiver { DownloadFlow.setThrottled(value > 0) }
        grant()
    }
    public func consume(_ count: Int) async throws {
        guard count >= 0 else { throw CloudTransportError.invalidObject }
        try Task.checkCancellation()
        guard rate > 0, count > 0 else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(.init(id: id, remaining: count, continuation: continuation))
                if waiting.count == 1 { grant() }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }
    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        if index == 0 { grant() }
    }
    private func grant() {
        timer?.cancel(); timer = nil
        let now = ContinuousClock.now, elapsed = updated.duration(to: now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        tokens = min(capacity, tokens + seconds * Double(rate)); updated = now
        while !waiting.isEmpty {
            if rate > 0 {
                let granted = min(waiting[0].remaining, Int(tokens))
                waiting[0].remaining -= granted; tokens -= Double(granted)
                if waiting[0].remaining > 0 {
                    lastWait = now
                    let target = min(Double(waiting[0].remaining), max(1, capacity * 0.8))
                    let delay = max(0.001, (target - tokens) / Double(rate))
                    timer = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                        await self?.grant()
                    }
                    return
                }
            }
            waiting.removeFirst().continuation.resume()
        }
    }
}

public final class DownloadBudget: Sendable {
    public let transfers = DownloadPermitPool(limit: 2)
    public let connections = DownloadPermitPool(limit: 64)
    public let bandwidth: DownloadBandwidth
    private let settingsAccess = DownloadPermitPool(limit: 1)
    public init() { bandwidth = DownloadBandwidth() }
    private init(sharedReceiver: Bool) { bandwidth = DownloadBandwidth(sharedReceiver: sharedReceiver) }
    public static let shared = DownloadBudget(sharedReceiver: true)
    public func configure(_ settings: DownloadSettings) async throws {
        guard (1...3).contains(settings.files), (1...256).contains(settings.connections),
            (0...1024).contains(settings.speedMiB)
        else { throw CloudTransportError.capacity }
        // Serialize concurrent preference changes. Otherwise the three actor
        // updates can interleave and leave a combination the user never chose.
        let lease = try await settingsAccess.acquire()
        do {
            try await bandwidth.setLimit(Int64(settings.speedMiB) << 20)
            try await connections.setLimit(settings.connections, automatic: settings.automatic)
            try await transfers.setLimit(settings.files)
        } catch {
            await settingsAccess.release(lease)
            throw error
        }
        await settingsAccess.release(lease)
    }
}

public struct DownloadSettings: Codable, Equatable, Sendable {
    public var automatic = true
    public var files = 2
    public var connections = 64
    public var speedMiB = 0
    public init() {}
}
