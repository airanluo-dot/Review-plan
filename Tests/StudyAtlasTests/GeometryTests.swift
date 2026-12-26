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
        var camera = AtlasCamera()
        camera.focus(on: .zero, scale: 0.067)
        var density = AtlasDensity(camera: camera, size: size)
        for i in 0..<10000 {
            let screen = CGPoint(x: 100 + i % 800, y: 72 + i % 400)
            density.add(String(i), at: camera.world(screen, size: size))
        }
        XCTAssertEqual(density.layers.filter(\.interactive).count, 1)
        XCTAssertEqual(density.layers.reduce(0) { $0 + $1.opacity }, 1, accuracy: 1e-12)
        for layer in density.layers {
            XCTAssertEqual(Set(layer.groups.flatMap(\.ids)).count, 10000)
            XCTAssertLessThan(layer.groups.count, 400)
            for (i, group) in layer.groups.enumerated() {
                XCTAssertFalse(layer.groups.dropFirst(i + 1).contains { $0.frame.intersects(group.frame) })
            }
        }
    }

    func testDensityMovesWithContentAndKeepsSidesSeparate() {
        let size = CGSize(width: 940, height: 520)
        var camera = AtlasCamera()
        camera.focus(on: .zero, scale: 0.04)
        func layers(_ camera: AtlasCamera) -> [AtlasDensity.Layer] {
            var density = AtlasDensity(camera: camera, size: size, separateSides: true)
            for x in [-155, -86, 86, 155] { density.add(String(x), at: CGPoint(x: x, y: 0)) }
            return density.layers
        }
        let before = layers(camera)
        camera.pan(CGSize(width: 37.25, height: -13.5))
        let after = layers(camera)
        for (old, new) in zip(before, after) {
            XCTAssertEqual(old.groups.count, 2)
            XCTAssertEqual(old.groups.map(\.ids), new.groups.map(\.ids))
            for (a, b) in zip(old.groups, new.groups) {
                XCTAssertEqual(b.frame.midX - a.frame.midX, 37.25, accuracy: 0.0001)
                XCTAssertEqual(b.frame.midY - a.frame.midY, -13.5, accuracy: 0.0001)
            }
        }
    }

    func testNoZoomBoundaryLosesAFile() {
        let size = CGSize(width: 940, height: 520)
        for e in [0.01, 0.999999, 1, 1.000001, 5, 17.2, 350] {
            var camera = AtlasCamera()
            camera.focus(on: .zero, scale: 0.42 * exp2(-e))
            var density = AtlasDensity(camera: camera, size: size)
            for i in 0..<30 { density.add(String(i), at: CGPoint(x: i * 15, y: i * 9)) }
            XCTAssertEqual(density.layers.filter(\.interactive).count, 1)
            for layer in density.layers {
                XCTAssertEqual(layer.groups.flatMap(\.ids).count, 30)
                XCTAssertTrue(layer.groups.allSatisfy { $0.frame.midX.isFinite && $0.frame.midY.isFinite })
            }
        }
    }

    func testVisibleMembersRemainHittableAtWindowEdges() throws {
        let size = CGSize(width: 940, height: 550)
        let viewport = CGRect(origin: .zero, size: size)
        for direction in [-1.0, 1.0] {
            for index in 1...18 {
                var camera = AtlasCamera()
                camera.focus(on: .zero, scale: 0.0415)
                camera.pan(.init(width: direction * Double(index) * 2.3, height: direction * Double(index) * 0.9))
                var density = AtlasDensity(camera: camera, size: size, separateSides: index.isMultiple(of: 2))
                var inside = Set<String>()
                for x in -13...13 {
                    for y in -8...8 {
                        let id = "\(x)-\(y)"
                        let screen = CGPoint(
                            x: direction > 0 ? Double(x) * 2.7 : size.width - Double(x) * 2.7,
                            y: direction < 0 ? Double(y) * 1.6 : size.height - Double(y) * 1.6)
                        let world = camera.world(screen, size: size)
                        density.add(id, at: world)
                        if viewport.contains(camera.project(world, size: size)) { inside.insert(id) }
                    }
                }
                let layer = try XCTUnwrap(density.layers.first(where: { $0.interactive }))
                let hit = Set(layer.groups.filter { $0.frame.intersects(viewport) }.flatMap(\.ids))
                XCTAssertTrue(inside.isSubset(of: hit))
            }
        }
    }
}
