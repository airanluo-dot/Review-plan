import Foundation
import StudyCore

public enum EnglishPractice: String, Codable, Sendable, CaseIterable {
    case spelling, dictation, choice, cloze, meaning, term

    public var label: String {
        switch self {
        case .spelling: "拼写"
        case .dictation: "听写"
        case .choice: "选择"
        case .cloze: "填空"
        case .meaning: "看词忆义"
        case .term: "看义忆词"
        }
    }

    public var selfRated: Bool { self == .meaning || self == .term }
}

/// Typed guesses and audio are intentionally absent from the review history.
/// Objective scores never include the learner's self-assessment.
public struct EnglishAttempt: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let wordID: UUID
    public let date: Date
    public let mode: EnglishPractice
    public let correct: Bool?
    public let duration: TimeInterval
    public let feedback: VaultReviewEvent.Result

    public init(
        id: UUID = UUID(), wordID: UUID, date: Date = .now, mode: EnglishPractice,
        correct: Bool?, duration: TimeInterval, feedback: VaultReviewEvent.Result
    ) {
        self.id = id
        self.wordID = wordID
        self.date = date
        self.mode = mode
        self.correct = correct
        self.duration = duration
        self.feedback = feedback
    }

    public var event: VaultReviewEvent {
        .init(id: id, subjectID: wordID, role: "block", date: date, result: feedback)
    }

    func validate() throws {
        guard EventClock.valid(date), duration.isFinite, (0...3600).contains(duration), id != wordID,
            mode.selfRated == (correct == nil),
            correct.map({ $0 == (feedback != .again) }) ?? true
        else { throw ContentError("英语练习", "请检查作答成绩、时间和题型。") }
    }
}
