import Foundation
import StudyCore

/// Private learning data. Enrolments have their own identity because the same
/// course material may be studied again in another term or school.
public struct AcademicRecord: Codable, Equatable, Sendable {
    public var schools: [AcademicSchool] = []
    public var terms: [AcademicTerm] = []
    public var courses: [AcademicCourse] = []
    public var topics: [AcademicTopic] = []
    public var assessments: [AcademicAssessment] = []
    public var sessions: [AcademicSession] = []
    public var purchases: [AcademicPurchase] = []
    public var availability: [AcademicAvailability] = []
    public var focus: [AcademicFocus] = []
    public var timer: AcademicTimer?
    public init() {}

    public func school(for course: AcademicCourse) -> AcademicSchool? {
        guard let term = terms.first(where: { $0.id == course.termID }) else { return nil }
        return schools.first { $0.id == term.schoolID }
    }
}

public struct AcademicBand: Codable, Equatable, Sendable {
    public var threshold: Double
    public var mark: String
    public var points: Double

    public init(_ threshold: Double, _ mark: String, _ points: Double) {
        self.threshold = threshold
        self.mark = mark
        self.points = points
    }

    public static let fourPoint: [Self] = [
        .init(90, "A", 4), .init(80, "B", 3), .init(70, "C", 2), .init(60, "D", 1), .init(0, "F", 0),
    ]
}

public enum AcademicWeighting: String, CaseIterable, Codable, Sendable {
    case points, relative, categories
}

public struct AcademicSchool: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var bands = AcademicBand.fourPoint
    public var weighting: AcademicWeighting = .relative
    public var absenceCountsAsZero = true

    public init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }
}

public struct AcademicTerm: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var schoolID: UUID
    public var start: Date
    /// Exclusive upper bound. For an inclusive date picker use the next local day.
    public var end: Date

    public init(id: UUID = UUID(), schoolID: UUID, title: String, start: Date, end: Date) {
        self.id = id
        self.schoolID = schoolID
        self.title = title
        self.start = start
        self.end = end
    }
}

public struct AcademicCategoryWeights: Codable, Equatable, Sendable {
    public var homework: Double = 20
    public var quiz: Double = 20
    public var exam: Double = 40
    public var project: Double = 20
    public var other: Double = 0
    public init() {}

    public subscript(kind: AcademicAssessment.Kind) -> Double {
        get {
            switch kind {
            case .homework: return homework
            case .quiz: return quiz
            case .exam: return exam
            case .project: return project
            case .other: return other
            }
        }
        set {
            switch kind {
            case .homework: homework = newValue
            case .quiz: quiz = newValue
            case .exam: exam = newValue
            case .project: project = newValue
            case .other: other = newValue
            }
        }
    }
}

public struct AcademicCourse: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var termID: UUID
    public var title: String
    public var catalogCourseID: UUID?
    public var credits: Double = 1
    public var targetPercent: Double = 85
    public var weighting: AcademicWeighting?
    public var categoryWeights = AcademicCategoryWeights()
    /// Absent in older records. Explicitly reported results take precedence for GPA.
    public var officialGrade: AcademicOfficialGrade?

    public init(id: UUID = UUID(), termID: UUID, title: String, catalogCourseID: UUID? = nil) {
        self.id = id
        self.termID = termID
        self.title = title
        self.catalogCourseID = catalogCourseID
    }
}

public struct AcademicTopic: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable { case unit, chapter, lesson, concept }
    public let id: UUID
    public var courseID: UUID
    public var title: String
    public var kind: Kind
    public var parentID: UUID?
    public var blockID: UUID?
    public var completed = false
    /// Used for standalone topics. Linked topics display the original block's mastery.
    public var mastery: Mastery = .fresh

    public init(
        id: UUID = UUID(), courseID: UUID, title: String, kind: Kind = .concept, parentID: UUID? = nil,
        blockID: UUID? = nil
    ) {
        self.id = id
        self.courseID = courseID
        self.title = title
        self.kind = kind
        self.parentID = parentID
        self.blockID = blockID
    }
}

public struct AcademicAssessment: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable { case homework, quiz, exam, project, other }
    public enum Status: String, CaseIterable, Codable, Sendable {
        case notSubmitted, submitted, graded, absent, exempt
        public var pending: Bool { self == .notSubmitted || self == .submitted }
    }

    public let id: UUID
    public var courseID: UUID
    public var title: String
    public var kind: Kind
    public var due: Date?
    public var blockID: UUID?
    public var status: Status = .notSubmitted
    public var possible: Double = 100
    public var score: Double?
    public var weight: Double = 1
    public var predictedScore: Double?
    public var estimatedMinutes: Int = 60
    /// When an exam has a time, reserve the interval beginning at `due`.
    public var examMinutes: Int = 90
    public var note = ""

    public init(
        id: UUID = UUID(), courseID: UUID, title: String, kind: Kind = .homework, due: Date? = nil,
        blockID: UUID? = nil
    ) {
        self.id = id
        self.courseID = courseID
        self.title = title
        self.kind = kind
        self.due = due
        self.blockID = blockID
    }
}

public struct AcademicSession: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable { case lesson, makeup, study }
    public enum Status: String, CaseIterable, Codable, Sendable {
        case planned, completed, postponed, missed, cancelled
        public var occupied: Bool { self == .planned || self == .completed }
    }

    public let id: UUID
    public var courseID: UUID
    public var title: String
    public var kind: Kind
    public var start: Date
    public var minutes: Int
    public var status: Status = .planned
    public var location = ""
    public var units: Double
    public var assessmentID: UUID?
    public var makeupForID: UUID?
    public var automatic = false

    public init(
        id: UUID = UUID(), courseID: UUID, title: String, kind: Kind = .lesson, start: Date, minutes: Int = 60
    ) {
        self.id = id
        self.courseID = courseID
        self.title = title
        self.kind = kind
        self.start = start
        self.minutes = minutes
        self.units = kind == .study ? 0 : 1
    }

    public var end: Date { start.addingTimeInterval(60 * Double(minutes)) }
}

public struct AcademicPurchase: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var courseID: UUID
    public var date: Date
    public var units: Double
    public var note: String

    public init(id: UUID = UUID(), courseID: UUID, date: Date, units: Double, note: String = "") {
        self.id = id
        self.courseID = courseID
        self.date = date
        self.units = units
        self.note = note
    }
}

/// A recurring window of local wall-clock time. Weekdays follow Foundation
/// (Sunday = 1). Midnight at the end of a day is represented by 1440.
public struct AcademicAvailability: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var weekday: Int
    public var startMinute: Int
    public var endMinute: Int

    public init(id: UUID = UUID(), weekday: Int, startMinute: Int, endMinute: Int) {
        self.id = id
        self.weekday = weekday
        self.startMinute = startMinute
        self.endMinute = endMinute
    }
}
