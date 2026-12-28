import Foundation

/// Shared by all transport instances for a GitHub user (including separate
/// windows and vaults). No polling timer can bypass a server cooldown.
actor CloudRequestBudget {
    static let shared = CloudRequestBudget(cooldownDirectory: CloudCooldowns.applicationDirectory)
    enum Lane: Hashable {
        case read, mutation, lfs, lfsObject, signedPart, identity
        var width: Int {
            switch self {
            case .read: return 4
            case .mutation, .identity: return 1
            case .lfs, .lfsObject: return 2
            case .signedPart: return 256
            }
        }
    }

    private struct Key: Hashable { let account: Int64; let lane: Lane }
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    private struct Queue {
        var active = 0
        var waiting: [Waiter] = []
    }

    private struct State {
        var retryAt = Date.distantPast
        var nextMutation = Date.distantPast
        var nextPoll = [String: Date]()
        var secondaryFailures = 0
        var window = Date.distantPast
        var requestCount = 0
    }

    private var queues = [Key: Queue]()
    private var states = [Int64: State]()
    private let interval: TimeInterval
    private let now: @Sendable () -> Date
    private let minuteBudget: Int
    private let cooldowns: CloudCooldowns?

    /// The count is sufficient for admission diagnostics. The queue never
    /// exposes a credential or a pending request to observers.
    func waiting(userID: Int64, lane: Lane) -> Int {
        queues[Key(account: userID, lane: lane)]?.waiting.count ?? 0
    }

    init(
        mutationInterval: TimeInterval = 1, minuteBudget: Int = 480,
        cooldownDirectory: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.interval = mutationInterval
        self.now = now
        self.minuteBudget = minuteBudget
        cooldowns = cooldownDirectory.map { CloudCooldowns(directory: $0) }
    }

    /// A logical object owns a single permit from Batch through the last
    /// action. Signed storage shards use the downloader's global connection
    /// pool and never acquire additional logical-object permits.
    func withLFSObject<T: Sendable>(
        userID: Int64, operation: @Sendable () async throws -> T
    ) async throws -> T {
        let key = Key(account: userID, lane: .lfsObject)
        try await acquire(key)
        defer { release(key) }
        try Task.checkCancellation()
        return try await operation()
    }

    func execute(
        userID: Int64, lane: Lane, pollKey: String?,
        request: @Sendable () async throws -> CloudResponse
    ) async throws -> CloudResponse {
        let (response, _) = try await executeAuthorized(
            userID: userID, lane: lane, pollKey: pollKey, credential: { () }
        ) { _ in try await request() }
        return response
    }

    /// Materialize a credential only after lane admission and mutation spacing.
    /// A refresh may suspend, so another lane can install a cooldown before
    /// the final reservation. Return the actual grant for one controlled 401.
    func executeAuthorized<Grant: Sendable>(
        userID: Int64, lane: Lane, pollKey: String?,
        credential: @Sendable () async throws -> Grant,
        request: @Sendable (Grant) async throws -> CloudResponse
    ) async throws -> (CloudResponse, Grant) {
        let key = Key(account: userID, lane: lane)
        try await acquire(key)
        defer { release(key) }
        try Task.checkCancellation()
        if lane == .mutation {
            let gap = (states[userID]?.nextMutation ?? .distantPast).timeIntervalSince(now())
            if gap > 0 { try await Task.sleep(for: .seconds(min(gap, interval))) }
        }
        try checkAdmission(userID: userID, lane: lane, pollKey: pollKey, date: now())
        let grant = try await credential()
        try Task.checkCancellation()
        try reserve(userID: userID, lane: lane, pollKey: pollKey)
        let response = try await request(grant)
        try observe(response, userID: userID, pollKey: pollKey)
        return (response, grant)
    }

    private func acquire(_ key: Key) async throws {
        try Task.checkCancellation()
        if (queues[key]?.active ?? 0) < key.lane.width {
            queues[key, default: Queue()].active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queues[key, default: Queue()].waiting.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(key, id: id) }
        }
    }

    private func cancel(_ key: Key, id: UUID) {
        guard let index = queues[key]?.waiting.firstIndex(where: { $0.id == id }) else { return }
        queues[key]?.waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func release(_ key: Key) {
        if queues[key]?.waiting.isEmpty == false {
            queues[key]?.waiting.removeFirst().continuation.resume()
        } else {
            queues[key]?.active -= 1
            if queues[key]?.active == 0 { queues[key] = nil }
        }
    }

    private func checkAdmission(userID: Int64, lane: Lane, pollKey: String?, date: Date) throws {
        var state = states[userID, default: State()]
        if let cooldowns {
            do {
                let saved = try cooldowns.deadline(userID: userID, now: date) ?? .distantPast
                if saved > state.retryAt {
                    state.retryAt = saved
                    states[userID] = state
                } else if saved < state.retryAt, state.retryAt > date {
                    // A transient storage failure must not leave a restored
                    // directory without the still-active in-memory deadline.
                    state.retryAt = persist(state.retryAt, userID: userID, at: date)
                    states[userID] = state
                }
            } catch {
                // Preserve a known deadline even when disk access is lost.
                // Never silently issue a request past a damaged account record.
                if state.retryAt <= date { throw CloudTransportError.disk }
            }
        }
        let deadline = max(state.retryAt, pollKey.flatMap { state.nextPoll[$0] } ?? .distantPast)
        guard date >= deadline else { throw CloudTransportError.rateLimited(until: deadline) }
        if lane != .signedPart, state.requestCount >= minuteBudget, state.window.addingTimeInterval(60) > date {
            throw CloudTransportError.rateLimited(until: state.window.addingTimeInterval(60))
        }
    }

    private func reserve(userID: Int64, lane: Lane, pollKey: String?) throws {
        let date = now()
        try checkAdmission(userID: userID, lane: lane, pollKey: pollKey, date: date)
        var state = states[userID, default: State()]
        // Provider storage requests are not GitHub REST calls. They still
        // honor rate limits and all response cooldowns in observe().
        if lane == .signedPart { return }
        if state.window.addingTimeInterval(60) <= date {
            state.window = date
            state.requestCount = 0
            state.nextPoll = state.nextPoll.filter { $0.value > date }
        }
        guard state.requestCount < minuteBudget else {
            throw CloudTransportError.rateLimited(until: state.window.addingTimeInterval(60))
        }
        state.requestCount += 1
        if lane == .mutation { state.nextMutation = date.addingTimeInterval(interval) }
        states[userID] = state
    }

    private func observe(_ response: CloudResponse, userID: Int64, pollKey: String?) throws {
        let date = now()
        var state = states[userID, default: State()]
        let headers = response.headers
        if let pollKey, let seconds = Self.seconds(headers["x-poll-interval"]) {
            state.nextPoll[pollKey] = max(state.nextPoll[pollKey] ?? .distantPast, date.addingTimeInterval(seconds))
        }
        let exhausted = headers["x-ratelimit-remaining"] == "0"
        let rateError =
            response.status == 429
            || (response.status == 403
                && (exhausted || headers["retry-after"] != nil || response.message.contains("rate limit")
                    || response.message.contains("abuse detection")))
        if exhausted || rateError || (response.status >= 500 && headers["retry-after"] != nil) {
            let retry = Self.retryAfter(headers["retry-after"], now: date)
            let reset =
                exhausted ? Self.seconds(headers["x-ratelimit-reset"]).map(Date.init(timeIntervalSince1970:)) : nil
            let explicit = max(retry ?? .distantPast, reset ?? .distantPast)
            let backoff: TimeInterval = 60 * Double(1 << min(6, state.secondaryFailures))
            state.retryAt = max(state.retryAt, explicit > date ? explicit : date.addingTimeInterval(backoff))
            state.retryAt = persist(state.retryAt, userID: userID, at: date)
            state.secondaryFailures = min(6, state.secondaryFailures + 1)
            states[userID] = state
            // The last successful request still counts. Only subsequent work pauses.
            if response.status >= 400 { throw CloudTransportError.rateLimited(until: state.retryAt) }
        } else {
            if state.retryAt <= date, (200..<300).contains(response.status) { state.secondaryFailures = 0 }
            states[userID] = state
        }
    }

    func pause(userID: Int64, seconds: TimeInterval = 60, retryAfter: String? = nil) -> CloudTransportError {
        let date = now()
        // GraphQL and LFS Batch may report rate rejection in a 200 body.
        // Preserve their header rather than replacing it with a shorter default.
        let explicit = Self.retryAfter(retryAfter, now: date) ?? .distantPast
        let requested = max(
            states[userID]?.retryAt ?? .distantPast, explicit > date ? explicit : date.addingTimeInterval(seconds))
        let retryAt = persist(requested, userID: userID, at: date)
        states[userID, default: State()].retryAt = retryAt
        return .rateLimited(until: retryAt)
    }

    private func persist(_ deadline: Date, userID: Int64, at date: Date) -> Date {
        // A successful mutation may have consumed the final request. A disk
        // failure here must not turn its acknowledgement into a duplicate write.
        (try? cooldowns?.deadline(userID: userID, now: date, extending: deadline)) ?? deadline
    }

    private static func seconds(_ value: String?) -> TimeInterval? {
        guard let value, let seconds = Int64(value), (0...253_402_300_799).contains(seconds) else { return nil }
        return TimeInterval(seconds)
    }

    private static func retryAfter(_ value: String?, now: Date) -> Date? {
        guard let value else { return nil }
        if let seconds = seconds(value) { return now.addingTimeInterval(seconds) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: value)
    }
}
