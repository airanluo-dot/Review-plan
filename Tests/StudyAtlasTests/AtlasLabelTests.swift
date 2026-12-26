import Foundation
import XCTest

@testable import StudyAtlas

final class AtlasLabelTests: XCTestCase {
    // Compare all edges, including a margin. On Linux comparing a
    // reconstructed intersection for exact equality loses fractional ULPs.
    private func enclosed(_ inner: CGRect, in outer: CGRect) -> Bool {
        inner.minX - outer.minX >= 1 && inner.minY - outer.minY >= 1 && outer.maxX - inner.maxX >= 1
            && outer.maxY - inner.maxY >= 1
    }

    func testEventIconTitleAndStampStayInsideOneNonOverlappingCard() {
        let center = CGPoint(x: 257.25, y: 361.75)
        for step in 420...1400 {
            let scale = CGFloat(step) / 1000
            let labels = AtlasLabels(scale: scale)
            let item = labels.event(at: center)
            XCTAssertTrue(enclosed(item.icon, in: item.card))
            XCTAssertTrue(enclosed(item.iconBackground, in: item.card))
            if labels.titleOpacity > 0 {
                XCTAssertTrue(enclosed(item.title, in: item.card))
                XCTAssertGreaterThan(item.title.minX - item.iconBackground.maxX, 3)
            }
            if labels.stampOpacity > 0 {
                XCTAssertTrue(enclosed(item.stamp, in: item.card))
                XCTAssertGreaterThan(item.stamp.minY - item.title.maxY, 2)
            }
            XCTAssertLessThanOrEqual(item.card.width, Chronology.cardSize.width * scale + 0.000001)
            XCTAssertLessThanOrEqual(item.card.height, Chronology.cardSize.height * scale + 0.000001)
        }
    }

    func testContinuousTimelinePortAndCompactChineseTitleBudget() {
        let left = AtlasLabels(scale: 0.42 - 1e-6)
        let right = AtlasLabels(scale: 0.42 + 1e-6)
        XCTAssertEqual(left.timelineInset, right.timelineInset, accuracy: 1e-6)
        for s in [0.001, 0.05, 0.15, 0.4, 0.55, 0.7, 5, 10, 1000] {
            let labels = AtlasLabels(scale: s)
            XCTAssertLessThanOrEqual(labels.timelineInset, Chronology.cardSize.width * s / 2)
        }
        // A four-character Chinese folder at the 640 pt test window.
        for step in 630...1000 {
            let s = CGFloat(step) / 1000
            let labels = AtlasLabels(scale: s)
            let box = labels.card(at: .zero, dimensions: .init(width: 117, height: 34))
            let icon = labels.icon(in: box, timeline: false)
            let width = box.maxX - labels.treeArrow - icon.maxX - labels.treeGap
            XCTAssertGreaterThanOrEqual(width, 4 * max(10.75, 13.5 * s))
        }
    }

    func testCompactAndDetailedBoundsMeetWithoutAStep() {
        for dimensions in [CGSize(width: 84, height: 34), CGSize(width: 228, height: 40), Chronology.cardSize] {
            var last = CGRect(x: -11, y: -8.5, width: 22, height: 17)
            for step in 420...800 {
                let s = CGFloat(step) / 1000
                let labels = AtlasLabels(scale: s)
                let area = labels.card(at: .zero, dimensions: dimensions)
                let icon = labels.icon(in: area, timeline: false)
                XCTAssertTrue(enclosed(icon, in: area))
                XCTAssertLessThan(abs(area.width - last.width), 1.3)
                XCTAssertLessThan(abs(area.height - last.height), 0.3)
                XCTAssertEqual(area.midX, 0, accuracy: 1e-8)
                XCTAssertEqual(area.midY, 0, accuracy: 1e-8)
                last = area
            }
        }
    }
}
