import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct RangeRejected: Error {}

/// One body owns one range, one live URLSession task and at most one
/// outstanding bandwidth reservation. The delegate never sleeps on its queue.
final class DownloadFlow: @unchecked Sendable {
    struct ProbeFallback: Sendable {
        let output: URL
        let oid: String
        let git: Bool
    }

    private static let rateLock = NSLock()
    private static var limiting = false
    static func setThrottled(_ enabled: Bool) { rateLock.withLock { limiting = enabled } }

    let fallback: ProbeFallback?
    let ownsStagingLease: Bool
    private let lock = NSLock()
    private let file: DownloadRangeFile?
    private let span: HTTPByteRange?
    private let validator: String?
    private var count: Int64 = 0
    private weak var reader: URLSessionDataTask?
    private var direct: (@Sendable () -> Void)?
    private var chargingDirect = false
    private var finished = false
    private var retiring = false
    private var permitted = false
    private var throttle: Task<Void, Never>?
    private var waitingBytes = 0
    var isSlice: Bool { span != nil }
    var received: Int64 { lock.withLock { count } }
    var reading: Bool {
        lock.withLock {
            (reader != nil || direct != nil) && !finished && !retiring && throttle == nil && !chargingDirect
        }
    }

    init(
        file: DownloadRangeFile? = nil, span: HTTPByteRange? = nil,
        validator: String? = nil, fallback: ProbeFallback? = nil, ownsStagingLease: Bool = false
    ) {
        self.file = file
        self.span = span
        self.validator = validator
        self.fallback = fallback
        self.ownsStagingLease = ownsStagingLease
    }

    func attach(_ task: URLSessionDataTask) -> Bool {
        lock.withLock {
            guard !retiring, !finished else { return false }
            reader = task
            return true
        }
    }

    func attachDirect(_ stop: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock {
            guard !retiring, !finished else { return false }
            direct = stop
            return true
        }
    }

    func consumeDirect(_ bytes: Data) async throws {
        lock.withLock { chargingDirect = true }
        defer { lock.withLock { chargingDirect = false } }
        try await DownloadBudget.shared.bandwidth.consume(bytes.count)
        try lock.withLock {
            guard !retiring, !finished else { throw CancellationError() }
            if let file, let span {
                guard permitted, bytes.count <= span.length - count else { throw RangeRejected() }
                try file.write(bytes, at: span.from + count)
            }
            count += Int64(bytes.count)
        }
    }

    func begin(_ response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else { return }
        guard let span, let file else { return }
        guard response.statusCode == 206,
            response.value(forHTTPHeaderField: "ETag") == validator,
            let range = HTTPContentRange(response.value(forHTTPHeaderField: "Content-Range")),
            range.from == span.from, range.to == span.to, range.length == file.plan.length,
            response.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true,
            response.value(forHTTPHeaderField: "Content-Length").map({ Int64($0) == span.length }) ?? true
        else { throw RangeRejected() }
        lock.withLock { permitted = true }
    }

    func consume(_ bytes: Data, task: URLSessionDataTask) throws {
        try lock.withLock {
            guard !retiring, !finished else { throw CancellationError() }
            if let span, let file {
                guard permitted, bytes.count <= span.length - count else { throw RangeRejected() }
                try file.write(bytes, at: span.from + count)
            }
            count += Int64(bytes.count)
            if !bytes.isEmpty, Self.rateLock.withLock({ Self.limiting }) {
                // URLSession may already have queued data when suspend() is
                // called. Coalesce its byte debt into this task's existing wait.
                waitingBytes += bytes.count
                guard throttle == nil else { return }
                task.suspend()
                throttle = Task { [weak self] in await self?.settle() }
            }
        }
    }

    private func settle() async {
        while !Task.isCancelled {
            let amount = lock.withLock { () -> Int in
                guard waitingBytes > 0, !retiring else {
                    throttle = nil
                    if !finished && !retiring { reader?.resume() }
                    return 0
                }
                defer { waitingBytes = 0 }
                return waitingBytes
            }
            if amount == 0 { return }
            do { try await DownloadBudget.shared.bandwidth.consume(amount) } catch { return }
        }
    }

    func cancel() {
        let active = lock.withLock { () -> (URLSessionDataTask?, Task<Void, Never>?) in
            retiring = true
            waitingBytes = 0
            return (reader, throttle)
        }
        active.1?.cancel()
        active.0?.cancel()
        let stop = lock.withLock { direct }
        stop?()
    }

    func end(failed: Bool) {
        lock.withLock {
            finished = true
            reader = nil
            direct = nil
            if failed {
                waitingBytes = 0
                throttle?.cancel()
            }
        }
    }

    /// Do not publish a file until every buffered byte has been charged.
    /// Cancellation also removes the current token-bucket waiter immediately.
    func drain() async throws {
        let tail = lock.withLock { throttle }
        if let tail {
            await withTaskCancellationHandler(operation: { await tail.value }, onCancel: { self.cancel() })
        }
        try Task.checkCancellation()
    }
}
