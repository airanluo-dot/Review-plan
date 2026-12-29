import Foundation
import StudyCore

extension EnglishRecord {
    /// Attempts linked to explicit vocabulary blocks influence the classroom
    /// schedule on this Mac, without masquerading as uploaded review events.
    public func blockPractice(_ block: UUID? = nil) -> [VaultReviewEvent] {
        var linked = [UUID: UUID]()
        for word in words where !word.archived {
            if let owner = word.reviewBlockID, block == nil || block == owner {
                linked[word.id] = owner
            }
        }
        guard !linked.isEmpty else { return [] }
        return attempts.compactMap {
            guard let subject = linked[$0.wordID] else { return nil }
            return VaultReviewEvent(
                id: $0.id, subjectID: subject, role: "block", date: $0.date, result: $0.feedback)
        }
    }

    public func memory(personal: Personal) throws -> [UUID: ReviewMemory] {
        var byBlock = [UUID: UUID]()
        for word in words {
            if let block = word.reviewBlockID { byBlock[block] = word.id }
        }
        var events = attempts.map(\.event)
        if !byBlock.isEmpty {
            for event in personal.reviewEvents.values {
                guard let word = byBlock[event.subjectID], event.role == "block" else { continue }
                events.append(
                    .init(
                        id: event.id, subjectID: word, role: "block", date: event.date, result: event.result))
            }
        }
        return try ReviewMemory.project(events)
    }

    public func firstDue(personal: Personal) throws -> Date? {
        let schedules = try memory(personal: personal)
        return words.lazy.filter { !$0.archived }.compactMap { schedules[$0.id]?.due }.min()
    }
}

public enum EnglishStage: String, CaseIterable, Sendable {
    case new = "未练习", learning = "学习中", strong = "较稳固", lapsing = "需巩固"

    public static func stage(_ value: ReviewMemory?, now: Date) -> Self {
        guard let value else { return .new }
        if value.lastResult == .again || value.recallEstimate(at: now) < 0.65 { return .lapsing }
        if value.intervalDays >= 14, value.streak >= 3 { return .strong }
        return .learning
    }
}

public struct EnglishPerformance: Equatable, Sendable {
    public private(set) var tested = 0
    public private(set) var correct = 0
    public private(set) var selfRated = 0
    public private(set) var again = 0
    public private(set) var seconds: TimeInterval = 0
    public private(set) var timedAnswers = 0
    public private(set) var timedSeconds: TimeInterval = 0

    public var attempts: Int { tested + selfRated }
    public var accuracy: Double? { tested == 0 ? nil : Double(correct) / Double(tested) }
    public var meanResponse: Double? { timedAnswers == 0 ? nil : timedSeconds / Double(timedAnswers) }

    mutating func add(_ attempt: EnglishAttempt) {
        seconds += attempt.duration
        if let answer = attempt.correct {
            tested += 1
            if answer { correct += 1 }
            if attempt.duration > 0 {
                timedAnswers += 1
                timedSeconds += attempt.duration
            }
        } else {
            selfRated += 1
        }
        if attempt.feedback == .again { again += 1 }
    }
}

public struct EnglishStatistics: Sendable {
    public enum Period: String, Sendable, CaseIterable {
        case day = "日", week = "周", month = "月", year = "年"
        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            case .year: .year
            }
        }
    }

    public struct Bucket: Identifiable, Sendable {
        public let id: Date
        public let value: EnglishPerformance
    }

    public let total: EnglishPerformance
    public let byMode: [EnglishPractice: EnglishPerformance]
    public let byWord: [UUID: EnglishPerformance]
    public let trend: [Bucket]
    public let stages: [EnglishStage: Int]
    public let due: [UUID]
    public let overdue: Int
    public let nextDate: Date?

    public init(
        words: [EnglishWord], attempts: [EnglishAttempt], memory: [UUID: ReviewMemory],
        now: Date = .now, calendar: Calendar = .current, period: Period = .week
    ) throws {
        guard let day = calendar.dateInterval(of: .day, for: now) else {
            throw ContentError("英语", "无法确定今天的日期。")
        }
        var total = EnglishPerformance()
        var byMode = [EnglishPractice: EnglishPerformance]()
        var byWord = [UUID: EnglishPerformance]()
        var buckets = [Date: EnglishPerformance]()
        var levels = [EnglishStage: Int](), pending = [(UUID, Date)]()
        var next: Date?
        let scope = Set(words.map(\.id))
        var currentBucket: DateInterval?
        for attempt in attempts where scope.contains(attempt.wordID) {
            try Task.checkCancellation()
            if currentBucket.map({ attempt.date >= $0.start && attempt.date < $0.end }) != true {
                currentBucket = calendar.dateInterval(of: period.component, for: attempt.date)
            }
            guard let date = currentBucket?.start else {
                throw ContentError("英语", "无法确定练习时段。")
            }
            total.add(attempt)
            byMode[attempt.mode, default: .init()].add(attempt)
            byWord[attempt.wordID, default: .init()].add(attempt)
            buckets[date, default: .init()].add(attempt)
        }
        for word in words where !word.archived {
            let value = memory[word.id]
            levels[EnglishStage.stage(value, now: now), default: 0] += 1
            if let value {
                if value.due < day.end {
                    pending.append((word.id, value.due))
                } else {
                    next = min(next ?? value.due, value.due)
                }
            }
        }
        self.total = total
        self.byMode = byMode
        self.byWord = byWord
        self.trend = buckets.map { Bucket(id: $0.key, value: $0.value) }.sorted { $0.id < $1.id }
        self.stages = levels
        self.due = pending.sorted { $0.1 == $1.1 ? $0.0.uuidString < $1.0.uuidString : $0.1 < $1.1 }.map(\.0)
        self.overdue = pending.lazy.filter { $0.1 < day.start }.count
        self.nextDate = next
    }
}
