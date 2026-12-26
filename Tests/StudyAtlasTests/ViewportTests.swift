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
        let oldSpan = a.axis.length * view.camera.scale
        let newSize = CGSize(width: 520, height: 378)
        let b = view.fit(series, size: newSize)
        // World distance compensates for branch compression. Compare rendered
        // axis lengths in points, not the internal pre-transform coordinates.
        XCTAssertLessThan(b.axis.length * view.camera.scale, oldSpan)
        XCTAssertEqual(TimeViewport.axisHeight(for: newSize), 228)
        XCTAssertLessThanOrEqual(b.axis.length * view.camera.scale, 228.0001)
        XCTAssertGreaterThan(b.axis.length * view.camera.scale, 100)
        XCTAssertTrue(view.camera.scale > 0)
    }

    func testDenseAxisExpandsToReadableCardsAndReturnsToOverview() throws {
        let size = CGSize(width: 940, height: 550)
        for count in [30, 100, 1000, 10000] {
            let collection = Chronology(
                events: (0..<count).map {
                    .init(id: "\($0)", date: Date(timeIntervalSinceReferenceDate: TimeInterval($0 * 86400)))
                })
            var view = TimeViewport()
            let overview = view.fit(collection, size: size)
            let initialScale = view.camera.scale
            let extent = overview.axis.length * initialScale
            XCTAssertGreaterThan(extent, 210)
            XCTAssertLessThanOrEqual(extent, 400.001)
            let box = CGRect(origin: .zero, size: size)
            XCTAssertTrue(
                overview.placements.allSatisfy { box.contains(view.camera.project($0.center, size: size)) })
            view.stretch(to: count < 1000 ? 6 : 10.5, near: nil, size: size, in: collection)
            XCTAssertGreaterThan(view.camera.scale, 0.56)
            let expanded = view.layout(in: collection, size: size)
            XCTAssertTrue(expanded.placements.contains { box.contains(view.camera.project($0.center, size: size)) })
            XCTAssertEqual(expanded.placements.count, count)
            view.stretch(to: 0, near: nil, size: size, in: collection)
            XCTAssertEqual(view.camera.scale, initialScale, accuracy: 1e-9)
            let restored = view.layout(in: collection, size: size)
            for (a, b) in zip(overview.placements, restored.placements) {
                XCTAssertEqual(a.id, b.id)
                let projected = view.camera.project(b.center, size: size)
                XCTAssertEqual(projected.x, a.center.x * initialScale + size.width / 2, accuracy: 0.00001)
                XCTAssertEqual(projected.y, a.center.y * initialScale + size.height / 2, accuracy: 0.00001)
            }
        }
    }

    func testExactEventLockSurvivesSingleStepExtremeAndFastScrubs() throws {
        let sample = Chronology(events: Array(series.events.prefix(8)))
        for chosen in sample.events {
            var view = TimeViewport()
            let initial = view.fit(sample, size: size)
            let world = CGPoint(x: 0, y: initial.axis.y(for: chosen.date))
            let pin = view.camera.project(world, size: size)
            view.setExpansion(600, at: pin, size: size, in: sample)
            for e in [600.0, 240, 60, 0.01, 0, 600, 0] {
                view.stretch(to: e, near: chosen.date, size: size, in: sample)
                let axis = view.axis(in: sample, size: size)
                let p = view.camera.project(.init(x: 0, y: axis.y(for: chosen.date)), size: size)
                XCTAssertEqual(p.y, pin.y, accuracy: 1e-6)
            }
        }
        let many = Chronology(
            events: (0..<1500).map {
                .init(id: "\($0)", date: Date(timeIntervalSinceReferenceDate: 800000000 + Double($0) * 86400))
            })
        let chosen = many.events[375]
        var view = TimeViewport()
        let start = view.fit(many, size: size)
        let y = start.axis.y(for: chosen.date)
        let pin = view.camera.project(.init(x: 0, y: y), size: size)
        for i in 1...80 {
            view.stretch(to: Double(i) * 0.125, near: chosen.date, size: size, in: many)
            let axis = view.axis(in: many, size: size)
            let p = view.camera.project(.init(x: 0, y: axis.y(for: chosen.date)), size: size)
            XCTAssertEqual(p.y, pin.y, accuracy: 1e-6)
        }
    }

    func testRulerStaysContinuousUnderAutomaticMagnification() {
        var view = TimeViewport()
        _ = view.fit(series, size: size)
        let selected = series.events[24]
        var previous = view.axis(in: series, size: size).length * view.camera.scale
        for index in 1...800 {
            view.stretch(to: Double(index) / 100, near: selected.date, size: size, in: series)
            let next = view.axis(in: series, size: size).length * view.camera.scale
            XCTAssertGreaterThan(next, previous)
            XCTAssertLessThan(next / previous, 1.015)
            previous = next
        }
    }

    func testRestoredViewportKeepsCenterDateAfterResize() throws {
        var view = TimeViewport()
        _ = view.fit(series, size: size)
        view.stretch(to: 2, near: nil, size: size, in: series)
        view.camera.pan(.init(width: 30, height: 145))
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let date = view.axis(in: series, size: size).date(at: view.camera.world(center, size: size).y)
        var restored = try JSONDecoder().decode(TimeViewport.self, from: JSONEncoder().encode(view))
        let small = CGSize(width: 740, height: 360)
        restored.resize(from: size, to: small, in: series)
        let p = restored.camera.project(
            .init(x: 0, y: restored.axis(in: series, size: small).y(for: date)), size: small)
        XCTAssertEqual(p.y, small.height / 2, accuracy: 1e-6)
    }

    func testPanAndZoomThroughBroadHierarchyKeepVisibleLevelsAndAnchor() throws {
        let extent = CGRect(x: -88000, y: -365, width: 176000, height: 440)
        var camera = AtlasCamera()
        camera.fitTree(extent, size: size)
        XCTAssertLessThan(camera.scale, 0.01)
        XCTAssertGreaterThan(camera.rowScale * 80, 42)
        let clip = camera.visible(in: size)
        XCTAssertTrue(clip.contains(extent))
        let stored = try JSONDecoder().decode(AtlasCamera.self, from: JSONEncoder().encode(camera))
        XCTAssertEqual(camera, stored)
        let pivot = CGPoint(x: 158, y: 224)
        let focus = camera.world(pivot, size: size)
        let original = camera
        for direction in [1.0, -1.0] {
            for _ in 0..<1500 {
                let previous = camera.rowScale
                camera.zoom(by: direction * 0.007, at: pivot, size: size)
                let p = camera.project(focus, size: size)
                XCTAssertEqual(p.x, pivot.x, accuracy: 1e-6)
                XCTAssertEqual(p.y, pivot.y, accuracy: 1e-6)
                XCTAssertGreaterThan((camera.rowScale - previous) * direction, 0)
                if camera.scale > 1 { XCTAssertEqual(camera.scale, camera.rowScale) }
            }
        }
        XCTAssertEqual(camera.rowScale, original.rowScale, accuracy: 1e-7)
        camera.fit(extent, size: size)
        XCTAssertEqual(camera.rowScale, camera.scale)
    }

    func testOffAxisSelectionStaysVisibleAcrossReflowReverseAndReopen() throws {
        let size = CGSize(width: 940, height: 550)
        let pivot = CGPoint(x: size.width / 2, y: size.height / 2)
        let start = Date(timeIntervalSinceReferenceDate: 812_345_678.125)
        for (count, index) in [(100, 75), (1000, 750), (10000, 7500)] {
            let collection = Chronology(
                events: (0..<count).map {
                    .init(id: "\($0)", date: start.addingTimeInterval(Double($0) * 86400))
                })
            var view = TimeViewport()
            let selected = collection.events[index]
            _ = view.fit(collection, size: size)
            view.focus(selected.date)
            var layout = view.layout(in: collection, size: size)
            view.camera.focus(on: try XCTUnwrap(layout.placement(for: selected.id)).center, scale: 1)
            XCTAssertFalse(CGRect(origin: .zero, size: size).contains(view.camera.project(.zero, size: size)))
            for i in 1...24 {
                // Several inputs arrive before a layout can be delivered.
                view.hold(selected.id, in: layout, displayed: view.camera, size: size)
                for j in 1...3 {
                    view.stretch(to: Double(3 * (i - 1) + j) / 6, near: selected.date, size: size, in: collection)
                }
                if i.isMultiple(of: 4) { view.reverse(around: nil, in: collection, size: size) }
                if i == 7 { view = try JSONDecoder().decode(TimeViewport.self, from: JSONEncoder().encode(view)) }
                layout = view.resolve(in: collection, size: size)
                let point = view.camera.project(
                    try XCTUnwrap(layout.placement(for: selected.id)).center, size: size)
                XCTAssertEqual(point.x, pivot.x, accuracy: 1e-8)
                XCTAssertEqual(point.y, pivot.y, accuracy: 1e-8)
            }
            view.releasePin()
            XCTAssertNil(view.pinnedID)
        }
    }

    func testHoldAcrossDateUndoAndRemoval() throws {
        var view = TimeViewport()
        _ = view.fit(series, size: size)
        let id = series.events[21].id
        let historical = Date(timeIntervalSinceReferenceDate: -600_000_000)
        var revised = series.events
        revised[21] = .init(id: id, date: historical)
        let older = Chronology(events: revised)
        view.focus(historical)
        let frame = view.layout(in: older, size: size)
        view.camera.focus(on: try XCTUnwrap(frame.placement(for: id)).center, scale: 1)
        view.hold(id, in: frame, displayed: view.camera, size: size)
        let restored = view.resolve(in: series, size: size)
        XCTAssertEqual(view.anchor, series.events[21].date)
        let point = view.camera.project(try XCTUnwrap(restored.placement(for: id)).center, size: size)
        XCTAssertEqual(point, CGPoint(x: size.width / 2, y: size.height / 2))
        let removed = Chronology(events: series.events.filter { $0.id != id })
        _ = view.resolve(in: removed, size: size)
        XCTAssertNil(view.pinnedID)
    }

    func testImmediateReverseOrderDoesNotDependOnACompletedLayout() {
        let models = Chronology(
            events: (0..<1500).map {
                .init(id: "\($0)", date: Date(timeIntervalSince1970: Double($0 / 2)))
            })
        var viewport = TimeViewport()
        let previous = viewport.fit(models, size: size)
        viewport.reverse(around: nil, in: models, size: size)
        let requested = models.identifiers(reversed: viewport.reversed)
        XCTAssertNotEqual(requested, previous.placements.map(\.id))
        XCTAssertEqual(requested, viewport.layout(in: models, size: size).placements.map(\.id))
        XCTAssertEqual(requested.prefix(4), ["1498", "1499", "1496", "1497"])
    }
}
