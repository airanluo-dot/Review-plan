import Foundation
import StudyCore

/// A local projection of immutable v1 feedback. It is deliberately absent from
/// the wire format. Older clients can still replay the same events with v1.
public struct ReviewMemory: Equatable, Sendable {
    public static let version = 2
    public private(set) var lastReview: Date
    public private(set) var intervalDays = 1
    public private(set) var attempts = 0
    public private(set) var lapses = 0
    public private(set) var streak = 0
    public private(set) var difficulty = 0.5
    public private(set) var lastResult: VaultReviewEvent.Result

    public var due: Date { lastReview.addingTimeInterval(Double(intervalDays) * 86_400) }

    /// A heuristic for prioritising practice, not a measured recall probability.
    /// Use the actual elapsed interval rather than calendar boundaries or DST.
    public func recallEstimate(at date: Date) -> Double {
        let age = date.timeIntervalSince(lastReview) / 86_400
        guard age.isFinite else { return 0 }
        let baseline = lastResult == .again ? 0.55 : lastResult == .hard ? 0.8 : 1
        return baseline * pow(0.84, max(0, age) / Double(intervalDays))
    }

    public static func project(_ events: [VaultReviewEvent]) throws -> [UUID: Self] {
        // Keep offsets into this immutable input only. Local attempts are
        // usually already chronological, while merged device histories can
        // arrive in arbitrary order and may contain the same event twice.
        var unique = [UUID: Int]()
        var order = [Int]()
        var roles = [UUID: String]()
        var needsSort = false
        order.reserveCapacity(events.count)
        unique.reserveCapacity(events.count)
        func precedes(_ first: Int, _ second: Int) -> Bool {
            let a = events[first], b = events[second]
            return a.date == b.date ? a.id.uuidString < b.id.uuidString : a.date < b.date
        }
        for index in events.indices {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let event = events[index]
            guard event.id != event.subjectID, EventClock.valid(event.date),
                PortableRecord.roles.contains(event.role), roles[event.id] == nil, unique[event.subjectID] == nil,
                roles[event.subjectID].map({ $0 == event.role }) ?? true
            else { throw ContentError("复习记录", "记录的编号、类型或时间有冲突。请检查原始记录。") }
            if let prior = unique[event.id] {
                guard events[prior] == event else { throw ContentError("复习记录", "同一记录编号包含不同反馈。") }
                continue
            }
            if !needsSort, let prior = order.last, precedes(index, prior) { needsSort = true }
            unique[event.id] = index
            order.append(index)
            roles[event.subjectID] = event.role
        }
        if needsSort { order.sort(by: precedes) }
        var projection = [UUID: Self]()
        projection.reserveCapacity(roles.count)
        for offset in order.indices {
            if offset.isMultiple(of: 256) { try Task.checkCancellation() }
            let event = events[order[offset]]
            projection[event.subjectID, default: .init(event)].advance(event)
        }
        return projection
    }

    private init(_ event: VaultReviewEvent) {
        lastReview = event.date
        lastResult = event.result
    }

    private mutating func advance(_ event: VaultReviewEvent) {
        let elapsed = max(0, event.date.timeIntervalSince(lastReview) / 86_400)
        let spacing = min(1.5, elapsed / Double(intervalDays))
        let target: Double
        switch event.result {
        case .again: target = 1
        case .hard: target = 0.82
        case .good: target = 0.33
        case .easy: target = 0.05
        }
        let weight = attempts == 0 ? 0.45 : 0.28
        difficulty += (target - difficulty) * weight
        if event.result == .again {
            if attempts > 0 { lapses += 1 }
            intervalDays = 1
            streak = 0
        } else if event.result == .hard {
            // Repeated hesitation shortens a long interval even if no answer
            // was scored as a complete lapse.
            intervalDays = max(1, Int((Double(intervalDays) * (1.05 - 0.55 * difficulty)).rounded()))
            streak = 0
        } else {
            let easy = event.result == .easy
            if attempts == 0 {
                intervalDays = easy ? 4 : 2
                streak = 1
            } else if elapsed < 0.5 {
                // Rehearsal in one sitting is weak evidence of retention.
                // Allow graduation from the first day, but no repeated doubling.
                intervalDays = max(intervalDays, 2)
            } else {
                streak += 1
                let confidence = (easy ? 2.1 : 1.45) - difficulty
                let growth = 1 + confidence * spacing + min(0.3, Double(streak - 1) * 0.05)
                intervalDays = min(365, max(2, Int((Double(intervalDays) * growth).rounded())))
            }
        }
        lastReview = event.date
        lastResult = event.result
        attempts += 1
    }
}
