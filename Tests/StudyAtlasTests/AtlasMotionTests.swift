import Foundation
import StudyAtlas
import XCTest

final class AtlasMotionTests: XCTestCase {
    func testReversalsAreMonotoneAndReachExactEndpoints() {
        for goal in [-400.0, -0.35, 0, 0.35, 600] {
            for velocity in [-100000.0, -4.0, 0, 4, 100000] {
                let start = 0.025
                let motion = AtlasMotion(from: start, to: goal, at: 5, duration: 0.17, velocity: velocity)
                var last = start
                XCTAssertEqual(motion.sample(at: 4.8).value, start)
                for i in 1...200 {
                    let step = motion.sample(at: 5 + Double(i) * 0.001)
                    if goal > start {
                        XCTAssertGreaterThanOrEqual(step.value, last)
                        XCTAssertLessThanOrEqual(step.value, goal)
                    } else {
                        XCTAssertLessThanOrEqual(step.value, last)
                        XCTAssertGreaterThanOrEqual(step.value, goal)
                    }
                    last = step.value
                }
                let end = motion.sample(at: 5.17)
                XCTAssertTrue(end.finished)
                XCTAssertEqual(end.value, goal)
                XCTAssertEqual(end.velocity, 0)
            }
        }
    }

    func testRetargetKeepsSpeedAndPositionRegardlessOfDisplayRate() {
        let original = AtlasMotion(from: 0, to: 0.35, at: 0, duration: 0.16)
        let now = original.sample(at: 0.075)
        let second = AtlasMotion(from: now.value, to: 0.7, at: 0.075, duration: 0.16, velocity: now.velocity)
        XCTAssertEqual(second.sample(at: 0.075).value, now.value)
        XCTAssertEqual(second.sample(at: 0.075).velocity, now.velocity, accuracy: 1e-9)
        for hz in [24, 60, 90, 120, 144] {
            var last = 0.0
            for i in 0..<hz {
                let t = Double(i) / Double(hz)
                let motion = t < 0.075 ? original : second
                let value = motion.sample(at: t).value
                XCTAssertGreaterThanOrEqual(value, last)
                last = value
            }
            XCTAssertEqual(last, 0.7)
        }
        let reduced = AtlasMotion(from: 0, to: 5.5, at: 0, duration: 0)
        XCTAssertEqual(reduced.sample(at: 0).value, 5.5)
        XCTAssertTrue(reduced.sample(at: 0).finished)
    }

    func testGripDoesNotChangeDuringExpansionOrAcquireACardInAGap() {
        let first = CGPoint(x: 18.6, y: 220)
        var grip = AtlasGrip()
        XCTAssertNil(grip.update(at: first, began: true, candidate: nil).id)
        for i in 1...60 {
            let p = CGPoint(x: Double(i), y: 180)
            let result = grip.update(at: p, began: false, candidate: "moved-under-pointer")
            XCTAssertNil(result.id)
            XCTAssertEqual(result.point, first)
        }
        var queried = 0
        func hit() -> String { queried += 1; return "file-\(queried)" }
        for i in 0..<120 {
            let result = grip.update(at: first, began: i == 0, candidate: hit())
            XCTAssertEqual(result.id, "file-1")
        }
        XCTAssertEqual(queried, 1)
        grip.end()
        XCTAssertEqual(grip.update(at: .zero, began: false, candidate: hit()).id, "file-2")
    }
}
