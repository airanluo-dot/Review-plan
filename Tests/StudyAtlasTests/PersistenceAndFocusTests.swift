import Foundation
import XCTest

@testable import StudyAtlas

final class PersistenceAndFocusTests: XCTestCase {
    private let window = CGSize(width: 940, height: 550)

    private func series(_ count: Int) -> Chronology {
        Chronology(
            events: (0..<count).map {
                .init(id: "\($0)", date: Date(timeIntervalSinceReferenceDate: Double($0) * 86400))
            })
    }

    func testEmptyCollectionAndInvalidInputsDoNotCorruptPreferences() throws {
        var state = TimeViewport()
        let empty = series(0)
        let first = state.fit(empty, size: window)
        XCTAssertTrue(first.placements.isEmpty)
        XCTAssertTrue(state.isValid)
        let old = state
        state.stretch(to: 10, near: nil, size: window, in: empty)
        state.setExpansion(.nan, at: .zero, size: window, in: empty)
        state.setExpansion(1, at: CGPoint(x: CGFloat.infinity, y: 6), size: window, in: empty)
        state.camera.pan(.init(width: CGFloat.nan, height: -5))
        XCTAssertEqual(state, old)
        XCTAssertEqual(TimeViewport.expansion(for: .nan), 0)
        XCTAssertEqual(TimeViewport.slider(for: .infinity), 0)
        let items = series(400)
        let layout = state.fit(items, size: window)
        state.hold("200", in: layout, displayed: state.camera, size: window)
        _ = state.resolve(in: items, size: window)
        XCTAssertTrue(state.isValid)
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(TimeViewport.self, from: encoded)
        XCTAssertEqual(decoded, state)
        let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        func corrupt(_ key: String, _ field: String, _ value: Any) throws -> TimeViewport {
            var next = archive
            var object = try XCTUnwrap(next[key] as? [String: Any])
            object[field] = value
            next[key] = object
            return try JSONDecoder().decode(TimeViewport.self, from: JSONSerialization.data(withJSONObject: next))
        }
        XCTAssertFalse(try corrupt("adaptation", "compensation", -1).isValid)
        XCTAssertFalse(try corrupt("adaptation", "begin", 1e10).isValid)
        XCTAssertFalse(try corrupt("adaptation", "heldRelief", -1).isValid)
        XCTAssertFalse(try corrupt("adaptation", "heldRelief", 1000).isValid)
        XCTAssertFalse(try corrupt("pin", "id", "").isValid)
        XCTAssertFalse(try corrupt("camera", "exponent", 401).isValid)
        XCTAssertFalse(try corrupt("camera", "fittedExponent", -401).isValid)
    }

    func testFocusPreservesDenseRulerAndAllCoincidentHitTargets() throws {
        let start = Date(timeIntervalSince1970: 1_778_068_800)
        let series = Chronology(
            events: (0..<250).map { i in
                .init(id: String(i), date: start.addingTimeInterval(Double(i / 5) * 60))
            })
        let size = CGSize(width: 1024, height: 528)
        let bounds = CGRect(origin: .zero, size: size)
        let target = series.events[122]
        var view = TimeViewport()
        let initial = view.fit(series, size: size)
        view.focus(target.date)
        XCTAssertEqual(view.axis(in: series, size: size).pointsPerSecond, initial.axis.pointsPerSecond)
        XCTAssertEqual(view.camera.scale, 1)
        for step in [4.4, 7, 29, 200, 600, 4.4] {
            view.stretch(to: step, near: target.date, size: size, in: series)
            let frame = view.layout(in: series, size: size)
            let trace = AtlasTrace(timeline: frame, camera: view.camera, size: size, selected: target.id)
            let labels = AtlasLabels(scale: view.camera.scale)
            for i in 120...124 {
                let item = try XCTUnwrap(frame.placement(for: String(i)))
                XCTAssertEqual(item.axisY, 0)
                XCTAssertTrue(trace.labels.contains(i))
                let point = view.camera.project(item.center, size: size)
                let area = labels.event(at: point).card
                XCTAssertGreaterThan(area.minX, bounds.minX)
                XCTAssertLessThan(area.maxX, bounds.maxX)
                XCTAssertGreaterThan(area.minY, bounds.minY)
                XCTAssertLessThan(area.maxY, bounds.maxY)
            }
            view = try JSONDecoder().decode(TimeViewport.self, from: JSONEncoder().encode(view))
            XCTAssertTrue(view.isValid)
        }
        // Re-entering the overview releases the manual baseline.
        let overview = view.fit(series, size: size)
        XCTAssertEqual(overview.placements, initial.placements)
        XCTAssertLessThan(view.camera.scale, 1)
        view.stretch(to: 4.4, near: target.date, size: size, in: series)
        let before = view.axis(in: series, size: size).pointsPerSecond
        view.focus(target.date)
        view.focus(target.date)
        XCTAssertEqual(view.axis(in: series, size: size).pointsPerSecond, before)
        view.stretch(to: 5.4, near: target.date, size: size, in: series)
        XCTAssertEqual(view.axis(in: series, size: size).pointsPerSecond, 2 * before, accuracy: 1e-8)
        XCTAssertEqual(view.camera.scale, 1)
    }

    func testSideBranchWithoutExplicitSelectionAndPanningOutsideTheData() throws {
        let items = series(1000)
        var state = TimeViewport()
        _ = state.fit(items, size: window)
        state.focus(items.events[740].date)
        let layout = state.layout(in: items, size: window)
        let card = try XCTUnwrap(layout.placement(for: "740"))
        state.camera.focus(on: card.center, scale: 1)
        let center = CGPoint(x: window.width / 2, y: window.height / 2)
        XCTAssertFalse((0...window.width).contains(state.camera.project(.zero, size: window).x))
        state.hold(nil, in: layout, displayed: state.camera, size: window)
        XCTAssertEqual(state.pinnedID, card.id)
        state.stretch(to: 11.54, near: nil, size: window, in: items)
        let next = state.resolve(in: items, size: window)
        XCTAssertEqual(
            state.camera.project(try XCTUnwrap(next.placement(for: card.id)).center, size: window), center)
        state.releasePin()
        let pair = series(2)
        _ = state.fit(pair, size: window)
        state.setExpansion(10, at: center, size: window, in: pair)
        let gap = state.layout(in: pair, size: window)
        state.hold(nil, in: gap, displayed: state.camera, size: window)
        XCTAssertNil(state.pinnedID)
        state.stretch(to: 8, near: nil, size: window, in: pair)
        let contracted = state.resolve(in: pair, size: window)
        XCTAssertEqual(
            contracted.axis.date(at: state.camera.world(center, size: window).y),
            Date(timeIntervalSinceReferenceDate: 43200))
        _ = state.fit(pair, size: window)
        let blank = CGPoint(x: center.x, y: 5)
        let first = try XCTUnwrap(pair.events.first)
        let before = state.camera.project(
            .init(x: 0, y: state.axis(in: pair, size: window).y(for: first.date)), size: window)
        state.setExpansion(12.35, at: blank, size: window, in: pair)
        let after = state.camera.project(
            .init(x: 0, y: state.axis(in: pair, size: window).y(for: first.date)), size: window)
        XCTAssertEqual(after.y, before.y, accuracy: 1e-6)
    }

    func testWideFitStartsWithOneReadableDensityLayer() throws {
        for width in [4500.0, 18000.0, 100000.0, 900000.0] {
            var camera = AtlasCamera()
            camera.fitTree(CGRect(x: -width / 2, y: -230, width: width, height: 280), size: window)
            var density = AtlasDensity(camera: camera, size: window)
            for i in 0..<1000 {
                density.add(String(i), at: .init(x: Double(i - 500) * width / 1000, y: -180))
            }
            let layer = try XCTUnwrap(density.layers.first { $0.interactive })
            XCTAssertEqual(layer.opacity, 1, accuracy: 1e-12)
            let hits = layer.groups.filter { $0.frame.intersects(CGRect(origin: .zero, size: window)) }
            XCTAssertEqual(Set(hits.flatMap(\.ids)).count, 1000)
            for (index, hit) in hits.enumerated() {
                XCTAssertFalse(hits.dropFirst(index + 1).contains { $0.frame.intersects(hit.frame) })
            }
        }
    }
}
