import Foundation
import StudyCore
import XCTest

@testable import StudyAtlas

final class AtlasTraceTests: XCTestCase {
    private let size = CGSize(width: 1024, height: 528)
    private func makeSeries(_ n: Int, tied: Int = 1) -> Chronology {
        Chronology(
            events: (0..<n).map { i in
                .init(id: String(i), date: Date(timeIntervalSince1970: 1_700_000_000 + Double(i / tied) * 86400))
            })
    }

    func testEverySummaryRetainsItsOwnPathAfterCoalescing() throws {
        let series = makeSeries(1600, tied: 1600)
        let first = series.events[0].date
        for direction in [false, true] {
            let frame = series.layout(height: 400, expansion: 12, reversed: direction, anchor: first)
            for scale in [0.04, 0.14, 0.16, 0.160001, 0.18, 0.26, 0.32, 0.389] {
                var camera = AtlasCamera()
                camera.focus(on: .zero, scale: scale)
                let plan = AtlasTrace(timeline: frame, camera: camera, size: size, selected: "111")
                let paths = Set(plan.paths)
                XCTAssertEqual(paths.count, plan.paths.count)
                XCTAssertTrue(plan.labels.isEmpty)
                XCTAssertGreaterThan(plan.summaryCount, 0)
                for group in plan.markers where !group.ids.isEmpty {
                    let source = try XCTUnwrap(frame.placement(for: group.representative))
                    XCTAssertTrue(Set(source.segmentRange).isSubset(of: paths), "Missing shared edge at \(scale)")
                    for i in source.segmentRange {
                        XCTAssertGreaterThanOrEqual(plan.emphasis[i] ?? 0, group.growth)
                    }
                }
                let chosen = try XCTUnwrap(frame.placement(for: "111"))
                XCTAssertTrue(Set(chosen.segmentRange).isSubset(of: paths))
            }
        }
    }

    func testOverviewSelectsOnlyRequiredHierarchyPaths() throws {
        let tree = try AtlasTree(
            catalog: Catalog(files: [:]), loose: (0..<10_000).map { "课程 \($0/50)/复习材料 \($0).txt" })
        let canopy = try Canopy(tree: tree)
        var camera = AtlasCamera()
        camera.fitTree(canopy.bounds, size: size)
        let chosen = tree.files[5237]
        let trace = AtlasTrace(tree: canopy, camera: camera, size: size, selected: chosen)
        let drawn = Set(trace.paths)
        XCTAssertEqual(drawn.count, trace.paths.count)
        XCTAssertLessThan(drawn.count, 1000)
        XCTAssertEqual(Set(trace.markers.flatMap(\.ids)), Set(tree.order))
        XCTAssertTrue(trace.markers.contains { $0.representative == chosen && $0.growth == 1 })
        for target in trace.markers {
            for key in tree.chain(to: target.representative) {
                let index = try XCTUnwrap(canopy.index(for: key))
                XCTAssertTrue(drawn.contains(index))
                XCTAssertGreaterThanOrEqual(trace.emphasis[index] ?? 0, target.growth)
                if let stem = canopy.placements[index].stem {
                    let start = try XCTUnwrap(canopy.index(for: stem.representative))
                    XCTAssertTrue(drawn.contains(start))
                    XCTAssertGreaterThanOrEqual(trace.supports[start] ?? 0, target.growth)
                }
            }
        }
    }

    func testTraceNeverCrossesSelectionLayoutOrModelBoundaries() throws {
        let inputs = makeSeries(50)
        let date = inputs.events[23].date
        let first = inputs.layout(height: 380, expansion: 0, reversed: false, anchor: date)
        var camera = AtlasCamera()
        camera.fit(first.bounds, size: size)
        func key(_ frame: Chronology.Layout, _ selection: String? = nil) -> AtlasTrace.Key? {
            AtlasTrace(timeline: frame, camera: camera, size: size, selected: selection).key
        }
        let original = try XCTUnwrap(key(first))
        XCTAssertEqual(key(first), original)
        XCTAssertNotEqual(key(first, "4"), original)
        let moved = inputs.layout(height: 380, expansion: 1e-8, reversed: false, anchor: date)
        XCTAssertNotEqual(key(moved), original)
        let changed = makeSeries(50).layout(height: 380, expansion: 0, reversed: false, anchor: date)
        XCTAssertNotEqual(key(changed), original)
        camera.pan(.init(width: 0.001, height: 0))
        XCTAssertNotEqual(key(first), original)
    }

    func testRapidDirectionChangesRejectObsoleteWork() {
        let series = makeSeries(1800)
        let pivot = CGPoint(x: 512, y: 260)
        var active = TimeViewport()
        let first = active.fit(series, size: size)
        func intent(_ value: Double) -> TimeViewport {
            var next = active
            next.setExpansion(value, at: pivot, size: size, in: series)
            return next
        }
        let a = intent(3), b = intent(4), c = intent(5)
        XCTAssertTrue(c.accepts(b, after: first.axis))
        XCTAssertFalse(a.accepts(b, after: first.axis))
        let shown = c.axis(in: series, size: size)
        XCTAssertTrue(a.accepts(b, after: shown))
        XCTAssertFalse(b.accepts(a, after: shown))
        var reversed = c
        reversed.reverse(around: nil, in: series, size: size)
        XCTAssertFalse(reversed.accepts(c, after: shown))
        XCTAssertTrue(reversed.accepts(reversed, after: shown))
        active.hold("900", in: first, displayed: active.camera, size: size)
        XCTAssertNotNil(active.pinnedID)
        XCTAssertFalse(active.accepts(c, after: shown))
    }
}
