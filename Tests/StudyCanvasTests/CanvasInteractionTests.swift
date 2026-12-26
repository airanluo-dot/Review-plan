import Foundation
import XCTest

@testable import StudyCanvas

final class CanvasInteractionTests: XCTestCase {
    func testZoomPreservesAnchorAndFitContainsAll() {
        var view = CanvasViewport()
        let cursor = CGPoint(x: 237, y: 491)
        view.pan(by: CGSize(width: -80, height: 73))
        let original = view.world(cursor)
        for factor in [CGFloat(1.8), 0.5, 2.7, 50, 0.001] {
            view.zoom(factor: factor, at: cursor)
            XCTAssertEqual(view.world(cursor).x, original.x, accuracy: 0.000_001)
            XCTAssertEqual(view.world(cursor).y, original.y, accuracy: 0.000_001)
        }
        let target = CGRect(x: -90_000_000, y: -15_000, width: 170_000_000, height: 100_000)
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 520)
        view.fit(target, in: viewport.size)
        XCTAssertTrue(viewport.contains(view.screen(target)))
        XCTAssertEqual(view.screen(target).midX, viewport.midX, accuracy: 0.001)
        let old = view
        view.pan(by: CGSize(width: CGFloat.nan, height: 0))
        view.zoom(factor: .infinity, at: .zero)
        view.zoom(factor: -1, at: .zero)
        XCTAssertEqual(view, old)
    }

    private func interaction(_ count: Int = 4) -> CanvasInteraction {
        var layout = CanvasLayout()
        layout.include(makeItems(count))
        var interaction = CanvasInteraction(layout: layout)
        interaction.size = CGSize(width: 960, height: 670)
        return interaction
    }

    func testMarqueeInReverseMoveGroupAndCancel() {
        var state = interaction()
        let ids = state.layout.nodes.map(\.id)
        state.begin(at: CGPoint(x: 750, y: 250), panning: false, extending: false)
        state.drag(to: .zero, snapping: true)
        XCTAssertEqual(state.selection, [ids[0], ids[1]])
        XCTAssertNil(state.finish())
        let initial = state.layout
        state.begin(at: CGPoint(x: 70, y: 80), panning: false, extending: false)
        state.drag(to: CGPoint(x: 113, y: 180), snapping: false)
        XCTAssertEqual(state.layout, initial)
        XCTAssertEqual(state.offset, CGSize(width: 43, height: 100))
        state.cancel()
        XCTAssertEqual(state.layout, initial)
        XCTAssertEqual(state.offset, .zero)
        state.begin(at: CGPoint(x: 70, y: 80), panning: false, extending: false)
        state.drag(to: CGPoint(x: 113, y: 180), snapping: false)
        XCTAssertEqual(state.finish(), .move)
        XCTAssertEqual(state.layout.nodes[0].frame.minX, 43)
        XCTAssertEqual(state.layout.nodes[1].frame.minX - initial.nodes[1].frame.minX, 43)
        XCTAssertEqual(state.layout.nodes[2], initial.nodes[2])
    }

    func testTapToggleResizeAndKeyboardSelection() {
        var state = interaction()
        let ids = state.layout.nodes.map(\.id)
        state.step(by: -1)
        XCTAssertEqual(state.primary, ids[3])
        state.step(by: 1, extend: true)
        XCTAssertEqual(state.selection, [ids[3], ids[0]])
        state.begin(at: CGPoint(x: 50, y: 40), panning: false, extending: true)
        XCTAssertEqual(state.selection, [ids[3]])
        state.begin(at: CGPoint(x: 355, y: 236), panning: false, extending: false)
        state.drag(to: CGPoint(x: 368, y: 245), snapping: false)
        XCTAssertNil(state.resizeTarget, "未选中的对象没有调整手柄")
        state.cancel()
        state.begin(at: CGPoint(x: 355, y: 236), panning: false, extending: false)
        state.drag(to: CGPoint(x: 500, y: 298), snapping: false)
        XCTAssertEqual(state.finish(), .resize)
        XCTAssertEqual(state.layout.nodes[0].frame.width, CanvasNode.cardSize.width + 145)
        XCTAssertEqual(state.hit(at: CGPoint(x: 397, y: 140)), ids[1], "上层优先")
    }

    func testSnapToleranceAndOptionalBypass() {
        var state = interaction()
        state.begin(at: CGPoint(x: 100, y: 100), panning: false, extending: false)
        state.drag(to: CGPoint(x: 456, y: 103), snapping: true)
        XCTAssertEqual(state.offset, CGSize(width: 360, height: 0))
        XCTAssertNotNil(state.guides.vertical)
        XCTAssertNotNil(state.guides.horizontal)
        state.drag(to: CGPoint(x: 456, y: 103), snapping: false)
        XCTAssertEqual(state.offset, CGSize(width: 356, height: 3))
        XCTAssertEqual(state.guides, CanvasGuides())
        state.cancel()
        state.zoom(factor: 2, at: .zero)
        state.begin(at: CGPoint(x: 80, y: 80), panning: false, extending: false)
        state.drag(to: CGPoint(x: 94, y: 95), snapping: true)
        XCTAssertEqual(state.offset, CGSize(width: 7, height: 7.5))
    }

    func testPanFocusFitAndResynchronization() {
        var state = interaction(80)
        let start = state.viewport
        state.begin(at: .zero, panning: true, extending: false)
        state.drag(to: CGPoint(x: -500, y: 10), snapping: false)
        XCTAssertTrue(state.isPanning)
        XCTAssertNotEqual(state.viewport, start)
        state.cancel()
        XCTAssertEqual(start, state.viewport)
        state.fit(selected: false)
        XCTAssertEqual(state.visibleIndices.count, 80)
        let last = state.layout.nodes[79]
        state.select([last.id])
        state.fit(selected: true)
        XCTAssertTrue(state.screen.contains(state.frame(last)))
        XCTAssertEqual(state.frame(last).centerPoint, state.screen.centerPoint)
        state.replace(with: CanvasLayout())
        XCTAssertNil(state.primary)
        XCTAssertTrue(state.selection.isEmpty)
        XCTAssertEqual(state.visibleIndices, [])
    }

    func testCancelMarqueeRestoresSelectionAndBatchResizeStaysBounded() {
        var state = interaction()
        let selected = state.layout.nodes.last!.id
        state.select([selected])
        state.begin(at: .zero, panning: false, extending: false)
        state.drag(to: CGPoint(x: 180, y: 170), snapping: true)
        XCTAssertNotEqual(state.primary, selected)
        state.cancel()
        XCTAssertEqual(state.selection, [selected])
        var layout = state.layout
        layout.scaleObjects(layout.referencedIDs, factor: 1e6)
        XCTAssertTrue(layout.nodes.allSatisfy { $0.frame.size == CanvasNode.maxSize })
        layout.scaleObjects([selected], factor: 1e-6)
        XCTAssertEqual(layout.frame(for: selected)?.size, CanvasNode.minSize)
        state.pan(by: CGSize(width: -1e10, height: 1e10))
        state.zoom(factor: 0.00001, at: .zero)
        XCTAssertEqual(state.viewport.scale, CanvasViewport.manualMinimum)
        XCTAssertNotNil(layout.addNote(centeredAt: state.placement(at: .zero)))
    }

    func testNewNotesAvoidCoveringExamplesAndExistingWork() throws {
        var state = interaction(6)
        state.size = CGSize(width: 581, height: 588)
        var layout = state.layout
        layout.seedGrid(in: state.size)
        state.replace(with: layout)
        var initial = true
        state.select([layout.nodes[4].id])
        for _ in 0..<12 {
            let placement = state.notePlacement()
            let noteFrame = CGRect(center: placement.center, size: CanvasNode.cardSize)
            XCTAssertTrue(state.index.query(noteFrame).isEmpty)
            XCTAssertTrue(state.screen.contains(placement.viewport.screen(noteFrame)))
            if initial {
                XCTAssertTrue(state.screen.contains(placement.viewport.screen(layout.nodes[4].frame)))
                initial = false
            }
            layout.viewport = placement.viewport
            let id = try XCTUnwrap(layout.addNote("推导", centeredAt: placement.center))
            state.replace(with: layout)
            state.select([id])
        }
    }

    func testDefaultGridAdaptsToCompactWidthsAndNeverMovesPrivateNotes() {
        var layout = CanvasLayout()
        layout.include(makeItems(6))
        let size = CGSize(width: 581, height: 588)
        layout.seedGrid(in: size)
        XCTAssertEqual(layout.nodes[0].frame.size, CGSize(width: 254, height: 164))
        XCTAssertEqual(layout.nodes[5].frame.origin, CGPoint(x: 278, y: 376))
        for node in layout.nodes {
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(layout.viewport.screen(node.frame)))
        }
        layout.addNote("不移动", centeredAt: .zero)
        let old = layout
        layout.seedGrid(in: CGSize(width: 330, height: 480))
        XCTAssertEqual(layout, old)
    }

    func testArrangementAndDistributionKeepIdentity() {
        var state = interaction()
        let initial = state.layout
        let ids = initial.referencedIDs
        for action in CanvasArrangement.allCases {
            var layout = initial
            layout.arrange(action, ids: ids)
            XCTAssertEqual(layout.referencedIDs, ids)
            XCTAssertEqual(layout.nodes.count, ids.count)
        }
        var changed = initial
        changed.arrange(.row, ids: ids)
        let sorted = changed.nodes.sorted { $0.frame.minX < $1.frame.minX }
        for i in sorted.indices {
            XCTAssertEqual(sorted[i].frame.minX, CGFloat(i) * (CanvasNode.cardSize.width + CanvasNode.gap))
            XCTAssertEqual(sorted[i].frame.minY, 0)
        }
        changed.move([sorted[3].id], by: CGSize(width: 150, height: 0))
        changed.arrange(.horizontal, ids: ids)
        for i in sorted.indices {
            XCTAssertEqual(changed.frame(for: sorted[i].id)?.minX, CGFloat(i) * (CanvasNode.cardSize.width + 74))
        }
        changed.arrange(.front, ids: [sorted[0].id])
        state.replace(with: changed)
        XCTAssertEqual(state.layout.nodes.last?.id, sorted[0].id)
    }
}
