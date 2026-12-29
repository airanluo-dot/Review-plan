import Foundation
import StudyCore

/// Private to one library. LearningRecords owns revision checks, undo,
/// media integrity and backup. No entry here is a GitHub progress record.
public struct EnglishRecord: Codable, Equatable, Sendable {
    public var words = [EnglishWord]()
    public var attempts = [EnglishAttempt]()
    public var passages = [EnglishPassage]()
    public var essays = [EnglishEssay]()
    public var tracks = [EnglishTrack]()

    public init() {}

    public var mediaIDs: Set<UUID> {
        var result = Set(tracks.map(\.mediaID))
        for track in tracks { result.formUnion(track.takes.map(\.mediaID)) }
        return result
    }

    public var recordIDs: [UUID] {
        var ids = words.map(\.id)
        for word in words { ids.append(contentsOf: word.sources.map(\.id)) }
        ids.append(contentsOf: attempts.map(\.id))
        for passage in passages {
            ids.append(passage.id)
            ids.append(contentsOf: passage.paragraphs.map(\.id))
            for question in passage.questions {
                ids.append(question.id)
                ids.append(contentsOf: question.reviews.map(\.id))
            }
        }
        for essay in essays {
            ids.append(essay.id)
            ids.append(contentsOf: essay.revisions.map(\.id))
        }
        for track in tracks {
            ids.append(track.id)
            ids.append(contentsOf: track.cues.map(\.id))
            ids.append(contentsOf: track.takes.map(\.id))
        }
        return ids
    }

    public var searchItems: [LearningSearchItem] {
        var result = [LearningSearchItem]()
        result.reserveCapacity(words.count + passages.count + essays.count + tracks.count)
        for word in words {
            result.append(.init(id: word.id, area: .english, title: word.term, detail: word.searchDetail))
        }
        for passage in passages {
            let body = passage.paragraphs.map { $0.text + "\n" + $0.note }.joined(separator: "\n")
            result.append(.init(id: passage.id, area: .english, title: passage.title, detail: body))
        }
        for essay in essays {
            let body = essay.prompt + "\n" + (essay.revisions.last?.body ?? "")
            result.append(.init(id: essay.id, area: .english, title: essay.title, detail: body))
        }
        for track in tracks {
            let body = track.cues.map(\.text).joined(separator: "\n")
            result.append(.init(id: track.id, area: .english, title: track.title, detail: body))
        }
        return result
    }

    public static var stale: ContentError {
        ContentError("英语", "记录已在其他窗口更改。请保留草稿，重新核对后再试。")
    }

    /// The view's current session may have refreshed since the form was opened.
    public mutating func store<Value: Identifiable & Equatable>(
        _ value: Value, replacing original: Value?, in path: WritableKeyPath<Self, [Value]>
    ) throws where Value.ID == UUID {
        if let index = self[keyPath: path].firstIndex(where: { $0.id == value.id }) {
            guard original == self[keyPath: path][index] else { throw Self.stale }
            self[keyPath: path][index] = value
        } else {
            guard original == nil else { throw Self.stale }
            self[keyPath: path].append(value)
        }
    }

    @discardableResult
    public mutating func addWord(
        _ term: String, meaning: String = "", example: String = "", sourceBlockID: UUID? = nil,
        documentID: UUID? = nil, courseID: UUID? = nil, lessonID: UUID? = nil,
        textbook: String = "", topics: [String] = [], date: Date = .now
    ) throws -> UUID {
        var word = EnglishWord(
            importing: term, meaning: meaning, example: example, sourceBlockID: sourceBlockID,
            documentID: documentID, courseID: courseID, lessonID: lessonID, date: date)
        word.textbook = textbook
        word.topics = EnglishText.unique(topics)
        let ids = try importWords([word])
        guard let id = ids.first else { throw Self.stale }
        return id
    }

    /// Normalised spelling is used *only* to propose a merge during deliberate
    /// import. It never changes UUIDs or overwrites a learner's definitions.
    @discardableResult
    public mutating func importWords(_ batch: [EnglishWord]) throws -> [UUID] {
        guard !batch.isEmpty else { return [] }
        var keys = [String: Int]()
        keys.reserveCapacity(words.count + batch.count)
        for (index, word) in words.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            keys[word.key] = index
        }
        var updated = words
        var ids = [UUID]()
        var included = Set<UUID>()
        for var word in batch {
            try Task.checkCancellation()
            word.term = word.term.trimmingCharacters(in: .whitespacesAndNewlines)
            try word.check()
            let index: Int
            if let known = keys[word.key] {
                updated[known].include(word)
                index = known
            } else {
                index = updated.count
                keys[word.key] = index
                // Candidate IDs are short-lived preview identities. Each saved
                // source is scoped to its own word, even in a batch import.
                for i in word.sources.indices { word.sources[i].id = UUID() }
                updated.append(word)
            }
            if included.insert(updated[index].id).inserted { ids.append(updated[index].id) }
        }
        words = updated
        return ids
    }

    public mutating func record(_ attempt: EnglishAttempt, for expected: EnglishWord) throws {
        try attempt.validate()
        if let old = attempts.first(where: { $0.id == attempt.id }) {
            guard old == attempt else { throw Self.stale }
            return
        }
        guard attempt.wordID == expected.id, !expected.archived, words.contains(expected) else { throw Self.stale }
        attempts.append(attempt)
    }

    /// LearningRecords checks the complete ID set after this call. A quiz
    /// submission need not re-validate every unmodified definition or essay.
    func validate(comparedTo previous: Self?) throws {
        guard let previous, previous.words == words, previous.passages == passages,
            previous.essays == essays, previous.tracks == tracks
        else { try validate(); return }
        let wordIDs = Set(words.map(\.id))
        let stable = attempts.count >= previous.attempts.count && attempts.starts(with: previous.attempts)
        for attempt in attempts.dropFirst(stable ? previous.attempts.count : 0) {
            try Task.checkCancellation()
            try attempt.validate()
            guard wordIDs.contains(attempt.wordID) else { throw ContentError("英语", "练习对应的词条缺失。") }
        }
    }

    public func validate() throws {
        let ids = recordIDs
        guard Set(ids).count == ids.count else { throw ContentError("英语", "学习记录编号重复。") }
        let wordIDs = Set(words.map(\.id))
        var keys = Set<String>(), linked = Set<UUID>()
        for word in words {
            try Task.checkCancellation()
            try word.check()
            guard keys.insert(word.key).inserted else {
                throw ContentError("英语", "词库中已有相同拼写。请编辑原词条，或在提取时合并语境。")
            }
            guard Set(word.related).count == word.related.count, !word.related.contains(word.id),
                wordIDs.isSuperset(of: word.related)
            else { throw ContentError("英语", "关联词已移除、重复或指向自身。") }
            if let block = word.reviewBlockID {
                guard linked.insert(block).inserted, word.sources.contains(where: { $0.blockID == block }) else {
                    throw ContentError("英语", "同一词汇内容块不能关联多份复习记录。")
                }
            }
        }
        for attempt in attempts {
            try attempt.validate()
            guard wordIDs.contains(attempt.wordID) else { throw ContentError("英语", "练习对应的词条缺失。") }
        }
        for passage in passages {
            try EnglishText.check(passage.title, "文章标题", limit: 1_024, required: true)
            guard !passage.paragraphs.isEmpty, EventClock.valid(passage.date) else {
                throw ContentError("阅读", "文章需要正文和有效日期。")
            }
            let paragraphs = Set(passage.paragraphs.map(\.id))
            for item in passage.paragraphs {
                try EnglishText.check(item.text, "段落", limit: 512 * 1_024, required: true)
                try EnglishText.check(item.note, "笔记", limit: 512 * 1_024)
                guard wordIDs.isSuperset(of: item.wordIDs), Set(item.wordIDs).count == item.wordIDs.count else {
                    throw ContentError("阅读", "段落中的生词编号重复或缺失。")
                }
            }
            for question in passage.questions {
                try EnglishText.check(question.prompt, "阅读问题", limit: 16_384, required: true)
                try EnglishText.check(question.answer, "阅读答案", limit: 16_384, required: true)
                try EnglishText.check(question.explanation, "阅读解析", limit: 512 * 1_024)
                let options = question.distractors + [question.answer]
                guard paragraphs.contains(question.paragraphID), options.count <= 8,
                    EnglishText.unique(options).count == options.count,
                    question.reviews.allSatisfy({
                        $0.subjectID == question.id && $0.role == "block" && EventClock.valid($0.date)
                    })
                else { throw ContentError("阅读", "请检查段落引用、练习记录及重复选项。") }
            }
        }
        for essay in essays {
            try EnglishText.check(essay.title, "作文标题", limit: 1_024, required: true)
            try EnglishText.check(essay.prompt, "写作要求", limit: 128 * 1_024)
            guard (0...100_000).contains(essay.wordGoal), !essay.revisions.isEmpty else {
                throw ContentError("写作", "请检查目标词数和作文版本。")
            }
            for revision in essay.revisions {
                guard EventClock.valid(revision.date) else { throw ContentError("写作", "版本时间无效。") }
                try EnglishText.check(revision.body, "作文", limit: 2 * 1_024 * 1_024, required: true)
                try EnglishText.check(revision.note, "修改说明", limit: 128 * 1_024)
            }
        }
        for track in tracks {
            try EnglishText.check(track.title, "音频标题", limit: 1_024, required: true)
            guard EventClock.valid(track.date), (0.05...604_800).contains(track.duration) else {
                throw ContentError("精听", "音频日期或时长无效。")
            }
            var prior: TimeInterval = 0
            for cue in track.cues {
                try cue.check(duration: track.duration)
                guard cue.start >= prior else { throw ContentError("精听", "句子顺序和时间不符。") }
                prior = cue.start
            }
            for take in track.takes {
                try EnglishText.check(take.note, "跟读笔记", limit: 32_768)
                guard EventClock.valid(take.date), (0.05...3_600).contains(take.duration),
                    take.sourceStart >= 0, take.sourceEnd <= track.duration,
                    take.sourceEnd - take.sourceStart >= 0.05
                else { throw ContentError("跟读", "请检查录音和原音范围。") }
            }
        }
    }
}

extension EnglishWord {
    init(
        importing term: String, meaning: String, example: String, sourceBlockID: UUID?, documentID: UUID?,
        courseID: UUID?, lessonID: UUID?, documentPassageID: UUID? = nil, date: Date = .now
    ) {
        self.init(
            term: term.trimmingCharacters(in: .whitespacesAndNewlines), meaning: meaning, example: example,
            date: date)
        if courseID != nil || lessonID != nil || sourceBlockID != nil || documentID != nil || !example.isEmpty {
            sources = [
                .init(
                    courseID: courseID, lessonID: lessonID, blockID: sourceBlockID, documentID: documentID,
                    documentPassageID: documentPassageID, date: date, quote: example)
            ]
        }
    }

    func check() throws {
        try EnglishText.checkTerm(term)
        try EnglishText.check(meaning, "释义", limit: 65_536)
        try EnglishText.check(example, "例句", limit: 65_536)
        guard EventClock.valid(date) else { throw ContentError("英语", "学习日期无效。") }
        for value in [phonetic, prefix, stem, suffix, textbook] + forms + synonyms + antonyms + derivatives
            + collocations + topics
        {
            try EnglishText.check(value, "词条信息", limit: 2_048)
        }
        for source in sources {
            guard EventClock.valid(source.date), source.paragraphID == nil || source.passageID != nil,
                source.documentPassageID == nil || source.documentID != nil
            else {
                throw ContentError("英语", "语境日期或文章引用无效。")
            }
            try EnglishText.check(source.quote, "语境", limit: 65_536)
        }
    }
}
