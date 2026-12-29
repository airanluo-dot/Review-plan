import Foundation
import StudyCore

/// Generates a bounded practice session from an immutable word snapshot. A
/// response is compared with that exact snapshot, not a later edited term.
public struct EnglishDrill: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let word: EnglishWord
    public let mode: EnglishPractice
    public let prompt: String
    public let answer: String
    public let choices: [String]

    /// Use the authored meaning for reverse recall and spelling. A missing
    /// definition is never replaced with the answer as a hint.
    public static func make(
        _ mode: EnglishPractice, words: [EnglishWord], alternatives: [EnglishWord]? = nil,
        limit: Int = 20, shuffle: Bool = false
    ) throws -> [Self] {
        guard limit > 0 else { return [] }
        let maxItems = min(200, limit)
        let pool =
            mode == .choice
            ? EnglishText.unique(
                (alternatives ?? words).lazy.filter { !$0.archived }.map(\.meaning)
            ) : []
        var drills = [Self]()
        for word in (shuffle ? words.shuffled() : words) where !word.archived {
            try Task.checkCancellation()
            let term = word.term
            let meaning = word.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt: String
            let answer: String
            var choices = [String]()
            switch mode {
            case .spelling, .term:
                guard !meaning.isEmpty, EnglishText.key(meaning) != word.key else { continue }
                prompt = masking(term, in: meaning) ?? meaning
                answer = term
            case .meaning:
                guard !meaning.isEmpty else { continue }
                prompt = term
                answer = meaning
            case .dictation:
                prompt = "听原音，输入听到的单词或短语。"
                answer = term
            case .choice:
                guard !meaning.isEmpty, pool.count > 1 else { continue }
                prompt = term
                answer = meaning
                let first = Int.random(in: pool.indices)
                let key = EnglishText.key(meaning)
                for offset in 0..<pool.count {
                    let candidate = pool[(first + offset) % pool.count]
                    if EnglishText.key(candidate) != key { choices.append(candidate) }
                    if choices.count == 3 { break }
                }
                guard !choices.isEmpty else { continue }
                choices.append(meaning)
                choices.shuffle()
            case .cloze:
                guard let item = cloze(word) else { continue }
                prompt = item.prompt
                answer = item.answer
            }
            drills.append(
                .init(id: UUID(), word: word, mode: mode, prompt: prompt, answer: answer, choices: choices))
            if drills.count == maxItems { break }
        }
        return drills
    }

    /// Expose what was masked when practising an inflected form. For example,
    /// "ran" in the sentence is not graded against the lemma "run".
    private static func cloze(_ word: EnglishWord) -> (prompt: String, answer: String)? {
        let forms = EnglishText.unique([word.term] + word.forms)
        for text in [word.example] + word.sources.map(\.quote) where !text.isEmpty {
            for form in forms {
                guard let prompt = masking(form, in: text),
                    prompt.contains(where: { $0.isLetter || $0.isNumber })
                else { continue }
                return (prompt, form)
            }
        }
        return nil
    }

    public static func ranges(of form: String, in text: String) -> [Range<String.Index>] {
        guard !form.isEmpty, form.utf8.count <= 512 else { return [] }
        let escaped = form.replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: #"\s+"#)
            .replacingOccurrences(of: "'", with: "['’]")
        let pattern = #"(?<![\p{L}\p{N}'’-])"# + escaped + #"(?![\p{L}\p{N}'’-])"#
        guard !escaped.isEmpty,
            let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text)
        }
    }

    private static func masking(_ form: String, in text: String) -> String? {
        let matches = ranges(of: form, in: text)
        guard !matches.isEmpty else { return nil }
        var result = ""
        var lowerBound = text.startIndex
        for range in matches {
            result += text[lowerBound..<range.lowerBound]
            result += "____"
            lowerBound = range.upperBound
        }
        result += text[lowerBound...]
        return result
    }

    public func score(
        response: String = "", feedback: VaultReviewEvent.Result? = nil,
        elapsed: TimeInterval, at date: Date = .now
    ) throws -> EnglishAttempt {
        guard elapsed.isFinite, elapsed >= 0 else { throw ContentError("英语练习", "练习时长无效。") }
        let time = min(3_600, elapsed)
        if mode.selfRated {
            guard let feedback else { throw ContentError("英语练习", "揭示答案后请选择本次回忆情况。") }
            return .init(wordID: word.id, date: date, mode: mode, correct: nil, duration: time, feedback: feedback)
        }
        guard feedback == nil, !EnglishText.key(response).isEmpty else {
            throw ContentError("英语练习", "请先作答。")
        }
        let correct = EnglishText.key(response) == EnglishText.key(answer)
        // Compare with a conservative allowance for the length and modality.
        // A slow correct answer is still counted as correct.
        let budget = mode == .choice ? 15.0 : 12 + Double(answer.count) * 1.4
        let rating: VaultReviewEvent.Result = !correct ? .again : time > budget ? .hard : .good
        return .init(wordID: word.id, date: date, mode: mode, correct: correct, duration: time, feedback: rating)
    }
}
