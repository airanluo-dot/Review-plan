import Foundation
import StudyAtlas
import XCTest

final class ViewportTests: XCTestCase {
    let size = CGSize(width: 1000, height: 700)
    let series = Chronology(
        events: (0..<50).map {
            Chronology.Event(id: "\($0)", date: Date(timeIntervalSinceReferenceDate: Double($0 * 3_600)))
        })

    func testSliderIsContinuousAndReversible() {
        var previous = -1.0
        for i in 0...10000 {
            let t = Double(i) / 10000
            let expansion = TimeViewport.expansion(for: t)
            XCTAssertGreaterThan(expansion, previous)
            XCTAssertEqual(TimeViewport.slider(for: expansion), t, accuracy: 1e-12)
            previous = expansion
        }
    }

    func testTimeAtPointerDoesNotDriftWhenStretching() throws {
        var view = TimeViewport()
        let initial = view.fit(series, size: size)
        let cursor = CGPoint(x: 180, y: 265)
        let point = view.camera.world(cursor, size: size)
        let focus = initial.axis.date(at: point.y)
        for i in 1...200 {
            view.setExpansion(Double(i) * 0.05, at: cursor, size: size, in: series)
            let layout = view.layout(in: series, size: size)
            let world = view.camera.world(cursor, size: size)
            XCTAssertEqual(world.x, point.x, accuracy: 1e-5)
            XCTAssertEqual(layout.axis.date(at: world.y).timeIntervalSince(focus), 0, accuracy: 1e-6)
            XCTAssertEqual(layout.placements.count, 50)
        }
        view.setExpansion(0, at: cursor, size: size, in: series)
        let back = view.layout(in: series, size: size)
        for event in series.events {
            let center = try XCTUnwrap(back.placement(for: event.id)?.center)
            let other = try XCTUnwrap(initial.placement(for: event.id)?.center)
            let pixel = view.camera.project(center, size: size)
            let start = CGPoint(x: other.x * view.camera.scale + 500, y: other.y * view.camera.scale + 350)
            XCTAssertEqual(pixel.y, start.y, accuracy: 1e-5)
            XCTAssertEqual(pixel.x, start.x, accuracy: 1e-5)
        }
    }

    func testReverseAndRebaseAtHugeScale() throws {
        var view = TimeViewport()
        let chosen = series.events[31]
        _ = view.fit(series, size: size)
        view.focus(chosen.date)
        let center = CGPoint(x: 500, y: 350)
        for e in [0.001, 3, 27, 175, 540, 600] {
            view.setExpansion(e, at: center, size: size, in: series)
            let layout = view.layout(in: series, size: size)
            XCTAssertEqual(layout.placement(for: chosen.id)?.axisY, 0)
            XCTAssertTrue(layout.placements.allSatisfy { $0.center.x.isFinite && $0.center.y.isFinite })
        }
        view.reverse(around: chosen.date, in: series, size: size)
        let changed = view.layout(in: series, size: size)
        XCTAssertEqual(changed.placements.first?.id, series.events.last?.id)
        let y = try XCTUnwrap(changed.placement(for: chosen.id)?.axisY)
        XCTAssertEqual(view.camera.project(.init(x: 0, y: y), size: size).y, 350)
        let saved = try JSONDecoder().decode(TimeViewport.self, from: JSONEncoder().encode(view))
        XCTAssertEqual(view, saved)
        XCTAssertTrue(saved.isValid)
        view.setExpansion(-1, at: center, size: size, in: series)
        XCTAssertEqual(view.expansion, 0)
        XCTAssertEqual(view.layout(in: series, size: size).placements.count, 50)
    }

    func testBaseSpanFollowsWindow() {
        var view = TimeViewport()
        let a = view.fit(series, size: size)
        let newSize = CGSize(width: 520, height: 378)
        let b = view.fit(series, size: newSize)
        XCTAssertLessThan(b.axis.length, a.axis.length)
        XCTAssertEqual(b.axis.length, 228)
        XCTAssertTrue(view.camera.scale > 0)
    }
}
