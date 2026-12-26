import Foundation
import StudyAtlas
import XCTest

final class GeometryTests: XCTestCase {
    func testCurvesWithRemoteEndpointsStayDrawable() {
        let viewport = CGRect(x: 0, y: 0, width: 640, height: 350)
        let cubic = AtlasCurve(
            CGPoint(x: 200, y: -1e160), CGPoint(x: 200, y: -1e159),
            CGPoint(x: 220, y: 1e159), CGPoint(x: 220, y: 1e160))
        var results = [AtlasCurve]()
        cubic.drawVisible(in: viewport) { results.append($0) }
        XCTAssertFalse(results.isEmpty)
        XCTAssertLessThan(results.count, 10)
        XCTAssertTrue(results.allSatisfy { abs($0.a.y) < 30000 && abs($0.d.y) < 30000 })
        AtlasCurve(.init(x: -100, y: 0), .init(x: -300, y: 0), .init(x: -800, y: 0), .init(x: -1000, y: 0))
            .drawVisible(in: viewport) { _ in XCTFail("Outside viewport") }
    }

    func testDenseOverviewAccountsForEveryFile() {
        let size = CGSize(width: 940, height: 520)
        var density = AtlasDensity()
        for i in 0..<10000 {
            density.add(String(i), at: CGPoint(x: 100 + i % 800, y: 72 + i % 400), in: size)
        }
        XCTAssertEqual(Set(density.groups.flatMap(\.ids)).count, 10000)
        XCTAssertLessThan(density.groups.count, 300)
    }
}
