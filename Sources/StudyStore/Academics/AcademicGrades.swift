import Foundation

/// Results use percentages throughout. Unknown work is never silently treated
/// as a zero in the current grade. The lower/upper bounds explicitly simulate
/// zero/full marks on all work still outstanding.
public struct AcademicGrade: Sendable, Equatable {
    public enum Target: Equatable, Sendable {
        case unknown, secured, needed(Double), impossible
    }

    public let mode: AcademicWeighting
    public let current: Double?
    public let band: AcademicBand?
    public let minimum: Double?
    public let maximum: Double?
    public let remainingPercent: Double?
    public let target: Target
    public let unlistedCategories: [AcademicAssessment.Kind]
    public let includedCount: Int
    public let pendingCount: Int
    public let excludedCount: Int
    public let explicitPredictionCount: Int
    private let predictedContribution: Double
    private let unpredictedShare: Double

    /// First use explicit per-item predictions, then the chosen scenario for
    /// all other outstanding items, including unlisted categories.
    public func projected(assuming percent: Double) -> Double? {
        guard let minimum, (0...100).contains(percent) else { return nil }
        return Self.percent(minimum + predictedContribution + unpredictedShare * percent)
    }

    public init(
        course: AcademicCourse, school: AcademicSchool, assessments: [AcademicAssessment]
    ) {
        let mode = course.weighting ?? school.weighting
        self.mode = mode
        let assigned = assessments.filter { $0.courseID == course.id }
        let eligible = assigned.filter {
            $0.status != .exempt && ($0.status != .absent || school.absenceCountsAsZero)
        }
        var currentSum = StableTotal(), currentWeight = StableTotal()
        var earned = StableTotal(), remaining = StableTotal()
        var predicted = StableTotal(), unknown = StableTotal()
        var counted = 0, pending = 0, predictions = 0
        var missing: [AcademicAssessment.Kind] = []

        func include(_ item: AcademicAssessment, weight: Double, inCategory: Bool) {
            guard weight > 0 else { return }
            if item.status.pending {
                pending += 1
                remaining.add(weight)
                if let forecast = item.predictedScore {
                    predicted.add(weight * (forecast / item.possible))
                    predictions += 1
                } else {
                    unknown.add(weight)
                }
                return
            }
            counted += 1
            let fraction = (item.score ?? 0) / item.possible
            earned.add(weight * fraction)
            if !inCategory {
                currentWeight.add(weight)
                currentSum.add(weight * fraction)
            }
        }

        switch mode {
        case .relative, .points:
            for item in eligible {
                include(item, weight: mode == .relative ? item.weight : item.possible, inCategory: false)
            }
        case .categories:
            let groups = Dictionary(grouping: eligible, by: \.kind)
            let registered = Set(assigned.map(\.kind))
            for kind in AcademicAssessment.Kind.allCases {
                let category = course.categoryWeights[kind]
                guard category > 0 else { continue }
                guard let members = groups[kind] else {
                    // A category with only explicit exclusions drops out.
                    // An as-yet empty category remains unknown in the final grade.
                    if !registered.contains(kind) {
                        missing.append(kind)
                        remaining.add(category)
                        unknown.add(category)
                    }
                    continue
                }
                let possible = StableTotal.sum(members.map(\.possible))
                var graded = StableTotal(), subtotal = StableTotal()
                for item in members {
                    include(item, weight: category * (item.possible / possible), inCategory: true)
                    if !item.status.pending {
                        graded.add(item.possible)
                        subtotal.add(item.score ?? 0)
                    }
                }
                // A partially marked category counts at its normal weight in
                // the provisional grade, unlike its earned final contribution.
                if graded.value > 0 {
                    currentWeight.add(category)
                    currentSum.add(category * subtotal.value / graded.value)
                }
            }
        }
        self.includedCount = counted
        self.pendingCount = pending
        self.excludedCount = assigned.count - counted - pending
        self.explicitPredictionCount = predictions
        self.unlistedCategories = missing

        let current = currentWeight.value > 0 ? Self.percent(100 * currentSum.value / currentWeight.value) : nil
        self.current = current
        band = current.flatMap { Self.band(for: $0, in: school) }

        let total: Double
        if mode == .categories {
            let present = Set(eligible.map(\.kind)).union(missing)
            total = StableTotal.sum(
                AcademicAssessment.Kind.allCases.filter(present.contains).map {
                    course.categoryWeights[$0]
                })
        } else {
            total = currentWeight.value + remaining.value
        }
        guard total > 0 else {
            minimum = nil
            maximum = nil
            remainingPercent = nil
            target = .unknown
            predictedContribution = 0
            unpredictedShare = 0
            return
        }

        let floor = Self.percent(100 * earned.value / total)
        let span = Self.percent(100 * remaining.value / total)
        minimum = floor
        maximum = Self.percent(floor + span)
        remainingPercent = span
        predictedContribution = 100 * predicted.value / total
        unpredictedShare = unknown.value / total
        if Self.reaches(floor, course.targetPercent) {
            target = .secured
        } else if span <= 0 || !Self.reaches(floor + span, course.targetPercent) {
            target = .impossible
        } else {
            target = .needed(Self.percent(100 * (course.targetPercent - floor) / span))
        }
    }

    static func band(for percent: Double, in school: AcademicSchool) -> AcademicBand? {
        school.bands.filter { Self.reaches(percent, $0.threshold) }
            .max(by: { $0.threshold < $1.threshold })
    }

    /// Allow only a few representable steps for arithmetic at a boundary.
    /// A fixed decimal tolerance can give undeserved credit near a cutoff.
    private static func reaches(_ value: Double, _ threshold: Double) -> Bool {
        value >= threshold || threshold - value <= max(value.ulp, threshold.ulp) * 8
    }

    private static func percent(_ value: Double) -> Double { max(0, min(100, value)) }
}

private struct StableTotal {
    private(set) var value: Double = 0
    private var carry: Double = 0

    mutating func add(_ term: Double) {
        let adjusted = term - carry
        let next = value + adjusted
        carry = (next - value) - adjusted
        value = next
    }

    static func sum(_ terms: [Double]) -> Double {
        terms.reduce(into: StableTotal()) { $0.add($1) }.value
    }
}

public struct AcademicTranscript: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public let course: AcademicCourse
        public let grade: AcademicGrade
        public let percent: Double?
        public let band: AcademicBand?
        public var id: UUID { course.id }
    }

    public let rows: [Row]
    public let gpa: Double?
    public let credits: Double
    public let provisional: Bool

    /// GPAs never mix schools with different grading scales. A zero-credit
    /// course can show its grade without changing either side of the fraction.
    public init(record: AcademicRecord, school: AcademicSchool, termID: UUID? = nil) {
        let valid = Set(
            record.terms.filter {
                $0.schoolID == school.id && (termID == nil || $0.id == termID)
            }.map(\.id))
        let groups = Dictionary(grouping: record.assessments, by: \.courseID)
        let rows = record.courses.filter { valid.contains($0.termID) }.map { course in
            let grade = AcademicGrade(course: course, school: school, assessments: groups[course.id] ?? [])
            if let official = course.officialGrade {
                return Row(course: course, grade: grade, percent: official.percent, band: official.band(in: school))
            }
            return Row(course: course, grade: grade, percent: grade.current, band: grade.band)
        }
        self.rows = rows
        let counted = rows.filter { $0.band != nil && $0.course.credits > 0 }
        let denominator = StableTotal.sum(counted.map { $0.course.credits })
        credits = denominator
        provisional = rows.contains {
            let unknown = $0.grade.current == nil && $0.grade.excludedCount == 0
            return $0.course.officialGrade == nil && $0.course.credits > 0
                && (unknown || ($0.grade.remainingPercent ?? 0) > 0)
        }
        gpa =
            denominator == 0
            ? nil
            : StableTotal.sum(
                counted.map {
                    ($0.band?.points ?? 0) * $0.course.credits
                }) / denominator
    }
}

public struct AcademicHours: Equatable, Sendable {
    public let purchased: Double
    public let consumed: Double
    public let reserved: Double
    public var remaining: Double {
        let balance = purchased - consumed
        return abs(balance) <= max(purchased.ulp, consumed.ulp) * 8 ? 0 : balance
    }
    public var overbooked: Bool {
        reserved - remaining > max(purchased.ulp, consumed.ulp, reserved.ulp) * 8
    }

    public init(record: AcademicRecord, courseID: UUID) {
        let lessons = record.sessions.filter { $0.courseID == courseID && $0.kind != .study }
        purchased = StableTotal.sum(record.purchases.filter { $0.courseID == courseID }.map(\.units))
        consumed = StableTotal.sum(lessons.filter { $0.status == .completed }.map(\.units))
        reserved = StableTotal.sum(lessons.filter { $0.status == .planned }.map(\.units))
    }
}
