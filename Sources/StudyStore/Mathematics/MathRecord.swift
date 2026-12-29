import Foundation
import StudyCore

/// Personal learning data. Only the explicit "insert" action publishes Markdown;
/// an unfinished calculation, an exam and its answers never belong to a lesson.
public struct MathRecord: Codable, Equatable, Sendable {
    public var sheets = [MathSheet]()
    public var problems = [MathProblem]()
    public var mistakes = [MathMistake]()
    public var papers = [MathPaper]()

    public init() {}

    /// Embedded paper versions describe their original question identity.
    /// Only top-level records and editable work steps own new IDs.
    public var recordIDs: [UUID] {
        var ids = sheets.map(\.id)
        ids.append(contentsOf: problems.map(\.id))
        for item in mistakes {
            ids.append(item.id)
            ids.append(contentsOf: item.steps.map(\.id))
        }
        ids.append(contentsOf: papers.map(\.id))
        return ids
    }

    @discardableResult
    public mutating func addProblem(
        prompt: String, answer: String, explanation: String, topic: String = "综合", sourceBlockID: UUID? = nil
    ) throws -> UUID {
        let problem = MathProblem(
            prompt: prompt, answer: answer, explanation: explanation, topic: topic, sourceBlockID: sourceBlockID)
        try problem.validate()
        problems.append(problem)
        return problem.id
    }

    /// Guard the version of a local draft as well as the enclosing file revision.
    /// A second window may have refreshed the snapshot while a form was open.
    public mutating func store<Value: Identifiable & Equatable>(
        _ value: Value, replacing original: Value?, in path: WritableKeyPath<MathRecord, [Value]>
    ) throws where Value.ID == UUID {
        if let index = self[keyPath: path].firstIndex(where: { $0.id == value.id }) {
            guard original == self[keyPath: path][index] else { throw Self.stale }
            self[keyPath: path][index] = value
        } else {
            guard original == nil else { throw Self.stale }
            self[keyPath: path].append(value)
        }
    }

    public static var stale: ContentError {
        ContentError("数学", "这份记录已在其他窗口更改，未覆盖。请保留草稿，重新打开并核对。")
    }

    public func validate() throws { try validate(comparedTo: nil) }

    /// Only the archive can supply a previously verified revision. Identity
    /// checks still cover every record, even when its large body is unchanged.
    func validate(comparedTo previous: MathRecord?) throws {
        var seen = Set<UUID>()
        func unique(_ id: UUID) throws {
            if seen.count.isMultiple(of: 128) { try Task.checkCancellation() }
            guard seen.insert(id).inserted else { throw ContentError("数学", "存在重复的记录编号。") }
        }
        for (index, sheet) in sheets.enumerated() {
            try unique(sheet.id)
            if let previous, previous.sheets.indices.contains(index), previous.sheets[index] == sheet { continue }
            try checkText(sheet.title, "草稿标题", limit: 512)
            try checkText(sheet.source, "数学草稿", limit: 16_384, allowEmpty: sheet.unfinishedGraph != nil)
            if let draft = sheet.unfinishedGraph { try draft.validate(source: sheet.source) }
            guard EventClock.valid(sheet.modified) else { throw ContentError("数学", "保存日期无效。") }
        }
        for (index, problem) in problems.enumerated() {
            try unique(problem.id)
            if let previous, previous.problems.indices.contains(index), previous.problems[index] == problem {
                continue
            }
            try problem.validate()
        }
        for (index, item) in mistakes.enumerated() {
            try unique(item.id)
            if let previous, previous.mistakes.indices.contains(index), previous.mistakes[index] == item {
                for step in item.steps { try unique(step.id) }
                continue
            }
            try item.problem.validate(requireAnswer: item.resolved || item.paperID != nil)
            try checkText(item.attempt, "原作答", allowEmpty: true)
            try checkText(item.reflection, "错题反思", allowEmpty: true)
            guard EventClock.valid(item.modified) else { throw ContentError("错题本", "修改日期无效。") }
            for step in item.steps {
                try unique(step.id)
                try checkText(step.markdown, "解题步骤")
            }
        }
        for (index, paper) in papers.enumerated() {
            try unique(paper.id)
            if let previous, previous.papers.indices.contains(index), previous.papers[index] == paper { continue }
            try paper.validate()
        }
    }
}

private func checkText(_ value: String, _ name: String, limit: Int = 65_536, allowEmpty: Bool = false) throws {
    guard allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw ContentError("数学", "\(name)不能为空。")
    }
    guard value.utf8.count <= limit else { throw ContentError("数学", "\(name)过长，请拆分后重试。") }
}

/// Source is the editable LaTeX body or the portable plot notation without $$.
/// A parse failure never erases a draft. The renderer preserves full source.
public struct MathSheet: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var source: String
    public var unfinishedGraph: MathGraphSettings?
    public var sourceBlockID: UUID?
    public var modified: Date

    public init(
        id: UUID = UUID(), title: String, source: String, sourceBlockID: UUID? = nil, modified: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.sourceBlockID = sourceBlockID
        self.modified = modified
    }
}

/// Incomplete graph inputs are not valid public plot markup. Keep each line
/// and its controls separately until it can be parsed, so switching windows
/// mid-expression does not destroy an edit or block the entire library.
public struct MathGraphSettings: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public let text: String
        public let color: String
        public let stroke: String
        public let thickness: Double
        public let visible: Bool
        public init(text: String, color: String, stroke: String, thickness: Double, visible: Bool) {
            self.text = text
            self.color = color
            self.stroke = stroke
            self.thickness = thickness
            self.visible = visible
        }
    }

    public let rows: [Row]
    public let window: [Double]
    public let parameters: [String: Double]
    public var source: String { rows.map(\.text).joined(separator: "\n") }

    public init(rows: [Row], window: [Double], parameters: [String: Double]) {
        self.rows = rows
        self.window = window
        self.parameters = parameters
    }

    private func valid(_ lo: Double, _ hi: Double) -> Bool {
        lo.isFinite && hi.isFinite && max(abs(lo), abs(hi)) <= 1e12
            && hi - lo >= max(1e-10, max(lo.ulp, hi.ulp) * 32_768)
    }

    public func validate(source: String) throws {
        guard window.count == 4, valid(window[0], window[1]), valid(window[2], window[3]),
            (1...8).contains(rows.count),
            rows.allSatisfy({
                (0.5...5).contains($0.thickness) && (1...24).contains($0.color.utf8.count)
                    && (1...24).contains($0.stroke.utf8.count)
            }), parameters.count <= 16,
            parameters.allSatisfy({ $0.key.utf8.count == 1 && $0.value.isFinite && abs($0.value) <= 1e6 }),
            source.utf8.elementsEqual(self.source.utf8)
        else { throw ContentError("数学", "曲线草稿的视口、参数或输入无效，未覆盖原记录。") }
    }
}

/// Keep the kind of a generated problem separate from the user's topic names.
/// Never infer a template from arbitrary homework or imported answers.
public enum MathFamily: String, Codable, CaseIterable, Sendable {
    case linear = "一次方程"
    case quadratic = "二次方程"
    case polynomial = "多项式余数"
    case rational = "有理函数"
    case radical = "根式方程"
    case exponential = "指数方程"
    case logarithm = "对数运算"
    case trigonometric = "三角函数"
    case piecewise = "分段函数"
    case determinant = "二阶行列式"
    case vertex = "二次函数顶点"
    case realRootCount = "实根个数"
    case domainEndpoint = "根式定义域"
    case rationalRange = "分式值域"
    case composition = "复合函数"
    case inverse = "反函数求值"
    case geometric = "等比数列"
    case complexRoots = "共轭复根"
}

public struct MathProblem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var prompt: String
    public var answer: String
    public var explanation: String
    public var topic: String
    public var sourceBlockID: UUID?
    /// An optional, stable link to a private AcademicTopic. Removing a topic
    /// does not erase an earlier attempt or silently bind a same-named topic.
    public var academicTopicID: UUID?
    public enum Group: Hashable, Sendable {
        case knowledge(UUID)
        /// An unlinked local label is a search facet, never a record ID.
        case tag(String)
    }
    public var group: Group { academicTopicID.map(Group.knowledge) ?? .tag(topic) }
    /// Built-in families have integer solutions. A free response needs human grading.
    public internal(set) var family: MathFamily?
    /// A teacher or learner may link a free-response exercise to a generator
    /// without treating the authored answer as machine-gradable.
    public var variantFamily: MathFamily?
    public var recipe: MathFamily? { family ?? variantFamily }

    public init(
        id: UUID = UUID(), prompt: String, answer: String, explanation: String, topic: String = "综合",
        sourceBlockID: UUID? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.answer = answer
        self.explanation = explanation
        self.topic = topic
        self.sourceBlockID = sourceBlockID
    }

    public mutating func useManualGrading() {
        if let family, variantFamily == nil { variantFamily = family }
        family = nil
    }

    public func validate(requireAnswer: Bool = true) throws {
        try checkText(prompt, "题目")
        try checkText(answer, "参考答案", allowEmpty: !requireAnswer && family == nil)
        try checkText(explanation, "解析", allowEmpty: true)
        try checkText(topic, "知识点", limit: 512)
        guard academicTopicID != id, sourceBlockID != id,
            academicTopicID == nil || academicTopicID != sourceBlockID
        else { throw ContentError("数学题库", "题目、原文与课程知识点需要各自的编号。") }
        if let family {
            let answers = answer.split(separator: ",", omittingEmptySubsequences: false)
            guard answers.count == (family == .quadratic ? 2 : 1),
                answers.allSatisfy({ Int($0) != nil }), Set(answers).count == answers.count
            else { throw ContentError("数学题库", "自动评分只支持这类题目的完整整数答案。") }
        }
    }
}

public enum MathErrorCause: String, Codable, CaseIterable, Sendable {
    case pending = "待分析"
    case concept = "概念不清"
    case condition = "遗漏条件"
    case domain = "定义域或增根"
    case algebra = "计算或符号"
    case method = "方法选择"
    case reading = "审题"
    case timing = "时间分配"
    case other = "其他"
}

public struct MathWorkStep: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var markdown: String
    public init(id: UUID = UUID(), markdown: String = "") {
        self.id = id
        self.markdown = markdown
    }
}

/// Each correction retains the actual version attempted. Revising the question bank
/// cannot change the grade or answer on an earlier paper.
public struct MathMistake: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var problem: MathProblem
    public var attempt: String
    public var cause: MathErrorCause = .pending
    public var reflection = ""
    public var steps = [MathWorkStep]()
    public var resolved = false
    public var modified: Date
    public let paperID: UUID?

    public init(
        id: UUID = UUID(), problem: MathProblem, attempt: String = "", modified: Date = Date(), paperID: UUID? = nil
    ) {
        self.id = id
        self.problem = problem
        self.attempt = attempt
        self.modified = modified
        self.paperID = paperID
    }
}

extension MathRecord {
    public var searchItems: [LearningSearchItem] {
        var hits = [LearningSearchItem]()
        func append(_ id: UUID, _ title: String, _ fields: [String]) {
            // Reuse immutable long strings instead of materializing a second
            // full paper. The shared search index deduplicates by owner UUID.
            if fields.reduce(0, { $0 + $1.utf8.count }) <= 4096 {
                hits.append(.init(id: id, area: .math, title: title, detail: fields.joined(separator: "\n")))
            } else {
                for text in fields where !text.isEmpty {
                    hits.append(.init(id: id, area: .math, title: title, detail: text))
                }
            }
        }
        for sheet in sheets {
            if Task.isCancelled { return [] }
            hits.append(.init(id: sheet.id, area: .math, title: sheet.title, detail: sheet.source))
        }
        for problem in problems {
            if Task.isCancelled { return [] }
            append(problem.id, "题库 · \(problem.topic)", [problem.prompt, problem.answer, problem.explanation])
        }
        for mistake in mistakes {
            if Task.isCancelled { return [] }
            let question = mistake.problem
            let fields = [
                question.prompt, question.answer, question.explanation, mistake.reflection, mistake.attempt,
            ]
            append(
                mistake.id, "错题 · \(mistake.cause.rawValue) · \(question.topic)",
                fields + mistake.steps.map(\.markdown))
        }
        for paper in papers {
            if Task.isCancelled { return [] }
            for response in paper.responses {
                let question = response.problem
                let visible =
                    paper.submitted == nil
                    ? [question.topic, question.prompt]
                    : [question.topic, question.prompt, response.text, question.answer, question.explanation]
                append(paper.id, paper.title, visible)
            }
        }
        return hits
    }
}
