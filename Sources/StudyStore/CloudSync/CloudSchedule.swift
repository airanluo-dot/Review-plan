import Foundation

/// Dates here are scheduling inputs only. No device clock ever decides a merge.
public struct CloudSchedule: Sendable {
    public enum Signal: Sendable { case launch, foreground, wake, online, event, manual, edit, retry }
    public private(set) var dirtySince: Date?
    public private(set) var latestEdit: Date?
    public private(set) var urgent: Date?
    public private(set) var retry: Date?
    public private(set) var lastCheck: Date?
    public private(set) var failures = 0
    private var retryAfterOffline = false

    public init() {}

    public mutating func receive(_ signal: Signal, time: Date) {
        switch signal {
        case .edit:
            if dirtySince == nil { dirtySince = time }
            latestEdit = time
        case .manual:
            urgent = time
            retry = nil
        case .online:
            // A restored path invalidates a local offline backoff only.
            // next() still applies a later server deadline to every signal.
            if retryAfterOffline {
                failures = 0
                retry = nil
                retryAfterOffline = false
            }
            urgent = min(urgent ?? time, time)
        case .wake, .foreground, .launch:
            urgent = min(urgent ?? time, time)
        case .event:
            // Collapse a short push burst, but never postpone an earlier poll.
            urgent = min(urgent ?? .distantFuture, time.addingTimeInterval(2))
        case .retry:
            urgent = min(urgent ?? .distantFuture, time.addingTimeInterval(1))
        }
    }

    public func next(lowPower: Bool, active: Bool, serverDeadline: Date?) -> Date? {
        let poll: TimeInterval = lowPower ? 300 : (active ? 60 : 240)
        var choices = [urgent, retry, lastCheck?.addingTimeInterval(poll)].compactMap { $0 }
        if let start = dirtySince, let edit = latestEdit {
            let foreground = active && !lowPower
            choices.append(
                min(
                    start.addingTimeInterval(foreground ? 60 : 120),
                    edit.addingTimeInterval(foreground ? 15 : 60)))
        }
        guard let first = choices.min() else { return nil }
        return max(first, retry ?? .distantPast, serverDeadline ?? .distantPast)
    }

    public mutating func started(time: Date) {
        dirtySince = nil; latestEdit = nil; urgent = nil; retry = nil; lastCheck = time
        retryAfterOffline = false
    }

    public mutating func finished(time: Date, failed: Bool, jitter: Double = 1, offline: Bool = false) {
        retryAfterOffline = failed && offline
        lastCheck = time
        if failed {
            failures = min(failures + 1, 10)
            let delay = min(3600, 5 * pow(2, Double(failures - 1))) * min(1.1, max(0.9, jitter))
            retry = time.addingTimeInterval(delay)
        } else {
            failures = 0
            retry = nil
        }
    }
}
