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

    func testSeparatedExampleHasNoUnnecessarySecondColumn() throws {
        let day = 86400.0
        let model = timeline([0, 0, 360, day * 2, day * 2, day * 3, day * 4])
        for reverse in [false, true] {
            let layout = model.layout(height: 338, expansion: 0, reversed: reverse, anchor: origin)
            let example = try XCTUnwrap(layout.placement(for: "item-5"))
            XCTAssertEqual(example.center, CGPoint(x: Chronology.firstColumn, y: example.axisY))
            XCTAssertEqual(example.segmentRange.count, 1)
            XCTAssertNil(collision(in: layout))
        }
    }

    func testFocusedClusterUnaffectedByRemoteSpacingAtDeepExpansion() throws {
        for prefix in [1, 2, 7, 19] {
            let offsets =
                Array(repeating: -3e10, count: prefix)
                + Array(repeating: 0.0, count: 17) + Array(repeating: 3e10, count: 4)
            let model = timeline(offsets)
            let ordinary = model.layout(height: 480, expansion: 12, reversed: false, anchor: origin)
            for exponent in [48.0, 116.7, 320, 600] {
                let remote = model.layout(height: 480, expansion: exponent, reversed: false, anchor: origin)
                for i in prefix..<(prefix + 17) {
                    let here = remote.placements[i]
                    let expected = ordinary.placements[i]
                    XCTAssertEqual(here.axisY, 0)
                    XCTAssertEqual(here.center, expected.center)
                    XCTAssertEqual(here.parent, expected.parent)
                    XCTAssertLessThan(abs(here.center.y), 600)
                }
                XCTAssertNil(collision(in: remote))
            }
        }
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

    func testLongRunsDoNotCompoundSmallChangesAtEachRow() {
        let count = 1000
        let model = timeline((0..<count).map { Double($0) })
        func layout(spacing: Double) -> Chronology.Layout {
            // Successive dates alternate sides. The distance on a given side spans two events.
            let scale = spacing * Double(count - 1) / (2 * 450)
            return model.layout(height: 450, expansion: log2(scale), reversed: false, anchor: origin)
        }
        let reach = layout(spacing: 24).bounds.width / 2
        for spacing in [64.1, 66.3, 68.4, 72.7, 74.9, 80.1, 85.5, 95.1] {
            let before = layout(spacing: spacing), after = layout(spacing: spacing + 0.1)
            let maximumShift =
                zip(before.placements, after.placements)
                .map { abs($0.center.x - $1.center.x) }.max() ?? 0
            XCTAssertLessThan(maximumShift, reach / 100)
        }
    }

    func testBranchesCanBeTracedPastNearerColumns() {
        // A monotone cubic with both controls in the endpoint box is contained by that box.
        // Check the whole box, including the vertical collector, rather than sampling pixels.
        let datasets = [
            Array(repeating: 0.0, count: 49),
            (0..<76).map { Double($0) },
            [0.0, 0, 0, 12, 15, 18, 20, 20, 21, 22, 23, 24, 25, 25, 26, 26, 27, 29, 78, 100],
        ]
        for dates in datasets {
            let model = timeline(dates)
            for step in 0...32 {
                let layout = model.layout(
                    height: 448, expansion: Double(step) / 8, reversed: step.isMultiple(of: 2), anchor: origin)
                XCTAssertEqual(layout.segments.filter(\.isTerminal).count, dates.count)
                for segment in layout.segments {
                    let minX = min(segment.from.x, segment.to.x), maxX = max(segment.from.x, segment.to.x)
                    let minY = min(segment.from.y, segment.to.y), maxY = max(segment.from.y, segment.to.y)
                    XCTAssertGreaterThanOrEqual(minY, layout.bounds.minY - 1e-7)
                    XCTAssertLessThanOrEqual(maxY, layout.bounds.maxY + 1e-7)
                    for card in layout.placements where card.id != segment.id {
                        let frame = card.frame
                        if maxX > frame.minX && minX < frame.maxX && maxY > frame.minY && minY < frame.maxY {
                            return XCTFail("Branch \(segment.id) crosses \(card.id) at step \(step)")
                        }
                    }
                }
            }
        }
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
            for i in 1..<count { times.append(times[i - 1] + gaps[sample() % gaps.count]) }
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

    func testIndexMatchesUnculledCardsPinsAndBranchGeometry() {
        let model = timeline((0..<463).map { Double($0 / 11) })
        for exponent in [0.0, 1.6, 3.25, 8] {
            for reversed in [false, true] {
                let layout = model.layout(
                    height: 392, expansion: exponent, reversed: reversed, anchor: origin.addingTimeInterval(15))
                let regions = [
                    CGRect(x: -440, y: -250, width: 940, height: 480),
                    CGRect(x: 216, y: -830, width: 576, height: 1100),
                    CGRect(x: -890, y: -500, width: 145, height: 315),
                    CGRect(x: -71, y: -13, width: 1, height: 50),
                    CGRect(x: 0, y: 0, width: 0, height: 0),
                ]
                for rect in regions {
                    let visible = layout.visible(in: rect, selected: "item-168")
                    let cards = layout.placements.indices.filter {
                        let frame = layout.placements[$0].frame
                        return frame.minX <= rect.maxX && frame.maxX >= rect.minX
                            && frame.minY <= rect.maxY && frame.maxY >= rect.minY
                    }
                    XCTAssertEqual(visible.placements, cards)
                    let pins = layout.placements.indices.filter {
                        let y = layout.placements[$0].axisY
                        return rect.minX <= 0 && rect.maxX >= 0 && y >= rect.minY && y <= rect.maxY
                    }
                    XCTAssertEqual(visible.pins, pins)
                    let expected = layout.segments.filter {
                        let a = $0.from, b = $0.to
                        let x = $0.isTerminal ? b.x + (b.x < 0 ? -88 : 88) : b.x
                        return max(a.x, x) >= rect.minX && min(a.x, x) <= rect.maxX
                            && max(a.y, b.y) >= rect.minY && min(a.y, b.y) <= rect.maxY
                    }
                    let actual = visible.segments.map { layout.segments[$0] }
                    XCTAssertEqual(Set(actual.map(Geometry.init)), Set(expected.map(Geometry.init)))
                }
            }
        }
    }

    func testVisibilityRetainsSelectedSharedPathAndDegenerateViewports() throws {
        let model = timeline(Array(repeating: 0.0, count: 514))
        let layout = model.layout(height: 480, expansion: 600, reversed: false, anchor: origin)
        let selected = try XCTUnwrap(layout.placement(for: "item-500"))
        let all = layout.visible(
            in: layout.bounds.insetBy(dx: -1, dy: -1), minimumDistance: 4, selected: selected.id)
        XCTAssertEqual(all.placements.count, 514)
        XCTAssertEqual(all.pins, [500])
        XCTAssertLessThan(all.segments.count, layout.segments.count)
        XCTAssertTrue(Set(selected.segmentRange).isSubset(of: all.segments))
        let pixel = CGRect(origin: selected.center, size: CGSize(width: 1e-120, height: 1e-120))
        let tiny = layout.visible(in: pixel, selected: selected.id)
        XCTAssertEqual(tiny.placements, [500])
        XCTAssertTrue(tiny.segments.contains(try XCTUnwrap(selected.segmentRange.last)))
        XCTAssertTrue(tiny.pins.isEmpty)
        let huge = timeline([0, 1, 2, 2]).layout(height: 480, expansion: 600, reversed: true, anchor: origin)
        let y = huge.axis.y(for: origin.addingTimeInterval(2))
        let far = CGRect(x: 0, y: y, width: 1e-120, height: 1e-120)
        let atInstant = huge.visible(in: far, minimumDistance: 1e-120, selected: "item-3")
        XCTAssertEqual(atInstant.pins.map { huge.placements[$0].id }, ["item-3"])
        for rect: CGRect in [.null, .infinite, .init(x: CGFloat.nan, y: 2, width: 3, height: 4)] {
            let invalid = layout.visible(in: rect)
            XCTAssertTrue(invalid.placements.isEmpty && invalid.segments.isEmpty && invalid.pins.isEmpty)
        }
    }

    private struct Geometry: Hashable {
        let x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat
        let terminal: Bool

        init(_ segment: Chronology.Segment) {
            x1 = segment.from.x
            y1 = segment.from.y
            x2 = segment.to.x
            y2 = segment.to.y
            terminal = segment.isTerminal
        }
    }

    func testCompressedBranchesMergeOnlyWhenBothEndpointsAgree() throws {
        let model = timeline((0..<176).map { Double($0) })
        let layout = model.layout(height: 15, expansion: 0, reversed: false, anchor: origin)
        let selected = try XCTUnwrap(layout.placement(for: "item-143"))
        let full = layout.bounds.insetBy(dx: -5, dy: -5)
        for scale: CGFloat in [exp2(-400.0), 0.03, 1, 1.25, 4, exp2(400.0)] {
            let view = layout.visible(in: full, minimumDistance: 4 / scale, selected: selected.id)
            XCTAssertTrue(Set(selected.segmentRange).isSubset(of: view.segments))
            XCTAssertEqual(view.placements, Array(layout.placements.indices))
            XCTAssertTrue(view.pins.contains(143))
            let shown = view.segments.map { layout.segments[$0] }
            for line in layout.segments {
                let covered = shown.contains { candidate in
                    if line.isTerminal { return line == candidate }
                    return !candidate.isTerminal
                        && abs(candidate.from.x - line.from.x) * scale < 1
                        && abs(candidate.from.y - line.from.y) * scale < 1
                        && abs(candidate.to.x - line.to.x) * scale < 1
                        && abs(candidate.to.y - line.to.y) * scale < 1
                }
                if !covered { return XCTFail("Missing path for \(line.id) at scale \(scale)") }
            }
        }
    }

    func testDenseAndSparseLayoutTiming() {
        #if DEBUG
        let counts = [10_000], runs = 5
        #else
        let counts = [10_000, 50_000], runs = 21
        #endif
        let region = CGRect(x: -550, y: -350, width: 1100, height: 700)
        let clock = ContinuousClock()
        func elapsed(_ start: ContinuousClock.Instant) -> Double {
            let delta = start.duration(to: clock.now).components
            return Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1.0e15
        }
        for count in counts {
            let chosen = "item-\(count/2 + 2)"
            for simultaneous in [true, false] {
                let model = timeline((0..<count).map { simultaneous ? 0 : Double($0 - count / 2) })
                var latencies = [Double](), queries = [Double]()
                for i in -2..<runs {
                    let start = clock.now
                    let output = model.layout(
                        height: 510, expansion: Double(i + 2) * 0.014, reversed: i.isMultiple(of: 2),
                        anchor: origin)
                    let duration = elapsed(start)
                    let query = clock.now
                    let visible = output.visible(in: region, minimumDistance: 4, selected: chosen)
                    let queryTime = elapsed(query)
                    if i >= 0 {
                        latencies.append(duration)
                        queries.append(queryTime)
                    }
                    XCTAssertEqual(output.placements.count, count)
                    XCTAssertEqual(output.placement(for: chosen)?.id, chosen)
                    XCTAssertTrue(visible.pins.contains { output.placements[$0].id == chosen })
                    XCTAssertTrue(visible.segments.contains { output.segments[$0].id == chosen })
                    XCTAssertLessThan(visible.segments.count, count)
                    XCTAssertFalse(visible.placements.isEmpty)
                    if i == 0 { XCTAssertEqual(Set(output.placements.map(\.id)).count, count) }
                }
                latencies.sort()
                queries.sort()
                let p95 = Int(ceil(Double(runs) * 0.95)) - 1
                let kind = simultaneous ? "coincident" : "dense"
                print(
                    String(
                        format:
                            "TIMELINE %@ items=%d median_ms=%.3f p95_ms=%.3f query_median_ms=%.3f query_p95_ms=%.3f",
                        kind, count,
                        latencies[runs / 2], latencies[p95], queries[runs / 2], queries[p95]))
            }
        }
    }

    func testCoincidentLayoutReuseRequiresSameModelDirectionAndProjectedInstant() throws {
        let model = timeline(Array(repeating: 0, count: 1600))
        let original = model.layout(height: 450, expansion: 1, reversed: false, anchor: origin)
        let changed = model.layout(height: 500, expansion: 4.75, reversed: false, anchor: origin, reusing: original)
        XCTAssertNotEqual(changed.axis.length, original.axis.length)
        XCTAssertEqual(changed.placements, original.placements)
        XCTAssertEqual(changed.segments, original.segments)
        original.placements.withUnsafeBufferPointer { a in
            changed.placements.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress) }
        }
        let other = Chronology(events: [.init(id: "other", date: origin)])
        let replacement = other.layout(
            height: 500, expansion: 4.75, reversed: false, anchor: origin, reusing: original)
        XCTAssertEqual(replacement.placements.map(\.id), ["other"])
        let shifted = model.layout(
            height: 500, expansion: 4.75, reversed: false,
            anchor: origin.addingTimeInterval(123), reusing: changed)
        XCTAssertNotEqual(shifted.placements[0].axisY, changed.placements[0].axisY)
        let mirror = model.layout(height: 500, expansion: 4.75, reversed: true, anchor: origin, reusing: changed)
        XCTAssertEqual(mirror.placements[0].center.y, -changed.placements[0].center.y)
        let selected = try XCTUnwrap(mirror.placement(for: "item-89"))
        let visible = mirror.visible(in: selected.frame, selected: selected.id, includeBranches: false)
        XCTAssertTrue(visible.segments.isEmpty)
        XCTAssertTrue(visible.placements.contains(89))
    }

    func testPinClearanceIsMeasuredBeforeCullingAndSkipsTiedDates() {
        let series = timeline([3, 6, 6, 8, 8, 8, 19, 28])
        let forward = series.layout(height: 200, expansion: 0, reversed: false, anchor: origin)
        let reverse = series.layout(height: 300, expansion: 2, reversed: true, anchor: origin)
        XCTAssertEqual(forward.pinIntervals, [.infinity, 3, 3, 2, 2, 2, 11, 9])
        XCTAssertEqual(reverse.pinIntervals, [3, 2, 2, 11, 11, 11, 9, .infinity])
        XCTAssertEqual(
            zip(forward.pinIntervals, reverse.pinIntervals).map { min($0, $1) }, [3, 2, 2, 2, 2, 2, 9, 9])
        for point in reverse.placements {
            XCTAssertEqual(point.id, series.events[point.sourceIndex].id)
        }
    }

    func testDenseRunKeepsOnePinAndOpensMoreWithoutIntersecting() {
        let series = timeline([0, 0, 0.1, 0.2, 1, 1, 1.1, 1.2, 3.0])
        for reverse in [false, true] {
            for step in 0...60 {
                let scale = 0.1 + CGFloat(step) * 0.05
                let map = series.layout(height: 300, expansion: 0, reversed: reverse, anchor: origin)
                let coverage = map.bounds.insetBy(dx: -50, dy: -50)
                for selection in [nil, "item-2", "item-4"] {
                    let selected = selection.flatMap { map.positions[$0] }
                    let anchors = map.visible(in: coverage, minimumDistance: 4 / scale, selected: selection).pins
                    var edge = -CGFloat.infinity
                    var count = 0
                    for i in anchors {
                        let radius = map.radius(for: i, scale: scale, selected: selected)
                        if radius <= 0 { continue }
                        let y = map.placements[i].axisY * scale
                        XCTAssertGreaterThanOrEqual(y - radius, edge)
                        edge = y + radius
                        count += 1
                    }
                    XCTAssertGreaterThan(count, 0)
                    if let selected { XCTAssertTrue(anchors.contains(selected)) }
                }
            }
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
