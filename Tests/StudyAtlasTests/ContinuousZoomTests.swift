import Foundation
import StudyCore
import XCTest

@testable import StudyAtlas

final class ContinuousZoomTests: XCTestCase {
    private let size = CGSize(width: 940, height: 550)
    private let epoch = Date(timeIntervalSinceReferenceDate: 810_000_000)

    private func dates(_ count: Int, together: Int = 1) -> Chronology {
        Chronology(
            events: (0..<count).map { i in
                let seconds = Double(i / together) * 86400
                return .init(id: String(i), date: epoch.addingTimeInterval(seconds))
            })
    }

    private func groups(_ frame: Chronology.Layout, _ camera: AtlasCamera) -> [AtlasDensity.Group] {
        var density = AtlasDensity(camera: camera, size: size, separateSides: true)
        for item in frame.placements {
            density.add(item.id, at: item.center, ordinal: item.sourceIndex)
        }
        return density.groups
    }

    private func check(
        _ groups: [AtlasDensity.Group], count: Int, file: StaticString = #filePath, line: UInt = #line
    ) {
        let all = groups.flatMap(\.ids)
        XCTAssertEqual(all.count, count, file: file, line: line)
        XCTAssertEqual(Set(all).count, count, file: file, line: line)
        for (i, group) in groups.enumerated() {
            XCTAssertTrue(group.ids.contains(group.representative), file: file, line: line)
            XCTAssertTrue(group.growth > 0 && group.growth <= 1, file: file, line: line)
            let collision = groups.dropFirst(i + 1).first { group.frame.intersects($0.frame) }
            if let collision {
                return XCTFail("Overlapping targets \(group.frame) \(collision.frame)", file: file, line: line)
            }
        }
    }

    func testRebasingAtFirstFractionalTickDoesNotReassignSummaries() throws {
        for count in [100, 400, 1600, 10_000] {
            let series = dates(count)
            var view = TimeViewport()
            let initial = view.fit(series, size: size)
            let before = groups(initial, view.camera)
            check(before, count: count)
            for y in [150.0, 275.0, 350.0] {
                var next = view
                if y == 350 {
                    let selected = series.events[count * 3 / 4]
                    next.hold(selected.id, in: initial, displayed: view.camera, size: size)
                    next.stretch(to: 1e-7, near: selected.date, size: size, in: series)
                } else {
                    next.setExpansion(1e-7, at: CGPoint(x: 470, y: y), size: size, in: series)
                }
                let layout = next.resolve(in: series, size: size)
                let after = groups(layout, next.camera)
                XCTAssertEqual(before.count, after.count)
                for (a, b) in zip(before, after) {
                    XCTAssertEqual(a.representative, b.representative)
                    XCTAssertEqual(a.ids, b.ids)
                    XCTAssertEqual(a.frame.midX, b.frame.midX, accuracy: 0.0001)
                    XCTAssertEqual(a.frame.midY, b.frame.midY, accuracy: 0.0001)
                    XCTAssertEqual(a.growth, b.growth, accuracy: 0.0001)
                }
            }
        }
    }

    func testDistantColumnsDoNotSnapBackOnAClusteredTimeline() {
        // The original 22-point clearance window moved a visible card by
        // more than 130 pt in one such step. Check the entire release interval.
        let series = dates(10_000, together: 5)
        var view = TimeViewport()
        var old = view.fit(series, size: size)
        let focus = series.events[5000].date
        let box = CGRect(origin: .zero, size: size)
        var largest: CGFloat = 0
        for step in 0...56 {
            let camera = view.camera
            view.stretch(to: 4.2 + Double(step) * 0.02, near: focus, size: size, in: series)
            let frame = view.resolve(in: series, size: size)
            if step != 0 {
                let before = AtlasTransform(camera, size: size)
                let after = AtlasTransform(view.camera, size: size)
                for i in old.placements.indices {
                    let a = before.project(old.placements[i].center)
                    let b = after.project(frame.placements[i].center)
                    if box.contains(a) || box.contains(b) {
                        largest = max(largest, abs(a.x - b.x), abs(a.y - b.y))
                    }
                }
            }
            old = frame
        }
        print(String(format: "ATLAS_MOTION clustered files=10000 stops=0.02 max_delta_pt=%.4f", largest))
        XCTAssertLessThan(largest, 9)
    }

    func testGrowingMarkersStayOnTheirOwnBranchAndNeverOverlay() throws {
        let series = dates(1_600, together: 16)
        var view = TimeViewport()
        let layout = view.fit(series, size: size)
        let pivot = CGPoint(x: 470, y: 275)
        let rectangle = CGRect(origin: .zero, size: size)
        let region = rectangle.insetBy(dx: 70, dy: 70)
        var intermediate = 0
        var previous = [String: AtlasDensity.Group]()
        for step in 0...128 {
            var camera = view.camera
            camera.zoom(by: Double(step) / 48, at: pivot, size: size)
            let values = groups(layout, camera)
            let visible = values.filter { $0.frame.intersects(rectangle) }
            let covered = visible.flatMap(\.ids)
            let needed = layout.placements.filter { region.contains(camera.project($0.center, size: size)) }
            XCTAssertTrue(Set(needed.map(\.id)).isSubset(of: Set(covered)))
            check(values, count: values.reduce(0) { $0 + $1.ids.count })
            for item in visible {
                if item.growth < 1 { intermediate += 1 }
                let entry = try XCTUnwrap(layout.placement(for: item.representative))
                let point = camera.project(entry.center, size: size)
                XCTAssertEqual(point.y, item.frame.midY, accuracy: 1e-7)
                XCTAssertEqual(point.x < pivot.x, item.frame.midX < pivot.x)
                if let old = previous[item.representative] {
                    XCTAssertLessThan(abs(item.frame.midX - old.frame.midX), 8)
                    XCTAssertLessThan(abs(item.frame.midY - old.frame.midY), 5)
                }
            }
            previous = Dictionary(uniqueKeysWithValues: visible.map { ($0.representative, $0) })
        }
        XCTAssertGreaterThan(intermediate, 100)
    }

    func testColumnBoundaryStaysInANarrowViewportDuringStretch() {
        // One side has 800 items in 50-label columns. A coincident group at
        // the seam used to leave a 590 pt viewport altogether for 7–9 ticks.
        let window = CGSize(width: 590, height: 332)
        let box = CGRect(origin: .zero, size: window)
        for cluster in [5, 16] {
            let series = dates(1600, together: cluster)
            let focus = series.events[800]
            var viewport = TimeViewport()
            _ = viewport.fit(series, size: window)
            for direction in [false, true] {
                if direction { viewport.reverse(around: focus.date, in: series, size: window) }
                for step in 0...50 {
                    let level = 8.5 + 0.04 * Double(direction ? 50 - step : step)
                    viewport.stretch(to: level, near: focus.date, size: window, in: series)
                    let frame = viewport.resolve(in: series, size: window)
                    XCTAssertTrue(
                        frame.placements.contains { event in
                            event.date == focus.date
                                && box.contains(viewport.camera.project(event.center, size: window))
                        }, "\(cluster) events, level \(level)")
                }
            }
        }
    }

    func testOverviewDoesNotHandFilesToAnInvisibleHit() throws {
        let tree = try AtlasTree(
            catalog: Catalog(files: [:]), loose: (0..<1600).map { "小组-\($0/40)/Lesson\($0).txt" })
        let layout = try Canopy(tree: tree)
        var camera = AtlasCamera()
        camera.fitTree(layout.bounds, size: size)
        var sawEntering = false
        for i in 0...12 {
            camera.zoom(by: Double(i) * 0.003, at: .init(x: 470, y: 275), size: size)
            var density = AtlasDensity(camera: camera, size: size)
            for item in layout.placements {
                density.add(item.id, at: item.center, ordinal: item.ordinal, tier: item.priority)
            }
            let marks = density.markers
            var seen = Set<String>()
            for (i, mark) in marks.enumerated() {
                XCTAssertFalse(marks.dropFirst(i + 1).contains { $0.frame.intersects(mark.frame) })
                if mark.growth < AtlasDensity.activation {
                    XCTAssertTrue(mark.ids.isEmpty)
                    sawEntering = true
                }
                for member in mark.ids { XCTAssertTrue(seen.insert(member).inserted) }
            }
            let viewport = CGRect(origin: .zero, size: size)
            XCTAssertTrue(
                layout.placements.allSatisfy {
                    !viewport.contains(camera.project($0.center, size: size)) || seen.contains($0.id)
                })
        }
        XCTAssertTrue(sawEntering)
    }

    func testMaximumLibraryHasNoMissingOrRepeatedAssignments() {
        // The actual on-disk file-count limit, not just a benchmark size.
        let series = dates(ContentPath.maxFiles, together: 5)
        var view = TimeViewport()
        let frame = view.fit(series, size: size)
        let targets = groups(frame, view.camera)
        check(targets, count: series.events.count)
        XCTAssertLessThan(targets.count, 250)
        XCTAssertEqual(Set(targets.flatMap(\.ids)), Set(series.events.map(\.id)))
    }

    func testSummaryGripKeepsTheSameRenderedPixelThroughTheGutterTransition() throws {
        let source = dates(1600, together: 5)
        var viewport = TimeViewport()
        let initial = viewport.fit(source, size: size)
        let target = try XCTUnwrap(groups(initial, viewport.camera).first { $0.ids.count > 1 })
        let key = target.representative
        let focus = try XCTUnwrap(initial.placement(for: key))
        viewport.hold(key, in: initial, displayed: viewport.camera, size: size, displayedMarker: true)
        XCTAssertEqual(viewport.pinnedID, key)
        for expansion in [0.001, 1, 4.5, 5, 6, 7.5, 8.7, 10, 3, 0] {
            viewport.stretch(to: expansion, near: focus.date, size: size, in: source)
            let frame = viewport.resolve(in: source, size: size)
            let item = try XCTUnwrap(frame.placement(for: key))
            let point = viewport.camera.project(item.center, size: size)
            let offset = AtlasDensity.gutter(for: item.center.x, scale: viewport.camera.scale)
            XCTAssertEqual(point.x + offset, target.frame.midX, accuracy: 1e-5)
            XCTAssertEqual(point.y, target.frame.midY, accuracy: 1e-5)
        }
        let state = try JSONDecoder().decode(TimeViewport.self, from: JSONEncoder().encode(viewport))
        XCTAssertEqual(viewport, state)
    }
}
