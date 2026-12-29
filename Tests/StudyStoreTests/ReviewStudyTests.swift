import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class ReviewStudyTests: LibraryCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    func testWordCountsAndHistoryFollowIdentityThroughReorderAndLocalMidnight() async throws {
        let initial = try await seed()
        let english = try XCTUnwrap(initial.catalog.lessons.first { lesson in
            lesson.modules.contains { $0.header.kind == "vocabulary" }
        })
        let words = try XCTUnwrap(english.modules.first { $0.header.kind == "vocabulary" }?.blocks)
        let first = try XCTUnwrap(words.first), second = try XCTUnwrap(words.last)
        XCTAssertNotEqual(first.id, second.id)
        let utc = try calendar("UTC")
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-30T16:30:00Z"))
        let hard = VaultReviewEvent(subjectID: first.id, role: "block", date: start, result: .hard)
        let good = VaultReviewEvent(
            subjectID: first.id, role: "block", date: start.addingTimeInterval(60), result: .good)
        let easy = VaultReviewEvent(
            subjectID: second.id, role: "block", date: start.addingTimeInterval(120), result: .easy)
        for event in [hard, good, easy, good] { try await library.recordReview(event) }
        var mastered = ProgressEntry()
        mastered.mastery = .mastered
        let state = try await library.record(second.id, expected: .init(), value: mastered)
        let due = good.date.addingTimeInterval(2 * 86_400)
        let study = try ReviewStudy(
            catalog: initial.catalog, personal: state, now: due, calendar: utc, course: english.course.id,
            unit: english.unit.id, includeHistory: true)
        let stats = study.statistics
        XCTAssertEqual(stats.total, 2)
        XCTAssertEqual(stats.reviewed, 2)
        XCTAssertEqual(stats.events, 3)
        XCTAssertEqual(stats.mastered, 1)
        XCTAssertEqual(stats.feedback, [.hard: 1, .good: 1, .easy: 1])
        XCTAssertEqual(stats.dueToday, 1)
        XCTAssertEqual(study.today.map(\.id), [first.id])
        XCTAssertTrue(study.overdue.isEmpty)
        XCTAssertEqual(study.history, [easy, good, hard])
        XCTAssertEqual(study.words.map(\.title), ["commute", "rush hour"])
        XCTAssertEqual(study.words.first?.block.text, first.text)
        XCTAssertEqual(try ReviewReminderPlan.firstDue(catalog: initial.catalog, personal: state), due)
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-02T00:00:00Z"))
        let later = try ReviewStudy(
            catalog: initial.catalog, personal: state, now: midnight, calendar: utc, todayOnly: true)
        XCTAssertEqual(later.overdue.map(\.id), [first.id])
        XCTAssertEqual(later.statistics.dueToday, 0)
        XCTAssertEqual(later.statistics.events, 0)
        XCTAssertEqual(later.statistics.mastered, 1)
        XCTAssertTrue(later.history.isEmpty)
        let elsewhere = try ReviewStudy(
            catalog: initial.catalog, personal: state, now: midnight, calendar: calendar("Asia/Shanghai"))
        XCTAssertTrue(elsewhere.overdue.isEmpty)
        XCTAssertEqual(elsewhere.statistics.dueToday, 1)
        let math = try XCTUnwrap(initial.catalog.lessons.first { $0.course.id != english.course.id })
        let excluded = try ReviewStudy(
            catalog: initial.catalog, personal: state, now: midnight, calendar: utc, unit: math.unit.id,
            includeHistory: true)
        XCTAssertTrue(excluded.words.isEmpty && excluded.today.isEmpty && excluded.history.isEmpty)

        let fourth = VaultReviewEvent(subjectID: first.id, role: "block", date: midnight, result: .again)
        try await library.recordReview(fourth)
        let updated = try await library.apply(library.check(folder: v2))
        let revised = try ReviewStudy(
            catalog: updated.catalog, personal: updated.personal, now: midnight, calendar: utc,
            includeHistory: true)
        XCTAssertEqual(revised.history, [fourth, easy, good, hard])
        XCTAssertEqual(revised.subjects[first.id]?.title, "commute")
        XCTAssertTrue(revised.subjects[first.id]?.block.text.contains("weekdays") == true)
        XCTAssertEqual(revised.statistics.mastered, 1)
        XCTAssertEqual(revised.statistics.total, 3)
        XCTAssertEqual(revised.statistics.reviewed, 2)
        XCTAssertTrue(revised.today.isEmpty)
        XCTAssertEqual(
            try ReviewReminderPlan.firstDue(catalog: updated.catalog, personal: updated.personal),
            midnight.addingTimeInterval(86_400))
        let absent = try Catalog(files: [:])
        let removed = try ReviewStudy(
            catalog: absent, personal: updated.personal, now: midnight, calendar: utc, includeHistory: true,
            historyOf: first.id)
        XCTAssertTrue(removed.today.isEmpty && removed.subjects.isEmpty)
        XCTAssertEqual(removed.history, [fourth, good, hard])
        XCTAssertNil(try ReviewReminderPlan.firstDue(catalog: absent, personal: updated.personal))
    }

    func testLocalReminderAdjustsForSkippedAndRepeatedHoursAndNeverDuplicatesADay() throws {
        let eastern = try calendar("America/New_York")
        let morning = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-08T05:01:00Z"))
        let dates = ReviewReminderPlan.dates(
            firstDue: morning.addingTimeInterval(-3600), minuteOfDay: 150, now: morning, calendar: eastern,
            attempted: [])
        let first = try XCTUnwrap(dates.first)
        XCTAssertEqual(eastern.component(.hour, from: first), 3)
        XCTAssertEqual(eastern.component(.hour, from: dates[1]), 2)
        XCTAssertEqual(eastern.component(.minute, from: dates[1]), 30)
        let retry = ReviewReminderPlan.dates(
            firstDue: morning, minuteOfDay: 18 * 60, now: first, calendar: eastern,
            attempted: [ReviewReminderPlan.key(first, calendar: eastern)])
        XCTAssertFalse(eastern.isDate(try XCTUnwrap(retry.first), inSameDayAs: first))
        let fall = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T04:01:00Z"))
        let repeated = ReviewReminderPlan.dates(
            firstDue: fall, minuteOfDay: 90, now: fall, calendar: eastern, attempted: [])
        let keys = repeated.map { ReviewReminderPlan.key($0, calendar: eastern) }
        XCTAssertEqual(Set(keys).count, repeated.count)
        XCTAssertEqual(try XCTUnwrap(repeated.first).timeIntervalSince(fall), 89 * 60)
        XCTAssertTrue(
            ReviewReminderPlan.dates(
                firstDue: nil, minuteOfDay: 90, now: fall, calendar: eastern, attempted: []
            ).isEmpty)
    }
}
