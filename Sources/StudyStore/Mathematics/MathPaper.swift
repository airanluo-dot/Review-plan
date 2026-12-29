import Foundation
import StudyCore

public struct MathResponse: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID { problem.id }
    public let problem: MathProblem
    public fileprivate(set) var text = ""
    public fileprivate(set) var correct: Bool?

    public init(problem: MathProblem) { self.problem = problem }
}

public struct MathStudyPeriod: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date
}

public struct MathPaper: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let start: Date
    public let minutes: Int?
    public private(set) var submitted: Date?
    public private(set) var responses: [MathResponse]
    public private(set) var periods = [MathStudyPeriod]()
    public var activeTime: TimeInterval { periods.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } }

    /// A timed exam keeps its wall-clock deadline while focus statistics count
    /// only the intervals during which its answer window was active.
    public mutating func recordStudy(from date: Date, to end: Date) {
        guard submitted == nil, EventClock.valid(date), EventClock.valid(end) else { return }
        let first = max(start, date, periods.last?.end ?? start)
        let last = min(end, deadline ?? end)
        guard first < last, last.timeIntervalSince(first) <= 86_400 else { return }
        periods.append(.init(start: first, end: last))
    }

    public var deadline: Date? { minutes.map { start.addingTimeInterval(Double($0) * 60) } }
    public var correctCount: Int { responses.filter { $0.correct == true }.count }
    public var pendingCount: Int { responses.filter { $0.correct == nil }.count }

    /// Do not turn a subjective or ungraded answer into a zero.
    public var score: Double? {
        guard submitted != nil, pendingCount == 0, !responses.isEmpty else { return nil }
        return 100 * Double(correctCount) / Double(responses.count)
    }

    public init(
        id: UUID = UUID(), title: String, problems: [MathProblem], start: Date = Date(), minutes: Int? = nil
    ) throws {
        self.id = id
        self.title = title
        self.start = start
        self.minutes = minutes
        responses = problems.map(MathResponse.init(problem:))
        try validate()
    }

    public func canAnswer(at date: Date) -> Bool {
        submitted == nil && date >= start && (deadline.map { date < $0 } ?? true)
    }

    public mutating func answer(_ id: UUID, text: String, at date: Date = Date()) throws {
        guard canAnswer(at: date), let index = responses.firstIndex(where: { $0.id == id }) else {
            throw ContentError("试卷", "该题不存在、试卷未开始或已停止作答。")
        }
        guard text.utf8.count <= 65_536 else { throw ContentError("试卷", "答案过长，请缩短后提交。") }
        responses[index].text = text
    }

    /// The application grades only answers it can prove. A nil result means
    /// “check against the worked answer”, not a failure of the student.
    public mutating func submit(
        at date: Date = Date(), grade: (MathProblem, String) -> Bool?
    ) throws {
        guard submitted == nil, date >= start, EventClock.valid(date) else {
            throw ContentError("试卷", "试卷已交卷或提交时间无效。")
        }
        submitted = min(date, deadline ?? date)
        for i in responses.indices {
            let response = responses[i]
            responses[i].correct =
                response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? false : grade(response.problem, response.text)
        }
    }

    public mutating func mark(_ id: UUID, correct: Bool) throws {
        guard submitted != nil, let index = responses.firstIndex(where: { $0.id == id }),
            responses[index].correct == nil
        else { throw ContentError("试卷", "只能给已交卷且待核对的题目评分。") }
        responses[index].correct = correct
    }

    func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 1024,
            (1...100).contains(responses.count),
            Set(responses.map(\.id)).count == responses.count, EventClock.valid(start),
            minutes.map({ (1...360).contains($0) }) ?? true,
            deadline.map(EventClock.valid) ?? true,
            submitted.map({ $0 >= start && $0 <= (deadline ?? $0) && EventClock.valid($0) }) ?? true
        else { throw ContentError("试卷", "请核对试卷标题、题量、重复编号和时间。") }
        var cursor = start
        for period in periods {
            guard EventClock.valid(period.start), EventClock.valid(period.end), period.start >= cursor,
                period.start < period.end, period.end.timeIntervalSince(period.start) <= 86_400,
                period.end <= (submitted ?? deadline ?? period.end)
            else { throw ContentError("试卷", "作答时段无效，请检查系统时间。") }
            cursor = period.end
        }
        for item in responses {
            try item.problem.validate()
            guard item.text.utf8.count <= 65_536,
                submitted == nil
                    ? item.correct == nil
                    : !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || item.correct == false
            else { throw ContentError("试卷", "答案或判分状态无效，保留原记录。") }
        }
    }
}

extension MathRecord {
    /// Promote newly identified mistakes exactly once. A concurrent correction
    /// in another window must never be overwritten or duplicated on regrade.
    public mutating func savePaper(_ paper: MathPaper, replacing original: MathPaper?) throws {
        try paper.validate()
        try store(paper, replacing: original, in: \.papers)
        guard let date = paper.submitted else { return }
        let prior = Set((original?.responses ?? []).filter { $0.correct == false }.map(\.id))
        let linked = Set(mistakes.lazy.filter { $0.paperID == paper.id }.map(\.problem.id))
        for item in paper.responses
        where item.correct == false && !prior.contains(item.id) && !linked.contains(item.id) {
            mistakes.append(
                MathMistake(problem: item.problem, attempt: item.text, modified: date, paperID: paper.id))
        }
    }
}
