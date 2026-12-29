import Foundation
import StudyCore
import XCTest

@testable import StudyStore

struct AcademicFixture {
    let school = AcademicSchool(title: "示例学校")
    let term: AcademicTerm
    let course: AcademicCourse
    let start = Date(timeIntervalSince1970: 1_767_571_200)  // 2026-01-05T00:00:00Z
    var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .gmt
        value.firstWeekday = 2
        return value
    }

    init() {
        term = AcademicTerm(
            schoolID: school.id, title: "上学期", start: start, end: start.addingTimeInterval(120 * 86_400))
        course = AcademicCourse(termID: term.id, title: "示例课程")
    }

    var record: AcademicRecord {
        var data = AcademicRecord()
        data.schools = [school]
        data.terms = [term]
        data.courses = [course]
        return data
    }

    func task(
        _ status: AcademicAssessment.Status, _ score: Double? = nil, _ weight: Double = 1,
        kind: AcademicAssessment.Kind = .homework
    ) -> AcademicAssessment {
        var item = AcademicAssessment(courseID: course.id, title: "测验", kind: kind)
        item.status = status
        item.score = score
        item.weight = weight
        return item
    }

    func time(_ minute: Int) -> Date { start.addingTimeInterval(Double(minute) * 60) }
}

final class AcademicGradeTests: XCTestCase {
    private let fixture = AcademicFixture()

    func testUnsubmittedAwaitingZeroAbsentExemptAndScenarioHaveDifferentEffects() throws {
        let f = fixture
        var data = f.record
        data.assessments = [
            f.task(.graded, 80, 25), f.task(.absent, nil, 25), f.task(.submitted, nil, 10),
            f.task(.notSubmitted, nil, 20), f.task(.graded, 0, 20), f.task(.exempt, nil, 80),
        ]
        data.assessments[2].predictedScore = 90
        var course = f.course
        course.targetPercent = 45
        try data.validate()
        let grade = AcademicGrade(course: course, school: f.school, assessments: data.assessments)
        XCTAssertEqual(try XCTUnwrap(grade.current), 2000.0 / 70, accuracy: 1e-10)
        XCTAssertEqual(grade.minimum, 20)
        XCTAssertEqual(grade.maximum, 50)
        XCTAssertEqual(grade.includedCount, 3)
        XCTAssertEqual(grade.pendingCount, 2)
        XCTAssertEqual(grade.excludedCount, 1)
        XCTAssertEqual(grade.explicitPredictionCount, 1)
        XCTAssertEqual(grade.projected(assuming: 60), 41)
        XCTAssertNil(grade.projected(assuming: .nan))
        guard case .needed(let required) = grade.target else { return XCTFail("Expected a reachable target") }
        XCTAssertEqual(required, 250.0 / 3, accuracy: 1e-9)

        var school = f.school
        school.absenceCountsAsZero = false
        let waived = AcademicGrade(course: course, school: school, assessments: data.assessments)
        XCTAssertEqual(try XCTUnwrap(waived.current), 2000.0 / 45, accuracy: 1e-10)
        XCTAssertEqual(waived.excludedCount, 2)
        course.targetPercent = 95
        XCTAssertEqual(
            AcademicGrade(course: course, school: school, assessments: data.assessments).target, .impossible)
        course.targetPercent = 20
        XCTAssertEqual(
            AcademicGrade(course: course, school: school, assessments: data.assessments).target, .secured)
    }

    func testPointsRelativeCategoriesAndUnregisteredWeights() throws {
        let f = fixture
        var items = [f.task(.graded, 80), f.task(.submitted), f.task(.graded, 60, 2, kind: .exam)]
        items[1].possible = 300
        var course = f.course
        course.targetPercent = 65
        func report() -> AcademicGrade { .init(course: course, school: f.school, assessments: items) }
        XCTAssertEqual(try XCTUnwrap(report().current), 200.0 / 3, accuracy: 1e-10)
        course.weighting = .points
        XCTAssertEqual(report().current, 70)
        XCTAssertEqual(report().remainingPercent, 60)
        course.weighting = .categories
        course.categoryWeights.homework = 40
        course.categoryWeights.exam = 60
        course.categoryWeights.quiz = 0
        course.categoryWeights.project = 0
        let grade = report()
        XCTAssertEqual(grade.current, 68)
        XCTAssertEqual(grade.minimum, 44)
        XCTAssertEqual(grade.maximum, 74)
        XCTAssertEqual(grade.target, .needed(70))
        XCTAssertEqual(grade.projected(assuming: 80), 68)
        items.removeLast()
        XCTAssertEqual(report().current, 80)
        XCTAssertEqual(report().unlistedCategories, [.exam])
        XCTAssertEqual(report().minimum, 8)
        XCTAssertEqual(report().maximum, 98)
        items.append(f.task(.exempt, kind: .exam))
        XCTAssertTrue(report().unlistedCategories.isEmpty)
        XCTAssertEqual(report().minimum, 20)
        XCTAssertEqual(report().maximum, 95)
    }

    func testNoBasisVersusPendingAndFinalTargets() {
        let f = fixture
        func report(_ items: [AcademicAssessment]) -> AcademicGrade {
            .init(course: f.course, school: f.school, assessments: items)
        }
        for grade in [report([]), report([f.task(.exempt)]), report([f.task(.graded, 40, 0)])] {
            XCTAssertNil(grade.current)
            XCTAssertNil(grade.projected(assuming: 90))
            XCTAssertEqual(grade.target, .unknown)
        }
        let waiting = report([f.task(.submitted)])
        XCTAssertNil(waiting.current)
        XCTAssertEqual(waiting.target, .needed(85))
        XCTAssertEqual(report([f.task(.graded, 85)]).target, .secured)
        XCTAssertEqual(report([f.task(.graded, 84)]).target, .impossible)
        XCTAssertEqual(report([f.task(.graded, 0)]).current, 0)
    }

    func testTranscriptCombinesOnlyCorrespondingTermsAndSchoolScaleByCredit() throws {
        let f = fixture
        var data = f.record
        data.schools[0].bands = [.init(0, "未通过", 0), .init(90, "优", 5), .init(60, "通过", 2)]
        let second = AcademicTerm(schoolID: f.school.id, title: "下学期", start: f.term.end, end: f.time(300_000))
        let other = AcademicSchool(title: "另一学校")
        let elsewhere = AcademicTerm(schoolID: other.id, title: "上学期", start: f.term.start, end: f.term.end)
        data.schools.append(other)
        data.terms += [second, elsewhere]
        data.courses[0].credits = 3
        data.courses += [
            .init(termID: second.id, title: "示例课程"), .init(termID: elsewhere.id, title: "示例课程"),
            .init(termID: f.term.id, title: "旁听"), .init(termID: second.id, title: "未评分"),
        ]
        data.courses[3].credits = 0
        for (course, score) in zip(data.courses, [90.0, 65, 0, 40]) {
            var item = f.task(.graded, score)
            item.courseID = course.id
            data.assessments.append(item)
        }
        try data.validate()
        let school = data.schools[0]
        let transcript = AcademicTranscript(record: data, school: school)
        XCTAssertEqual(transcript.rows.count, 4)
        XCTAssertEqual(transcript.gpa, 4.25)
        XCTAssertEqual(transcript.credits, 4)
        XCTAssertTrue(transcript.provisional)
        XCTAssertEqual(AcademicTranscript(record: data, school: school, termID: f.term.id).gpa, 5)
        XCTAssertEqual(AcademicTranscript(record: data, school: other).gpa, 0)
        XCTAssertNil(AcademicTranscript(record: data, school: school, termID: elsewhere.id).gpa)
    }

    func testInvalidGraphAndInvalidMarksAreRejectedBeforeSaving() throws {
        let f = fixture
        var valid = f.record
        valid.topics = [.init(courseID: f.course.id, title: "章")]
        valid.topics.append(.init(courseID: f.course.id, title: "课", parentID: valid.topics[0].id))
        valid.assessments = [f.task(.graded, 52)]
        try valid.validate()
        let corruptions: [(inout AcademicRecord) -> Void] = [
            { $0.assessments[0].blockID = f.course.id }, { $0.assessments[0].note = "A\u{0}B" },
            { $0.courses[0].catalogCourseID = f.school.id },
            { $0.courses.append(f.course) }, { $0.topics[0].parentID = $0.topics[1].id },
            { $0.assessments[0].status = .submitted }, { $0.assessments[0].score = nil },
            { $0.assessments[0].score = 101 }, { $0.assessments[0].predictedScore = 65 },
            { $0.assessments[0].possible = .nan }, { $0.assessments[0].possible = 0 },
            { $0.assessments[0].weight = -.infinity }, { $0.assessments[0].weight = -1 },
            { $0.schools[0].bands.removeLast() }, { $0.schools[0].bands[0].threshold = 80 },
            { $0.courses[0].termID = UUID() }, { $0.courses[0].targetPercent = .nan },
            { $0.terms[0].end = f.start }, { $0.schools = [] },
        ]
        for corrupt in corruptions {
            var copy = valid
            corrupt(&copy)
            XCTAssertThrowsError(try copy.validate())
        }
    }
}

extension AcademicGradeTests {
    func testCutoffsUseUnroundedValuesAndWaivedCoursesDoNotCreateAPendingGPA() throws {
        let f = fixture
        var school = f.school
        school.bands = [.init(0, "F", 0), .init(90, "A", 4), .init(80, "B", 3)]
        let near = AcademicGrade(course: f.course, school: school, assessments: [f.task(.graded, 89.99999999995)])
        XCTAssertEqual(near.band?.mark, "B")
        let exact = AcademicGrade(course: f.course, school: school, assessments: [f.task(.graded, 90)])
        XCTAssertEqual(exact.band?.mark, "A")
        var data = f.record
        let waived = AcademicCourse(termID: f.term.id, title: "免修课")
        data.courses.append(waived)
        var exemption = f.task(.exempt)
        exemption.courseID = waived.id
        data.assessments = [f.task(.graded, 90), exemption]
        let transcript = AcademicTranscript(record: data, school: school)
        XCTAssertEqual(transcript.gpa, 4)
        XCTAssertEqual(transcript.credits, 1)
        XCTAssertFalse(transcript.provisional)
        var lines: [[String]] = []
        try DelimitedText.read(transcript.csv(school: school, term: f.term), maximumColumns: 13) { _, row in
            lines.append(row)
        }
        XCTAssertEqual(lines.map(\.count), [13, 13, 13, 13])
        XCTAssertEqual(lines.last?.last, "4.0")
    }

    func testFractionalHoursSettleToZeroWithoutAFalseOverbooking() throws {
        let f = fixture
        var value = f.record
        value.purchases = [.init(courseID: f.course.id, date: f.start, units: 0.3)]
        for units in [0.1, 0.2] {
            var lesson = AcademicSession(courseID: f.course.id, title: "小课", start: f.start)
            lesson.status = .completed
            lesson.units = units
            value.sessions.append(lesson)
        }
        try value.validate()
        let hours = AcademicHours(record: value, courseID: f.course.id)
        XCTAssertEqual(hours.remaining, 0)
        XCTAssertFalse(hours.overbooked)
    }
}
