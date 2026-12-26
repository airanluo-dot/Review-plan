import Foundation
import StudyCore
import XCTest

@testable import StudyAtlas

/// The small deterministic subset runs on every build. To repeat the
/// complete sweep use REVIEW_PLAN_ATLAS_STRESS=1 with the Release tests.
final class AtlasScaleTests: XCTestCase {
    private let full = ProcessInfo.processInfo.environment["REVIEW_PLAN_ATLAS_STRESS"] == "1"
    private let origin = Date(timeIntervalSinceReferenceDate: 700_000_000)

    func testLabelAndConnectionClearance() {
        var seed: UInt64 = 325
        func next(_ range: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % range
        }
        var frames = 0, cards = 0, segments = 0
        let sizes = full ? [10, 37, 77, 80, 121, 300, 550, 1200, 2550, 10_000] : [10, 77, 80, 121, 300]
        let distributions = full ? Array(0..<12) : [0, 2, 7, 10]
        let levels = full ? Array(0..<40) : [0, 2, 5, 8, 11, 15, 22, 30]
        for n in sizes {
            for distribution in distributions {
                var offset = 0.0
                let events = (0..<n).map { i -> Chronology.Event in
                    switch distribution {
                    case 0: offset += 1
                    case 1...6: offset = Double(i / (3 * distribution + 1))
                    case 7, 8: offset += next(5) == 1 ? Double(next(6) + 1) : 0
                    default: offset += next(30) == 1 ? 400 : Double(next(5))
                    }
                    return .init(id: String(i), date: origin.addingTimeInterval(offset))
                }
                let series = Chronology(events: events)
                for i in levels {
                    let frame = series.layout(
                        height: CGFloat(370 + next(65)), expansion: Double(i) * 0.33,
                        reversed: i.isMultiple(of: 2), anchor: events[n / 2].date)
                    if let violation = conflict(in: frame) {
                        return XCTFail("count \(n), distribution \(distribution), tick \(i): \(violation)")
                    }
                    frames += 1
                    cards += frame.placements.count
                    segments += frame.segments.count
                }
            }
        }
        XCTAssertEqual(frames, sizes.count * distributions.count * levels.count)
        print("ATLAS_SWEEP layouts=\(frames) cards=\(cards) segments=\(segments)")
    }

    /// Intersect the complete envelope of each monotone cubic with every
    /// vertically relevant card. The path can touch its own terminal.
    private func conflict(in frame: Chronology.Layout) -> String? {
        let ordered = frame.placements.sorted { $0.center.y < $1.center.y }
        let width = Chronology.cardSize.width
        let height = Chronology.cardSize.height
        for i in ordered.indices {
            let a = ordered[i]
            for j in (i + 1)..<ordered.count {
                let b = ordered[j]
                if b.center.y - a.center.y >= height { break }
                if abs(b.center.x - a.center.x) < width { return "card \(a.id) overlaps card \(b.id)" }
            }
        }
        for edge in frame.segments {
            let left = min(edge.from.x, edge.to.x), right = max(edge.from.x, edge.to.x)
            if max(-left, right) <= Chronology.firstColumn - width / 2 { continue }
            let top = min(edge.from.y, edge.to.y), bottom = max(edge.from.y, edge.to.y)
            var lower = 0, upper = ordered.count
            while lower < upper {
                let mid = lower + (upper - lower) / 2
                if ordered[mid].center.y + height / 2 <= top { lower = mid + 1 } else { upper = mid }
            }
            var j = lower
            while j < ordered.count && ordered[j].center.y - height / 2 < bottom {
                let item = ordered[j]
                if right > item.center.x - width / 2 && left < item.center.x + width / 2 && item.id != edge.id {
                    return "connection \(edge.id) crosses card \(item.id)"
                }
                j += 1
            }
        }
        return nil
    }

    func testStretchMaintainsContentAcrossWindowSizes() {
        let sizes = full ? [20, 79, 120, 250, 1000, 1600, 10_000, ContentPath.maxFiles] : [79, 250]
        let windows =
            full
            ? [
                CGSize(width: 590, height: 332), CGSize(width: 760, height: 440),
                CGSize(width: 940, height: 550), CGSize(width: 1024, height: 528),
                CGSize(width: 1536, height: 812),
            ] : [CGSize(width: 590, height: 332)]
        var frames = 0
        for n in sizes {
            for group in [1, 5, 16] {
                let events = (0..<n).map { i in
                    Chronology.Event(id: String(i), date: origin.addingTimeInterval(Double(i / group) * 86400))
                }
                let series = Chronology(events: events)
                for size in windows {
                    var view = TimeViewport()
                    let rect = CGRect(origin: .zero, size: size)
                    _ = view.fit(series, size: size)
                    let resolved = log2(max(1, Double(n - 1) * 32 / TimeViewport.axisHeight(for: size)))
                    let minimum = max(0, resolved - 6)
                    for tick in 0...Int((resolved + 2.8 - minimum) / 0.10) {
                        let expansion = minimum + Double(tick) * 0.10
                        view.stretch(to: expansion, near: events[n / 2].date, size: size, in: series)
                        let frame = view.resolve(in: series, size: size)
                        let lens = AtlasTransform(view.camera, size: size)
                        let visible = frame.placements.contains { rect.contains(lens.project($0.center)) }
                        guard visible else {
                            return XCTFail("Empty at \(size), \(n) files, cluster \(group), scale \(expansion)")
                        }
                        frames += 1
                    }
                }
            }
        }
        print("ATLAS_WINDOWS scenarios=\(sizes.count*windows.count*3) frames=\(frames)")
    }
}
