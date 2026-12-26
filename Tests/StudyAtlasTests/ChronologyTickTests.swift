import Foundation
import XCTest

@testable import StudyAtlas

final class ChronologyTickTests: XCTestCase {
    private func calendar(_ timeZone: String = "UTC") throws -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = try XCTUnwrap(TimeZone(identifier: timeZone))
        return result
    }

    private func series(_ start: Date, _ end: Date) -> Chronology {
        Chronology(events: [.init(id: "start", date: start), .init(id: "end", date: end)])
    }

    func testMonthsUseRealLeapYearLengths() throws {
        let cal = try calendar()
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 1, day: 1)))
        let end = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 4, day: 1)))
        let axis = series(start, end).axis(height: 364, expansion: 0, reversed: false, anchor: start)
        let ticks = axis.ticks(in: 0...364, minimumSpacing: 80, calendar: cal)
        XCTAssertEqual(ticks.map(\.label), ["2024.01", "2024.02", "2024.03", "2024.04"])
        XCTAssertEqual(ticks.map(\.isMajor), [true, false, false, false])
        for (tick, expected) in zip(ticks, [CGFloat(0), 124, 240, 364]) {
            XCTAssertEqual(tick.y, expected, accuracy: 1e-6)
        }
    }

    func testNewYearAndReversedTicksKeepDates() throws {
        let cal = try calendar()
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2025, month: 12, day: 28)))
        let end = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 4)))
        let anchor = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let series = series(start, end)
        let forward = series.axis(height: 700, expansion: 0, reversed: false, anchor: anchor)
        let backward = series.axis(height: 700, expansion: 0, reversed: true, anchor: anchor)
        let ordinary = forward.ticks(in: -410...310, minimumSpacing: 84, calendar: cal)
        let mirror = backward.ticks(in: -310...410, minimumSpacing: 84, calendar: cal)
        XCTAssertEqual(ordinary.count, 8)
        XCTAssertEqual(ordinary.map(\.date), Array(mirror.map(\.date).reversed()))
        let january = try XCTUnwrap(ordinary.first { $0.isMajor })
        XCTAssertEqual(january.y, 0)
        XCTAssertTrue(january.label.contains("2026"))
        XCTAssertTrue(zip(mirror, mirror.dropFirst()).allSatisfy { $1.y - $0.y > 83.99 })
    }

    func testDaylightSavingDoesNotPretendEveryDayHas24Hours() throws {
        let cal = try calendar("America/Los_Angeles")
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 3, day: 9)))
        let end = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 3, day: 12)))
        let axis = series(start, end).axis(height: 710, expansion: 0, reversed: false, anchor: start)
        let ticks = axis.ticks(in: -1...711, minimumSpacing: 150, calendar: cal)
        XCTAssertEqual(ticks.count, 4)
        XCTAssertTrue(ticks.allSatisfy { cal.component(.hour, from: $0.date) == 0 })
        for (tick, expected) in zip(ticks, [CGFloat(0), 240, 470, 710]) {
            XCTAssertEqual(tick.y, expected, accuracy: 1e-6)
        }
        let fall = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 11, day: 3)))
        let fourHours = series(fall, fall.addingTimeInterval(14_400)).axis(
            height: 400, expansion: 0, reversed: false, anchor: fall)
        let hours = fourHours.ticks(in: 0...400, minimumSpacing: 70, calendar: cal)
        XCTAssertEqual(hours.count, 5)
        XCTAssertEqual(Set(hours.map(\.label)).count, hours.count)
    }

    func testMicrosecondsAndDistantSpansAreBounded() throws {
        let cal = try calendar()
        let now = Date(timeIntervalSinceReferenceDate: 812_345_678.123456)
        let instant = series(now, now.addingTimeInterval(0.00001))
        let axis = instant.axis(height: 900, expansion: 0, reversed: false, anchor: now)
        let fine = axis.ticks(in: -1...901, minimumSpacing: 60, calendar: cal)
        XCTAssertGreaterThan(fine.count, 5)
        XCTAssertEqual(fine.count, Set(fine.map(\.date)).count)
        XCTAssertEqual(fine.count, Set(fine.map(\.label)).count)
        XCTAssertTrue(zip(fine, fine.dropFirst()).allSatisfy { $1.y - $0.y >= 59.99 })

        for mode in [false, true] {
            for exponent in [0.0, 1.23, 42, 174, 600] {
                let broad = series(.distantPast, .distantFuture).axis(
                    height: 640, expansion: exponent, reversed: mode, anchor: now)
                for extent: CGFloat in [1e-14, 1, 600, 10_000, 1e22, 1e120] {
                    let ticks = broad.ticks(in: -extent...extent, minimumSpacing: 18, calendar: cal)
                    XCTAssertLessThanOrEqual(ticks.count, 514)
                    XCTAssertTrue(ticks.allSatisfy { $0.y.isFinite && abs($0.y) <= extent && !$0.label.isEmpty })
                    XCTAssertTrue(zip(ticks, ticks.dropFirst()).allSatisfy { $1.y > $0.y })
                }
            }
        }
    }

    func testEventCaptionsExposeYearsAndSubsecondDetail() throws {
        let utc = try calendar()
        let date = Date(timeIntervalSinceReferenceDate: 0.123456)
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let long = series(origin, origin.addingTimeInterval(315360000)).axis(
            height: 600, expansion: 0, reversed: false, anchor: date)
        XCTAssertEqual(long.caption(for: date, scale: 1, calendar: utc), "2001/01/01")
        let short = series(origin, origin.addingTimeInterval(0.01)).axis(
            height: 600, expansion: 0, reversed: true, anchor: date)
        let first = short.caption(for: date, scale: 1, calendar: utc)
        XCTAssertEqual(first, "00:00:00.123456")
        XCTAssertNotEqual(first, short.caption(for: date.addingTimeInterval(0.00001), scale: 1, calendar: utc))
        XCTAssertEqual(
            short.caption(for: Date(timeIntervalSinceReferenceDate: 3599.9999999), scale: 1, calendar: utc),
            "01:00:00.000000")
    }

    func testInvalidGeometryDoesNotReachCalendarOrGraphics() {
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let model = series(origin, origin.addingTimeInterval(1))
        for length: CGFloat in [.nan, .infinity, -.infinity, 0, -1] {
            let axis = model.axis(height: length, expansion: .nan, reversed: true, anchor: origin)
            XCTAssertTrue(axis.length.isFinite && axis.length >= 1)
            XCTAssertTrue(axis.ticks(in: 0...20, minimumSpacing: 0).isEmpty)
            XCTAssertTrue(axis.ticks(in: 0...20, minimumSpacing: .nan).isEmpty)
            XCTAssertTrue(axis.ticks(in: -CGFloat.infinity...CGFloat.infinity).isEmpty)
            XCTAssertEqual(axis.date(at: .infinity), origin)
        }
    }

    func testRulerChangesUnitsWithoutOverlayOrRepositioning() throws {
        let utc = try calendar()
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var partial = 0
        for seconds in [0.01, 0.5, 1, 15, 60, 3600, 86400, 604800, 2_629_746, 31_556_952] {
            let data = series(date, date.addingTimeInterval(10 * seconds))
            for reversed in [false, true] {
                for index in -10...10 {
                    let axis = data.axis(
                        height: 270, expansion: 1 + Double(index) * 0.02, reversed: reversed, anchor: date)
                    let marks = axis.ruler(in: -400...400, scale: 1, calendar: utc)
                    XCTAssertEqual(Set(marks.map(\.tick.date)).count, marks.count)
                    for mark in marks {
                        XCTAssertEqual(mark.tick.y, axis.y(for: mark.tick.date), accuracy: 1e-7)
                        XCTAssertTrue(mark.opacity > 0 && mark.opacity <= 1)
                        if mark.opacity < 1 { partial += 1 }
                    }
                    XCTAssertTrue(zip(marks, marks.dropFirst()).allSatisfy { $1.tick.y - $0.tick.y >= 22.999 })
                }
            }
        }
        XCTAssertGreaterThan(partial, 100)
    }
}
