import Foundation
import XCTest

@testable import StudyCanvas

final class CanvasIndexTests: XCTestCase {
    func testVisibilityAgainstExhaustiveSearchAndHitOrder() {
        var layout = CanvasLayout()
        layout.include(makeItems(640))
        layout.arrange(.grid, ids: layout.referencedIDs)
        for i in stride(from: 0, to: 640, by: 5) {
            layout.move([layout.nodes[i].id], by: CGSize(width: -1_525, height: -2_080))
        }
        let grid = CanvasIndex(layout.nodes)
        let moving = Set(layout.nodes.prefix(90).map(\.id))
        let delta = CGSize(width: 5_000, height: -500)
        for i in 0..<60 {
            let area = CGRect(
                x: i * 151 - 1_500, y: i * 83 - 1_100,
                width: 820 + i * 10, height: 450 + i * 5)
            let expected = layout.nodes.indices.filter { layout.nodes[$0].frame.intersects(area) }
            XCTAssertEqual(grid.query(area), expected)
            let hit = layout.nodes.indices.last { layout.nodes[$0].frame.contains(area.origin) }
            XCTAssertEqual(grid.hit(at: area.origin), hit)
            let dragged = layout.nodes.indices.filter { i in
                let node = layout.nodes[i]
                let frame =
                    moving.contains(node.id)
                    ? node.frame.offsetBy(dx: delta.width, dy: delta.height) : node.frame
                return frame.intersects(area)
            }
            XCTAssertEqual(grid.visible(in: area, moving: moving, by: delta), dragged)
        }
        XCTAssertTrue(grid.query(.null).isEmpty)
        XCTAssertEqual(grid.query(.infinite).count, layout.nodes.count)
    }

    func testDenseBoardVisibility() {
        let count = 10_000
        var layout = CanvasLayout()
        layout.include(makeItems(count))
        layout.arrange(.grid, ids: layout.referencedIDs)
        let clock = ContinuousClock()
        let buildStart = clock.now
        let grid = CanvasIndex(layout.nodes)
        let buildDuration = buildStart.duration(to: clock.now)
        var hits = 0
        let duration = clock.measure {
            for step in 0..<1_000 {
                let x = (step * 53) % 33_000
                let y = (step * 37) % 19_000
                let area = CGRect(x: x, y: y, width: 1_440, height: 900)
                hits += grid.query(area).count
            }
        }
        var overview = CanvasViewport()
        overview.fit(grid.bounds, in: CGSize(width: 900, height: 600))
        let boxes = grid.overviewRects(at: grid.query(grid.bounds), viewport: overview)
        XCTAssertEqual(boxes.count, count)
        XCTAssertTrue(boxes.allSatisfy { $0.width >= 1 && $0.height >= 1 })
        for i in boxes.indices {
            if i % 100 > 0 { XCTAssertGreaterThanOrEqual(boxes[i].minX - boxes[i - 1].maxX, 1) }
            if i >= 100 { XCTAssertGreaterThanOrEqual(boxes[i].minY - boxes[i - 100].maxY, 1) }
        }
        XCTAssertGreaterThan(hits, 10_000)
        XCTAssertLessThan(hits, 35_000)
        print(
            "Canvas geometry only | nodes \(count) | index \(buildDuration) | 1000 queries \(duration) | hits \(hits)"
        )
    }
}
