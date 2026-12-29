import Foundation
import StudyCore

/// A read-only projection. IDs, grades and event times remain in Personal;
/// words, explanations and examples always come from the current catalog.
public struct ReviewStudy: Sendable {
    public struct Item: Identifiable, Sendable {
        public let block: StudyBlock
        public let lessonID: UUID
        public let context: String
        public let vocabulary: Bool
        public let due: Date?
        public var id: UUID { block.id }

        /// Never use the full block summary for a recall prompt. Prefer the
        /// authored headword (including phrases), then a conservative first word.
        public var title: String {
            guard vocabulary else {
                let text = block.summary.prefix(90)
                return text.isEmpty ? "未填写内容" : String(text)
            }
            let line = String(block.text.prefix(256)).split(whereSeparator: \.isNewline).first ?? ""
            let lead = line.drop { $0.isWhitespace || $0 == "#" }
            for marker in ["**", "__"] where lead.hasPrefix(marker) {
                let rest = lead.dropFirst(2)
                if let end = rest.range(of: marker)?.lowerBound, end != rest.startIndex {
                    return String(rest[..<end])
                }
            }
            let word = lead.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || "'-".contains($0)) }
            return word.isEmpty ? "回忆这个词条的释义" : String(word)
        }
    }

    public struct Statistics: Sendable {
        public let total: Int
        public let dueToday: Int
        public let mastered: Int
        public let reviewed: Int
        public let events: Int
        public let feedback: [VaultReviewEvent.Result: Int]
    }

    public let subjects: [UUID: Item]
    public let today: [Item]
    public let overdue: [Item]
    public let words: [Item]
    public let statistics: Statistics
    public let history: [VaultReviewEvent]

    /// Adaptive scheduling uses elapsed seconds. Only the grouping of dates uses the
    /// local calendar, so a change of time zone never rewrites review history.
    public init(
        catalog: Catalog, personal: Personal, now: Date, calendar: Calendar,
        course: UUID? = nil, unit: UUID? = nil, todayOnly: Bool = false,
        includeHistory: Bool = false, historyOf block: UUID? = nil, english: EnglishRecord = .init()
    ) throws {
        guard let day = calendar.dateInterval(of: .day, for: now) else {
            throw ContentError("复习", "无法确定今天的时间范围。")
        }
        let events = personal.reviewEvents.values
        // Local quizzes influence suggestions only. Do not count them as
        // remotely shareable feedback in the history or delivery UI.
        let due = try ReviewMemory.project(Array(events) + english.blockPractice()).mapValues(\.due)
        var lookup = [UUID: Item](), words = [Item](), pending = [Item]()
        var mastered = 0, dueToday = 0
        for lesson in catalog.lessons {
            try Task.checkCancellation()
            if let course, lesson.course.id != course { continue }
            if let unit, lesson.unit.id != unit { continue }
            for module in lesson.modules {
                let vocabulary = module.header.kind == "vocabulary" && !module.header.isReadOnly
                let context = [lesson.course.title, lesson.unit.title, lesson.title, module.title]
                    .joined(separator: " › ")
                for content in module.blocks where vocabulary || due[content.id] != nil {
                    let next = due[content.id]
                    let item = Item(
                        block: content, lessonID: lesson.id, context: context, vocabulary: vocabulary, due: next)
                    lookup[item.id] = item
                    if let next, next < day.end { pending.append(item) }
                    if vocabulary {
                        words.append(item)
                        if personal.entry(content.id).mastery == .mastered { mastered += 1 }
                        if let next, next >= day.start, next < day.end { dueToday += 1 }
                    }
                }
            }
        }
        var reviewed = Set<UUID>(), feedback = [VaultReviewEvent.Result: Int](), history = [VaultReviewEvent]()
        for event in events {
            try Task.checkCancellation()
            let item = lookup[event.subjectID]
            // Removed objects remain in complete history, without an unsafe
            // jump to a similarly named replacement or inclusion in word counts.
            if includeHistory, item != nil || (course == nil && unit == nil),
                block == nil || block == event.subjectID
            {
                history.append(event)
            }
            if item?.vocabulary == true, !todayOnly || (event.date >= day.start && event.date < day.end) {
                reviewed.insert(event.subjectID)
                feedback[event.result, default: 0] += 1
            }
        }
        subjects = lookup
        today = pending.sorted {
            let a = $0.due ?? .distantFuture, b = $1.due ?? .distantFuture
            return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
        }
        overdue = Array(today.prefix { ($0.due ?? .distantFuture) < day.start })
        self.words = words
        statistics = Statistics(
            total: words.count, dueToday: dueToday, mastered: mastered, reviewed: reviewed.count,
            events: feedback.values.reduce(0, +), feedback: feedback)
        self.history = history.sorted(by: VaultReviewEvent.newestFirst)
    }
}

extension VaultReviewEvent {
    static func newestFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.date == rhs.date ? lhs.id.uuidString > rhs.id.uuidString : lhs.date > rhs.date
    }
}
