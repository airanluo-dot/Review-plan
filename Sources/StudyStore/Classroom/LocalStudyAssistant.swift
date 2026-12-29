import Foundation
import StudyCore

/// Deterministic, offline alternative. Every extracted line is navigable and
/// every cloze answer is copied from the selected excerpt. No inferred facts.
public enum LocalStudyAssistant {
    /// Suggest a deadline only when the original states a single timestamp
    /// with a zone and a deadline marker. Relative speech stays editable text.
    static func explicitDeadline(in text: String) -> Date? {
        let raw = String(text.prefix(2048))
        let pattern =
            #"(?i)(?:截止(?:时间|日期)?|提交时间|due(?: date)?|deadline)\s*(?:为|是|on|by)?[\s:：]*([0-9]{4}-[0-9]{2}-[0-9]{2}[Tt ][0-9]{2}:[0-9]{2}:[0-9]{2}(?:[.][0-9]{1,9})?(?:[Zz]|[+-][0-9]{2}:[0-9]{2}))(?![A-Za-z0-9+:.\-])"#
        guard let matcher = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = matcher.matches(in: raw, range: NSRange(raw.startIndex..., in: raw))
        guard matches.count == 1, let match = matches.first, let range = Range(match.range(at: 1), in: raw) else {
            return nil
        }
        return EventClock.parse(raw[range].replacingOccurrences(of: " ", with: "T"))
    }

    private struct Line {
        let text: String
        let source: StudyCitation
        let priority: Int
        let assignment: Bool
        let concept: Bool
    }

    private static func lines(_ sources: [StudyCitation]) throws -> [Line] {
        var result = [Line]()
        var seen = Set<String>()
        for source in sources {
            try Task.checkCancellation()
            let sentences = source.excerpt.split { $0.isNewline || "。！？!?；;".contains($0) }
            for sentence in sentences {
                let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.count > 1, seen.insert(text).inserted else { continue }
                let key = text.lowercased()
                let homework = [
                    "作业", "上交", "提交", "课后", "截止", "下节课前", "homework", "due ", "submit ", "assignment",
                ].contains(where: key.contains)
                let concept =
                    [
                        "重点", "概念", "定义", "定理", "公式", "要点", "法则", "记住", "definition", "defined as",
                        "theorem", "important", "rule ", "means ", "formula",
                    ].contains(where: key.contains) || text.hasPrefix("#") || text.contains("=")
                let weight = (homework ? 4 : 0) + (concept ? 5 : 0) + ((8...230).contains(text.count) ? 2 : 0)
                result.append(
                    .init(
                        text: String(text.prefix(520)), source: source, priority: weight,
                        assignment: homework, concept: concept))
                if result.count >= 4096 { return result }
            }
        }
        return result
    }

    public static func generate(
        task: ClassroomTask, question: String = "", context: StudyContext
    ) throws -> ClassroomResult {
        guard !context.sources.isEmpty else { throw StudyAIError.empty }
        let rows = try lines(context.sources)
        let ranked = rows.enumerated().sorted {
            $0.element.priority == $1.element.priority
                ? $0.offset < $1.offset : $0.element.priority > $1.element.priority
        }.map(\.element)
        var items = [StudySuggestion]()
        if task == .question {
            guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw StudyAIError.empty
            }
            for source in context.sources.prefix(3) {
                items.append(
                    .init(
                        kind: .answer, prompt: question, answer: source.excerpt,
                        explanation: "本机检索的相关原文。请回到资料核对，片段可能只包含部分答案。", citations: [source]))
            }
        }
        if task == .organize || task == .summary {
            let selected = Array(ranked.prefix(5))
            var references = [StudyCitation]()
            for row in selected where !references.contains(row.source) { references.append(row.source) }
            if !selected.isEmpty {
                items.append(
                    .init(
                        kind: .note, prompt: "课堂摘要",
                        answer: selected.map { "• " + $0.text }.joined(separator: "\n"),
                        citations: references))
            }
        }
        if [.organize, .summary, .homework].contains(task) {
            for line in ranked.lazy.filter(\.concept).prefix(6) {
                items.append(.init(kind: .concept, prompt: line.text, citations: [line.source]))
            }
        }
        if task == .organize || task == .homework {
            for line in ranked.lazy.filter(\.assignment).prefix(12) {
                items.append(
                    .init(
                        kind: .homework, prompt: line.text, citations: [line.source],
                        due: explicitDeadline(in: line.text)))
            }
        }
        if task == .organize || task == .vocabulary {
            let candidates = try EnglishExtractor.extract(
                from: context.sources.map(\.excerpt).joined(separator: "\n"), limit: task == .organize ? 6 : 80)
            for candidate in candidates {
                try Task.checkCancellation()
                let word = candidate.word
                let example = word.example.trimmingCharacters(in: .whitespacesAndNewlines)
                guard
                    let source = context.sources.first(where: {
                        !example.isEmpty && $0.excerpt.localizedCaseInsensitiveContains(example)
                    }) ?? context.sources.first(where: { $0.excerpt.localizedCaseInsensitiveContains(word.term) })
                else { continue }
                items.append(
                    .init(
                        kind: .word, prompt: word.term, answer: word.meaning, explanation: example,
                        citations: [source]))
            }
        }
        if task == .cards || task == .organize || task == .exercises {
            let count = task == .organize ? 4 : 12
            var used = 0
            for line in ranked {
                try Task.checkCancellation()
                guard let pair = cloze(line.text) else { continue }
                items.append(
                    .init(
                        kind: task == .exercises ? .exercise : .card, prompt: "补全原文\n" + pair.question,
                        answer: pair.answer,
                        explanation: "原文写道「\(line.text)」", citations: [line.source]))
                used += 1
                if used >= count { break }
            }
        }
        guard !items.isEmpty else { throw StudyAIError.empty }
        let result = ClassroomResult(task: task, question: task == .question ? question : "", suggestions: items)
        try result.validate()
        return result
    }

    private static func cloze(_ text: String) -> (question: String, answer: String)? {
        guard text.count >= 6 else { return nil }
        let delimiters = [" is defined as ", " means ", " is ", "指的是", "是指", "为", "是", "：", "=", ":"]
        for separator in delimiters {
            if let range = text.range(of: separator, options: .caseInsensitive) {
                let start = text[..<range.upperBound]
                let rest = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if start.count >= 2, !rest.isEmpty, rest.count < 180 {
                    return (String(start) + " ______", rest)
                }
            }
        }
        let terms = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard let term = terms.filter({ (3...32).contains($0.count) }).max(by: { $0.count < $1.count }),
            term.count < text.count - 1
        else { return nil }
        return (text.replacingOccurrences(of: String(term), with: "______"), String(term))
    }
}

/// Explicit routing of reviewed proposals. There is no path here to mutate a
/// lesson, a course attachment, a public repository or network preferences.
public struct StudyDestinations: Sendable {
    public var courseID: UUID?
    public var includeWords = true
    public var includeCards = true
    public var exercisesIntoMath = false
    public init() {}
}

extension LearningRecords {
    public mutating func accept(
        _ result: ClassroomResult, into targets: StudyDestinations, catalog: Catalog
    ) throws {
        try result.validate()
        guard !classroom.results.contains(where: { $0.id == result.id }) else {
            throw ContentError("整理结果", "这次整理已保存，无需重复添加。")
        }
        if let course = targets.courseID, !academics.courses.contains(where: { $0.id == course }) {
            throw ContentError("整理结果", "所选学业课程已移除，请重新选择。")
        }
        var next = self
        var words = [EnglishWord]()
        for item in result.suggestions {
            try Task.checkCancellation()
            for citation in item.citations {
                guard let text = citation.resolve(in: catalog, classroom: classroom),
                    text.range(of: citation.excerpt, options: .literal) != nil
                else { throw ContentError("整理结果", "引用的原文已更改或移除，请核对后重新整理。") }
            }
            let block: UUID?
            var document: ClassroomDocument?
            switch item.citations.first?.source {
            case .block(let id): block = id
            case .passage(let id, _):
                document = classroom.documents.first(where: { $0.id == id })
                block = document?.sourceBlockID
            case nil: throw StudyAIError.references
            }
            let lesson = block.flatMap { id -> Lesson? in
                guard let path = catalog.identities[id] else { return nil }
                return catalog.lessons.first(where: { path.hasPrefix($0.path + "/") })
            }
            switch item.kind {
            case .word where targets.includeWords:
                let passageID: UUID?
                if case .passage(_, let id) = item.citations.first?.source {
                    passageID = id
                } else {
                    passageID = nil
                }
                words.append(
                    .init(
                        importing: item.prompt, meaning: item.answer, example: item.explanation,
                        sourceBlockID: block, documentID: document?.id,
                        courseID: lesson?.course.id ?? document?.courseID,
                        lessonID: lesson?.id ?? document?.lessonID, documentPassageID: passageID))
            case .exercise where targets.exercisesIntoMath:
                try next.math.addProblem(
                    prompt: item.prompt, answer: item.answer, explanation: item.explanation, sourceBlockID: block)
            case .card, .exercise:
                if targets.includeCards {
                    let detail = [item.answer, item.explanation].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    try next.addCard(
                        prompt: item.prompt, answer: detail, sourceBlockID: block,
                        relatedArea: .classroom, relatedID: item.id)
                }
            case .homework:
                if let course = targets.courseID {
                    var assignment = AcademicAssessment(
                        courseID: course, title: item.prompt, due: item.due, blockID: block)
                    assignment.note = [item.answer, item.explanation].filter { !$0.isEmpty }.joined(separator: "\n")
                    next.academics.assessments.append(assignment)
                }
            case .concept:
                if let course = targets.courseID {
                    next.academics.topics.append(.init(courseID: course, title: item.prompt, blockID: block))
                }
            default: break
            }
        }
        // Build one deduplication index for the entire reviewed batch.
        if !words.isEmpty { try next.english.importWords(words) }
        next.classroom.results.insert(result, at: 0)
        try next.validate()
        self = next
    }
}
