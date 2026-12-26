import Foundation
import XCTest

@testable import StudyCanvas

/// Exercise operation boundaries in combination. The deterministic generator
/// makes a failure reproducible without writing the user's board to a log.
final class CanvasSequenceTests: XCTestCase {
    func testMixedEditsSurviveUndoRedoSerializationAndReindexing() throws {
        var random = SequenceGenerator()
        let items = makeItems(48)
        var layout = CanvasLayout()
        layout.include(items)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for step in 0..<450 {
            let before = layout
            let nodes = layout.nodes
            let selected = Set(
                nodes.enumerated().compactMap { index, node in
                    (index + step).isMultiple(of: 7) ? node.id : nil
                })
            switch random.next(10) {
            case 0:
                layout.move(selected, by: CGSize(width: random.next(600) - 300, height: random.next(480) - 240))
            case 1:
                let choices = CanvasArrangement.allCases
                layout.arrange(choices[random.next(choices.count)], ids: selected)
            case 2:
                layout.scaleObjects(selected, factor: random.next(2) == 0 ? 1.15 : 0.85)
            case 3:
                let point = CGPoint(x: random.next(3_500), y: random.next(2_500))
                layout.addNote("演算 \(step)", centeredAt: point)
            case 4:
                layout.remove(selected)
            case 5:
                layout.place(
                    items[random.next(items.count)], centeredAt: CGPoint(x: random.next(800), y: random.next(500)))
            case 6:
                if let first = layout.nodes.first(where: { $0.privateText != nil }) {
                    layout.editNote(first.id, text: "第 \(step) 步 · $i^2=-1$")
                }
            case 7:
                layout.include(Array(items.reversed()))
            case 8:
                layout.viewport.zoom(
                    factor: random.next(2) == 0 ? 1.3 : 0.8,
                    at: CGPoint(x: random.next(800), y: random.next(500)))
            default:
                layout.viewport.pan(by: CGSize(width: random.next(500) - 250, height: random.next(500) - 250))
            }
            var restored = CanvasLayout.Undo(target: before, current: layout).applied(to: layout)
            // Camera changes are not part of object undo.
            restored.viewport = before.viewport
            XCTAssertEqual(restored, before, "撤销序列位置 \(step)")
            var redone = CanvasLayout.Undo(target: layout, current: before).applied(to: restored)
            redone.viewport = layout.viewport
            XCTAssertEqual(redone, layout, "重做序列位置 \(step)")
            guard step.isMultiple(of: 9) else { continue }
            let reopened = try decoder.decode(CanvasLayout.self, from: encoder.encode(layout))
            XCTAssertEqual(reopened, layout)
            let index = CanvasIndex(reopened.nodes)
            let viewport = layout.viewport.world(CGRect(x: 0, y: 0, width: 920, height: 640))
            let exhaustive = reopened.nodes.indices.filter { reopened.nodes[$0].frame.intersects(viewport) }
            XCTAssertEqual(index.query(viewport), exhaustive, "视口序列位置 \(step)")
        }
    }

    private struct SequenceGenerator {
        private var value: UInt64 = 20261226

        mutating func next(_ upper: Int) -> Int {
            value = value &* 6364136223846793005 &+ 1
            return Int((value >> 32) % UInt64(upper))
        }
    }
}
