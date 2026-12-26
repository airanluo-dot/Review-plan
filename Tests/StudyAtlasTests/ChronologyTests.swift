import Foundation
import XCTest

@testable import StudyAtlas

final class ChronologyTests: XCTestCase {
    private let origin = Date(timeIntervalSinceReferenceDate: 812_345_678)

    private func timeline(_ dates: [Double]) -> Chronology {
        Chronology(
            events: dates.enumerated().map {
                Chronology.Event(id: "item-\($0.offset)", date: origin.addingTimeInterval($0.element))
            })
    }

    func testEmptySingleAndDuplicatedIdentities() throws {
        let empty = timeline([])
        let layout = empty.layout(height: 300, expansion: 0, reversed: false, anchor: origin)
        XCTAssertTrue(layout.placements.isEmpty)
        XCTAssertTrue(layout.segments.isEmpty)
        XCTAssertEqual(layout.bounds, .zero)
        XCTAssertTrue(layout.axis.y(for: origin).isFinite)
        let single = timeline([0]).layout(height: 300, expansion: 42.1, reversed: true, anchor: origin)
        XCTAssertEqual(single.placements.count, 1)
        XCTAssertEqual(single.placements.first?.axisY, 0)
        XCTAssertEqual(single.placement(for: "item-0")?.center, CGPoint(x: -155, y: 0))
        XCTAssertEqual(single.axis.date(at: 0), origin)

        let duplicate = Chronology.Event(id: "conflict", date: origin)
        let uncertain = Chronology(events: [duplicate, duplicate]).layout(
            height: 100, expansion: 2, reversed: false, anchor: origin)
        XCTAssertNil(uncertain.placement(for: "conflict"))
        XCTAssertEqual(uncertain.placements.count, 2)
    }

    func testReversalMirrorsTimeButKeepsSidesAndStableTies() throws {
        let model = timeline([6, 4, -2, 1, 1, 0, 1, 8, 8])
        let ascending = model.layout(height: 330, expansion: 0.23, reversed: false, anchor: origin)
        let descending = model.layout(height: 330, expansion: 0.23, reversed: true, anchor: origin)
        XCTAssertEqual(ascending.placements.map(\.id), model.events.map(\.id))
        XCTAssertEqual(descending.placements.map(\.id), model.events.sorted { $0.date > $1.date }.map(\.id))
        XCTAssertEqual(
            model.events.filter { $0.date == origin.addingTimeInterval(1) }.map(\.id),
            ["item-3", "item-4", "item-6"])
        for up in ascending.placements {
            let down = try XCTUnwrap(descending.placement(for: up.id))
            XCTAssertEqual(up.axisY, -down.axisY)
            XCTAssertEqual(up.center.x, down.center.x)
            XCTAssertEqual(up.center.y, -down.center.y)
            XCTAssertEqual(up.date, descending.axis.date(at: down.axisY))
        }
    }

    func testSameInstantBranchesOnBothSidesWithoutInventingTime() throws {
        let model = timeline(Array(repeating: 0, count: 25))
        let compact = model.layout(height: 360, expansion: 0, reversed: false, anchor: origin)
        let extended = model.layout(height: 800, expansion: 123.456, reversed: false, anchor: origin)
        XCTAssertEqual(compact.placements, extended.placements)
        XCTAssertEqual(compact.segments, extended.segments)
        XCTAssertTrue(compact.placements.allSatisfy { $0.axisY == 0 })
        XCTAssertTrue(compact.placements.contains { $0.center.x < -Chronology.firstColumn })
        XCTAssertTrue(compact.placements.contains { $0.center.x > Chronology.firstColumn })
        XCTAssertGreaterThan(Set(compact.placements.map(\.center.y)).count, 2)
        XCTAssertNil(collision(in: compact))
        XCTAssertEqual(compact.placements.count, 25)
        let links = Dictionary(grouping: compact.segments, by: \.id)
        for placement in compact.placements {
            let path = try XCTUnwrap(links[placement.id])
            XCTAssertEqual(path.filter(\.isTerminal).count, 1)
            XCTAssertEqual(path.last?.isTerminal, true)
            XCTAssertEqual(path.first?.from, CGPoint(x: 0, y: placement.axisY))
            XCTAssertEqual(path.last?.from, placement.parent)
            let edge = try XCTUnwrap(path.last?.to)
            XCTAssertEqual(edge.y, placement.center.y)
            XCTAssertEqual(abs(placement.center.x - edge.x), Chronology.cardSize.width / 2)
            XCTAssertTrue(compact.bounds.contains(placement.frame))
            XCTAssertTrue(zip(path, path.dropFirst()).allSatisfy { $0.to == $1.from })
        }
    }

    func testSparseLabelsReturnToAxisAfterEvenFractionalStretch() {
        let model = timeline([0, 0.01, 0.02, 0.03, 0.04, 0.05, 0.06, 0.07, 3, 5])
        let small = model.layout(height: 250, expansion: 0, reversed: false, anchor: origin)
        let tall = model.layout(height: 250, expansion: 10.25, reversed: false, anchor: origin)
        XCTAssertGreaterThan(small.bounds.width, tall.bounds.width)
        XCTAssertTrue(small.placements.contains { abs($0.center.y - $0.axisY) >= 20 })
        XCTAssertTrue(tall.placements.allSatisfy { $0.center.y == $0.axisY })
        XCTAssertTrue(tall.placements.allSatisfy { abs($0.center.x) == Chronology.firstColumn })
        XCTAssertEqual(tall.axis.length / small.axis.length, exp2(10.25), accuracy: 1e-8)
        XCTAssertEqual(small.axis.length, 250)
        let spacious = model.layout(height: 40_000, expansion: 0, reversed: false, anchor: origin)
        XCTAssertTrue(spacious.placements.allSatisfy { $0.center.y == $0.axisY })
        XCTAssertTrue(spacious.placements.allSatisfy { abs($0.center.x) == Chronology.firstColumn })
    }

    func testNoDiscreteStepsDuringStretchAndResize() {
        let model = timeline([0, 1, 2, 4, 6, 8, 10, 13, 13, 15, 18, 19, 20])
        let step = 1e-7
        var inTransition = false
        for i in 0...320 {
            let expansion = Double(i) / 80
            let before = model.layout(height: 300, expansion: expansion, reversed: false, anchor: origin)
            let after = model.layout(
                height: 300.0000001, expansion: expansion + step, reversed: false, anchor: origin)
            for (a, b) in zip(before.placements, after.placements) {
                XCTAssertLessThan(abs(a.center.x - b.center.x), 0.002)
                XCTAssertLessThan(abs(a.center.y - b.center.y), 0.002)
                if abs(a.center.x) > 156 && abs(a.center.x) < 356 { inTransition = true }
            }
            XCTAssertNil(collision(in: before))
            XCTAssertNil(collision(in: after))
        }
        XCTAssertTrue(inTransition, "At least one event must travel through subcolumn positions")
    }

    func testCenturiesAndMicrosecondsAtDeepZoomStayFinite() {
        let instant = origin.timeIntervalSinceReferenceDate
        let t = [
            Date.distantFuture, origin, .distantPast, .init(timeIntervalSinceReferenceDate: instant.nextUp),
            .distantPast, origin.addingTimeInterval(0.000001), .distantFuture, .distantPast, .distantPast,
        ]
        let model = Chronology(
            events: t.enumerated().map { Chronology.Event(id: String($0.offset), date: $0.element) })
        for exponent in [0.0, 1.5, 20, 52, 70, 128, 256, 400, 566.5, 600] {
            let result = model.layout(height: 595, expansion: exponent, reversed: false, anchor: origin)
            XCTAssertTrue(result.bounds.width.isFinite && result.bounds.height.isFinite)
            XCTAssertEqual(result.placements.count, t.count)
            XCTAssertTrue(result.segments.allSatisfy { $0.from.y.isFinite && $0.to.y.isFinite })
            XCTAssertNil(collision(in: result))
            XCTAssertGreaterThan(result.axis.y(for: t[3]), 0)
            XCTAssertEqual(result.axis.date(at: result.axis.y(for: t[3])), t[3])
            XCTAssertEqual(result.axis.date(at: result.axis.y(for: t[5])), t[5])
            for item in result.placements {
                XCTAssertEqual(result.placement(for: item.id), item)
                XCTAssertTrue((item.center.y * CGFloat(exp2(400.0))).isFinite)
            }
        }
    }

    func testCollisionInvariantsWithSkewedDates() {
        var seed: UInt64 = 2001
        func sample() -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 45)
        }
        let gaps = [0.0, 0, 0, 0, 0.000001, 0.7, 1, 1, 2, 5, 30, 600, 86400]
        for count in [1, 2, 5, 7, 8, 11, 20, 37, 52, 79, 130, 233] {
            var times: [Double] = [0]
            for _ in 1..<count { times.append(times.last! + gaps[sample() % gaps.count]) }
            let model = timeline(times)
            for i in 0...108 {
                let exponent = Double(i) / 3.0
                let result = model.layout(
                    height: CGFloat(120 + sample() % 600), expansion: exponent,
                    reversed: sample().isMultiple(of: 2), anchor: origin)
                XCTAssertEqual(result.placements.count, count)
                if let problem = collision(in: result) {
                    return XCTFail("overlap: \(problem); count=\(count) exponent=\(exponent)")
                }
            }
        }
    }

    func testDenseAndSparseLayoutTiming() {
        let count = 10_000
        let dense = timeline(Array(repeating: 0, count: count))
        let mixed = timeline((0..<count).map { $0.isMultiple(of: 7) ? 0 : Double($0 / 3) })
        let clock = ContinuousClock()
        for (kind, model) in [("coincident", dense), ("spread", mixed)] {
            var latencies = [Double]()
            for i in 0..<15 {
                let start = clock.now
                let output = model.layout(
                    height: 510, expansion: Double(i) / 1.5, reversed: i.isMultiple(of: 2),
                    anchor: origin)
                let delta = start.duration(to: clock.now).components
                latencies.append(Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1.0e15)
                XCTAssertEqual(output.placements.count, count)
                XCTAssertEqual(output.placement(for: "item-3333")?.id, "item-3333")
                if i == 0 {
                    let unique = Set(
                        output.placements.map {
                            "\(Int($0.center.x.rounded())):\(Int($0.center.y.rounded()))"
                        })
                    XCTAssertEqual(unique.count, count)
                }
            }
            latencies.sort()
            print(
                String(
                    format: "TIMELINE %@ items=%d median_ms=%.3f p95_ms=%.3f", kind, count, latencies[7],
                    latencies[14]))
        }
    }

    private func collision(in layout: Chronology.Layout) -> String? {
        let boxes = layout.placements
        for i in boxes.indices {
            let box = boxes[i]
            for other in boxes[..<i] where abs(other.center.y - box.center.y) < Chronology.cardSize.height {
                if abs(box.center.x - other.center.x) < Chronology.cardSize.width {
                    return "\(box.id) \(box.center) and \(other.id) \(other.center)"
                }
            }
        }
        return nil
    }
}
