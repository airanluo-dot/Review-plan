import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class EnglishPracticeTests: XCTestCase {
    func testSixModesUseDistinctAnswersBoundaryMaskingAndSelfGrades() throws {
        var word = EnglishWord(term: "run", meaning: "跑", example: "The runner ran home, then ran back.")
        word.forms = ["ran"]
        let pool = [
            word, EnglishWord(term: "write", meaning: "写"),
            EnglishWord(term: "jog", meaning: " 跑 "), EnglishWord(term: "eat", meaning: "吃"),
            EnglishWord(term: "read", meaning: "读"),
        ]
        for mode in EnglishPractice.allCases {
            let drill = try XCTUnwrap(EnglishDrill.make(mode, words: [word], alternatives: pool).first)
            if mode.selfRated {
                XCTAssertThrowsError(try drill.score(elapsed: 1))
                let score = try drill.score(feedback: .easy, elapsed: 2)
                XCTAssertNil(score.correct)
                XCTAssertEqual(score.feedback, .easy)
                XCTAssertEqual(drill.answer, mode == .meaning ? "跑" : "run")
            } else {
                XCTAssertThrowsError(try drill.score(response: " ", elapsed: 1))
                XCTAssertThrowsError(try drill.score(response: "run", feedback: .easy, elapsed: 2))
                XCTAssertThrowsError(try drill.score(response: "run", elapsed: .nan))
                let good = try drill.score(response: drill.answer.uppercased(), elapsed: 2)
                XCTAssertEqual(good.correct, true)
                XCTAssertEqual(good.feedback, .good)
                XCTAssertEqual(try drill.score(response: drill.answer, elapsed: 44).feedback, .hard)
                XCTAssertEqual(try drill.score(response: "wrong", elapsed: 0).feedback, .again)
            }
            if mode == .choice {
                XCTAssertEqual(Set(drill.choices), ["吃", "读", "跑", "写"])
                XCTAssertEqual(drill.choices.count, 4)
            } else {
                XCTAssertTrue(drill.choices.isEmpty)
            }
            if mode == .cloze {
                XCTAssertEqual(drill.answer, "ran")
                XCTAssertEqual(drill.prompt, "The runner ____ home, then ____ back.")
            }
            if mode == .dictation { XCTAssertFalse(drill.prompt.contains(word.term)) }
        }
        XCTAssertTrue(try EnglishDrill.make(.choice, words: [word]).isEmpty)
        XCTAssertTrue(try EnglishDrill.make(.spelling, words: [.init(term: "next")]).isEmpty)
        let apostrophe = EnglishWord(term: "don't", example: "Don’t give up.")
        let item = try XCTUnwrap(EnglishDrill.make(.cloze, words: [apostrophe]).first)
        XCTAssertEqual(item.prompt, "____ give up.")
        XCTAssertEqual(try item.score(response: "DON’T", elapsed: 2).correct, true)
        XCTAssertEqual(EnglishDrill.ranges(of: "a.b", in: "a.b axb").count, 1)
        XCTAssertEqual(EnglishDrill.ranges(of: "run", in: "runner rerun running").count, 0)
    }

    func testStatisticsRespectCivilDaysAndSeparateObjectiveScores() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-08T04:59:59Z"))
        let word = EnglishWord(term: "run")
        let attempts = [
            EnglishAttempt(
                wordID: word.id, date: start, mode: .dictation, correct: true, duration: 2, feedback: .good),
            EnglishAttempt(
                wordID: word.id, date: start.addingTimeInterval(1), mode: .term, correct: nil, duration: 6,
                feedback: .easy),
            EnglishAttempt(
                wordID: word.id, date: start.addingTimeInterval(2), mode: .dictation, correct: false, duration: 4,
                feedback: .again),
        ]
        let memory = try ReviewMemory.project(attempts.map(\.event))
        let stats = try EnglishStatistics(
            words: [word], attempts: attempts, memory: memory, now: start.addingTimeInterval(5 * 86_400),
            calendar: calendar, period: .day)
        XCTAssertEqual(stats.total.attempts, 3)
        XCTAssertEqual(stats.total.accuracy, 0.5)
        XCTAssertEqual(stats.total.meanResponse, 3)
        XCTAssertEqual(stats.total.seconds, 12)
        XCTAssertEqual(stats.overdue, 1)
        XCTAssertEqual(stats.due, [word.id])
        XCTAssertEqual(stats.trend.map(\.value.attempts), [1, 2])
        XCTAssertEqual(stats.stages[.lapsing], 1)
        let none = try EnglishStatistics(words: [], attempts: attempts, memory: memory)
        XCTAssertNil(none.total.accuracy)
        XCTAssertNil(none.total.meanResponse)
    }

    func testCaptionRangesAndInvalidImportsAreAllOrNothing() throws {
        let srt = """
            1\r
            00:00:01,250 --> 00:00:02,750\r
            First line\r
            Another line\r
            \r
            2\r
            00:00:04,000 --> 00:00:05,000\r
            Second cue
            """
        let cues = try EnglishTimedText.parse(srt, duration: 5)
        XCTAssertEqual(cues.map(\.start), [1.25, 4])
        XCTAssertEqual(cues.map(\.end), [2.75, 5])
        XCTAssertEqual(cues[0].text, "First line\nAnother line")
        let vtt = "WEBVTT\n\n00:01.250 --> 00:03.000 align:start\nGood morning."
        XCTAssertEqual(try EnglishTimedText.parse(vtt, duration: 5).first?.text, "Good morning.")
        let transcript = "[00:01] Read this.\n[00:03 - 00:04] Repeat.\n00:00:04 Now listen."
        XCTAssertEqual(try EnglishTimedText.parse(transcript, duration: 6).map(\.end), [3, 4, 6])
        for input in [
            "untimed text", "[00:01] x\n[00:00] y", "[00:01] x\ncorrupt", "[00:60] Bad",
            "[00:05 - 00:04] Reverse", "00:00:01.00 --> 00:00:02.000\n",
            "WEBVTT\n\n00:00 --> 00:03\nFirst\n\n00:21 --> 00:22\nPast end",
        ] {
            XCTAssertThrowsError(try EnglishTimedText.parse(input, duration: 5), input)
        }
        XCTAssertThrowsError(try EnglishTimedText.parse(srt, duration: .infinity))
        var track = EnglishTrack(mediaID: UUID(), title: "听写", duration: 5)
        for cue in cues.reversed() { try track.save(cue) }
        XCTAssertEqual(track.cues, cues)
        XCTAssertThrowsError(try track.save(.init(start: .nan, end: 4)))
        XCTAssertEqual(track.cues, cues)
        track.takes = [.init(mediaID: UUID(), duration: 4, sourceStart: 0.3, sourceEnd: 2.1)]
        var data = EnglishRecord()
        data.tracks = [track]
        try data.validate()
        XCTAssertEqual(data.mediaIDs, [track.mediaID, track.takes[0].mediaID])
        data.tracks[0].takes.append(.init(mediaID: UUID(), duration: -1, sourceStart: 0, sourceEnd: 6))
        XCTAssertThrowsError(try data.validate())
    }

    func testReadingEvidenceAndWritingRevisionsRemainStable() throws {
        let article = "The blue tram stops at the library.\n\nMost students start early on Friday."
        var passage = EnglishPassage(title: "交通", text: article)
        passage.paragraphs[1].note = "注意频率。"
        passage.questions = try passage.detailQuestions()
        XCTAssertEqual(passage.questions.count, 2)
        XCTAssertEqual(passage.questions[1].paragraphID, passage.paragraphs[1].id)
        XCTAssertEqual(passage.questions[1].answer, "第 2 段")
        XCTAssertEqual(passage.questions[1].distractors, ["第 1 段"])
        passage.questions[1].record(.good)
        XCTAssertTrue(try passage.detailQuestions().isEmpty)
        let repeated = EnglishPassage(title: "重复", text: article + "\n" + article)
        XCTAssertTrue(try repeated.detailQuestions().isEmpty)
        let first = EnglishRevision(body: "First line\nI don't agree.\nLast line")
        let second = EnglishRevision(body: "First line\nI disagree.\nLast line", note: "缩短")
        XCTAssertEqual(first.words, 7)
        let changes = second.changes(since: first)
        XCTAssertEqual(changes.map(\.kind), [.unchanged, .removed, .added, .unchanged])
        XCTAssertEqual(changes.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n"), second.body)
        XCTAssertEqual(changes.filter { $0.kind != .added }.map(\.text).joined(separator: "\n"), first.body)
        var record = EnglishRecord()
        record.passages = [passage]
        record.essays = [EnglishEssay(title: "写作", revisions: [first, second])]
        try record.validate()
        XCTAssertTrue(record.searchItems.contains { $0.matches("频率") })
        XCTAssertTrue(record.searchItems.contains { $0.matches("disagree") })
        let restored = try JSONDecoder().decode(EnglishRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(restored, record)
        record.passages[0].questions[0].paragraphID = UUID()
        XCTAssertThrowsError(try record.validate())
        record.passages = []
        record.essays[0].revisions.append(first)
        XCTAssertThrowsError(try record.validate())
    }
}

extension EnglishPracticeTests {
    func testLongAudioRegionsSplitAtFrameBoundariesAndRejectNonFiniteInput() throws {
        let count = Int64(96_000) * 52_000
        let region = try EnglishAudioRegion(start: 0.125, end: 52_000, frames: count, sampleRate: 96_000)
        XCTAssertEqual(region.first, 12_000)
        XCTAssertEqual(region.end, count)
        XCTAssertEqual(region.chunks.count, 3)
        XCTAssertEqual(region.chunks.reduce(Int64(0)) { $0 + Int64($1.length) }, count - 12_000)
        for (left, right) in zip(region.chunks, region.chunks.dropFirst()) {
            XCTAssertEqual(left.start + Int64(left.length), right.start)
        }
        for input in [Double.infinity, .nan, -.infinity, -1, 52_001] {
            XCTAssertThrowsError(
                try EnglishAudioRegion(start: input, end: 52_000, frames: count, sampleRate: 96_000))
        }
        XCTAssertThrowsError(try EnglishAudioRegion(start: 0, end: 2, frames: 44_100, sampleRate: 44_100))
        XCTAssertThrowsError(try EnglishAudioRegion(start: 0, end: 1, frames: 44_100, sampleRate: .nan))
    }
}
