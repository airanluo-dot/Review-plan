import Foundation
import XCTest

@testable import StudyCanvas

func makeItems(_ count: Int) -> [CanvasItem] {
    (0..<count).map { i in
        CanvasItem(id: UUID(), title: "条目 \(i)", text: "课程正文 \(i)")
    }
}

final class CanvasLayoutTests: XCTestCase {
    func testOptionalPrivateFocusRoundTripAndIdentityValidation() throws {
        var layout = CanvasLayout()
        let items = makeItems(2)
        layout.include(items)
        let note = try XCTUnwrap(layout.addNote("个人推演", centeredAt: CGPoint(x: 55, y: 164)))
        let legacy = try JSONEncoder().encode(layout)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("selectedNoteID"))
        XCTAssertNil(try JSONDecoder().decode(CanvasLayout.self, from: legacy).selectedNoteID)
        var state = CanvasInteraction(layout: layout)
        state.select([note])
        state.fit(selected: false)
        let data = try JSONEncoder().encode(state.layout)
        let saved = try JSONDecoder().decode(CanvasLayout.self, from: data)
        XCTAssertEqual(saved.selectedNoteID, note)
        XCTAssertEqual(CanvasInteraction(layout: saved).primary, note)
        XCTAssertEqual(CanvasInteraction(layout: saved, selection: items[0].id).primary, items[0].id)
        var removed = saved
        removed.remove([note])
        XCTAssertNil(removed.selectedNoteID)
        XCTAssertEqual(CanvasLayout.Undo(target: saved, current: removed).applied(to: removed), saved)
        var corrupted = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        corrupted["selectedNoteID"] = items[0].id.uuidString
        let invalid = try JSONSerialization.data(withJSONObject: corrupted)
        XCTAssertThrowsError(try JSONDecoder().decode(CanvasLayout.self, from: invalid))
    }

    func testIdentitySurvivesUpdatesMovesAndMissingReferences() throws {
        let source = makeItems(3)
        var layout = CanvasLayout()
        layout.include(source)
        let first = source[0].id
        layout.move([first], by: CGSize(width: 500, height: -240))
        let savedFrame = try XCTUnwrap(layout.frame(for: first))
        let corrected = CanvasItem(id: first, title: "改名", text: "订正后内容")
        let new = CanvasItem(id: UUID(), title: source[2].title, text: source[2].text)
        layout.include([source[2], corrected, corrected, new])
        XCTAssertEqual(layout.frame(for: first), savedFrame)
        XCTAssertNotNil(layout.frame(for: source[1].id))
        XCTAssertNotEqual(layout.frame(for: new.id), layout.frame(for: source[2].id))
        XCTAssertEqual(layout.nodes.count, 4)
        let old = layout
        layout.include(source)
        XCTAssertEqual(layout, old)
        XCTAssertEqual(layout.referencedIDs, Set(source.map(\.id) + [new.id]))
        layout.editNote(first, text: "不可改写原文")
        XCTAssertEqual(layout, old)
    }

    func testReconcileDoesNotResurrectRemovedBlocksAndRelinksExplicitly() throws {
        let items = makeItems(4)
        var layout = CanvasLayout()
        layout.include(items)
        let missing = items[0].id
        let destination = try XCTUnwrap(layout.frame(for: missing))
        layout.remove([items[2].id])
        layout.include(items)
        XCTAssertNil(layout.frame(for: items[2].id))
        layout.relink(missing, to: items[1])
        XCTAssertEqual(layout.frame(for: items[1].id), destination)
        XCTAssertEqual(layout.hiddenIDs, [items[2].id, missing])
        XCTAssertEqual(layout.referencedIDs, [items[1].id, items[3].id])
        layout.place(items[2], centeredAt: .zero)
        XCTAssertEqual(layout.frame(for: items[2].id)?.centerPoint, .zero)
        XCTAssertEqual(layout.hiddenIDs, [missing])
    }

    func testPrivateArchiveContainsOnlyIdentitiesGeometryAndPrivateNotes() throws {
        let item = CanvasItem(
            id: UUID(), title: "秘密课程", text: "资料正文",
            attachment: URL(fileURLWithPath: "/private/secret.jpg"), revision: "sensitive")
        var layout = CanvasLayout()
        layout.include([item])
        let note = try XCTUnwrap(layout.addNote("个人笔记", centeredAt: CGPoint(x: 10, y: 12)))
        layout.editNote(note, text: "中文和 $x^2$ \n\n第一步")
        layout.viewport.pan(by: CGSize(width: -70, height: 250))
        layout.viewport.zoom(factor: 3, at: .zero)
        let data = try JSONEncoder().encode(layout)
        let json = String(decoding: data, as: UTF8.self)
        for excluded in [item.title, item.text, "secret.jpg", item.revision] {
            XCTAssertFalse(json.contains(excluded))
        }
        XCTAssertTrue(json.contains("中文和"))
        XCTAssertEqual(try JSONDecoder().decode(CanvasLayout.self, from: data), layout)
        layout.remove([note])
        XCTAssertTrue(layout.hiddenIDs.isEmpty)
    }

    func testRejectCorruptAndUnknownArchives() throws {
        var layout = CanvasLayout()
        layout.include(makeItems(2))
        let original = try JSONEncoder().encode(layout)
        let valid = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var invalid = valid
        func reject(_ object: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertThrowsError(try JSONDecoder().decode(CanvasLayout.self, from: data))
        }
        invalid["version"] = 99
        try reject(invalid)
        invalid = valid
        invalid["futureFeature"] = true
        try reject(invalid)
        invalid = valid
        invalid["viewport"] = ["scale": 1, "translation": [0, 0], "rotation": 0]
        try reject(invalid)
        invalid = valid
        invalid["hiddenIDs"] = [layout.nodes[1].id.uuidString]
        try reject(invalid)
        invalid = valid
        invalid["viewport"] = ["scale": 0, "translation": [0, 0]]
        try reject(invalid)
        invalid = valid
        var nodes = try XCTUnwrap(valid["nodes"] as? [[String: Any]])
        invalid["nodes"] = [nodes[0], nodes[0]]
        try reject(invalid)
        nodes[0]["futureFeature"] = true
        invalid["nodes"] = nodes
        try reject(invalid)
        nodes[0].removeValue(forKey: "futureFeature")
        nodes[0]["privateText"] = NSNull()
        invalid["nodes"] = nodes
        try reject(invalid)
        nodes[0].removeValue(forKey: "privateText")
        nodes[0]["frame"] = [[0, 0], [-500, 10]]
        invalid["nodes"] = nodes
        try reject(invalid)
        layout.move(layout.referencedIDs, by: CGSize(width: CGFloat.infinity, height: 0))
        XCTAssertEqual(try JSONDecoder().decode(CanvasLayout.self, from: original), layout)
    }

    func testUndoRedoRestoreOnlyChangedObjectsAndKeepCurrentViewport() throws {
        let sources = makeItems(8)
        var original = CanvasLayout()
        original.include(sources)
        let note = try XCTUnwrap(original.addNote("第一稿", centeredAt: .zero))
        var after = original
        after.move([sources[0].id], by: CGSize(width: 98, height: 201))
        after.remove([sources[1].id])
        after.arrange(.back, ids: [sources[3].id])
        after.editNote(note, text: "第二稿")
        let undo = CanvasLayout.Undo(target: original, current: after)
        let redo = CanvasLayout.Undo(target: after, current: original)
        let later = makeItems(1)
        after.include(later)
        after.viewport.zoom(factor: 3, at: .zero)
        let restored = undo.applied(to: after)
        XCTAssertEqual(Array(restored.nodes.dropLast()), original.nodes)
        XCTAssertEqual(restored.nodes.last?.id, later.first?.id)
        XCTAssertEqual(restored.hiddenIDs, [])
        XCTAssertEqual(restored.viewport, after.viewport)
        XCTAssertEqual(redo.applied(to: restored), after)
        var current = original
        current.editNote(note, text: "第四稿")
        XCTAssertEqual(CanvasLayout.Undo(target: original, current: current).applied(to: current), original)
    }

    func testDragPayloadAndNetworkURLBoundary() {
        let item = CanvasItem(
            id: UUID(), title: "x", text: "y", attachment: URL(string: "https://example.com/a.pdf"))
        XCTAssertNil(item.attachment)
        XCTAssertEqual(CanvasItem.reference(from: item.dragValue), item.id)
        XCTAssertNil(CanvasItem.reference(from: item.id.uuidString))
        XCTAssertNil(CanvasItem.reference(from: item.dragValue + "/next"))
        XCTAssertNil(CanvasItem.reference(from: "file:///etc/passwd"))
    }
}

extension CanvasLayoutTests {
    func testMathInsertionKeepsAnchorReferenceAndRestoresSelectedCalculation() throws {
        let items = makeItems(4)
        var canvas = CanvasLayout()
        canvas.include(items)
        let original = canvas
        let raw = #"$$\plot{x^2;sin(x)}$$"#
        let id = try XCTUnwrap(canvas.addCalculation(raw, beside: items[1].id))
        XCTAssertEqual(canvas.selectedNoteID, id)
        XCTAssertEqual(canvas.referencedIDs, original.referencedIDs)
        XCTAssertEqual(canvas.frame(for: items[1].id), original.frame(for: items[1].id))
        let note = try XCTUnwrap(canvas.nodes.first { $0.id == id })
        XCTAssertTrue(original.nodes.allSatisfy { !$0.frame.intersects(note.frame) })
        let data = try JSONEncoder().encode(canvas)
        let reopened = try JSONDecoder().decode(CanvasLayout.self, from: data)
        XCTAssertEqual(reopened.nodes.first { $0.id == id }?.privateText, raw)
        XCTAssertEqual(CanvasInteraction(layout: reopened).primary, id)
        XCTAssertNil(canvas.addCalculation("", beside: nil))
        XCTAssertNil(canvas.addCalculation(raw, beside: items[0].id, viewportSize: .zero))
        XCTAssertEqual(canvas, reopened)
    }
}
