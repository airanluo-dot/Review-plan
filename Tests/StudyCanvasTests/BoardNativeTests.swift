#if os(macOS)
import AppKit
import XCTest
@testable import StudyCanvas

final class BoardNativeTests: XCTestCase {
    func testNarrowWindowKeepsSelectedCardInViewAndRestoresSavedCamera() async throws {
        try await MainActor.run {
            let items = makeItems(5)
            var layout = CanvasLayout()
            layout.include(items)
            let board = BoardSession(items: items, layout: layout, selection: items[0].id)
            board.updateSize(CGSize(width: 350, height: 420))
            board.receive(items: items, layout: layout, selection: items[0].id)
            let visible = try XCTUnwrap(board.state.primaryNode)
            XCTAssertTrue(board.state.screen.contains(board.state.frame(visible)))
            XCTAssertEqual(board.state.frame(visible).minX, 24, accuracy: 0.1)
            layout.viewport.pan(by: CGSize(width: 580, height: 440))
            let restored = BoardSession(items: items, layout: layout, selection: items[0].id)
            restored.updateSize(CGSize(width: 350, height: 420))
            XCTAssertEqual(restored.state.viewport, layout.viewport)
        }
    }

    func testOneDragOneUndoWithIndependentWindowAndNoStaleRedo() async throws {
        try await MainActor.run {
            let items = makeItems(5)
            let board = BoardSession(items: items, layout: CanvasLayout(), selection: items[0].id)
            let other = BoardSession(items: items, layout: CanvasLayout(), selection: items[2].id)
            let undo = UndoManager()
            undo.groupsByEvent = false
            board.undo = undo
            board.updateSize(CGSize(width: 900, height: 600))
            let old = board.state.layout
            var snapshots = [CanvasLayout]()
            board.write = { snapshots.append($0) }
            undo.beginUndoGrouping()
            board.begin(at: CGPoint(x: 80, y: 90), panning: false, extending: false)
            for step in 1...40 {
                board.drag(to: CGPoint(x: 80 + step, y: 90 + step), snapping: false)
            }
            XCTAssertTrue(snapshots.isEmpty)
            board.finish()
            undo.endUndoGrouping()
            XCTAssertEqual(snapshots.count, 1)
            let moved = try XCTUnwrap(snapshots.last)
            XCTAssertNotEqual(moved, old)
            XCTAssertEqual(other.state.layout, old)
            undo.undo()
            XCTAssertEqual(board.state.layout, old)
            XCTAssertFalse(undo.canUndo)
            XCTAssertTrue(undo.canRedo)
            undo.redo()
            XCTAssertEqual(board.state.layout, moved)
            var remote = moved
            remote.move([items[1].id], by: CGSize(width: 20, height: 10))
            board.receive(items: items, layout: remote, selection: items[0].id)
            XCTAssertFalse(undo.canUndo)
            XCTAssertEqual(board.state.layout, remote)
        }
    }

    func testNotesDoNotReplaceCourseSelectionOrCourseText() async throws {
        try await MainActor.run {
            let items = makeItems(2)
            let session = BoardSession(items: items, layout: CanvasLayout(), selection: items[0].id)
            let undo = UndoManager()
            undo.groupsByEvent = false
            session.undo = undo
            session.updateSize(CGSize(width: 700, height: 500))
            var selected = items[0].id
            session.choose = { selected = $0 }
            session.select(items[1].id)
            XCTAssertEqual(selected, items[1].id)
            undo.beginUndoGrouping()
            session.perform(.note)
            undo.endUndoGrouping()
            let id = try XCTUnwrap(session.editing)
            XCTAssertFalse(session.canPerform(.remove))
            session.changedText("我的推演", id: id)
            session.changedText("我的推演 $x^2$", id: id)
            undo.beginUndoGrouping()
            session.finishEditing()
            undo.endUndoGrouping()
            XCTAssertEqual(selected, items[1].id)
            XCTAssertEqual(session.state.node(id)?.privateText, "我的推演 $x^2$")
            XCTAssertEqual(session.source[items[1].id], items[1])
            undo.undo()
            XCTAssertEqual(session.state.node(id)?.privateText, "")
            undo.undo()
            XCTAssertNil(session.state.node(id))
            undo.redo()
            undo.redo()
            XCTAssertEqual(session.state.node(id)?.privateText, "我的推演 $x^2$")
            session.disconnect()
            XCTAssertFalse(undo.canUndo)
        }
    }

    func testDuplicateIDsNeverResolveToArbitraryContentAndPrivateDeletionIsExplicit() async throws {
        try await MainActor.run {
            let source = makeItems(2)
            var layout = CanvasLayout()
            let note = try XCTUnwrap(layout.addNote("私人推演", centeredAt: .zero))
            let duplicate = CanvasItem(id: source[0].id, title: "不同的课", text: "请勿猜测")
            let collision = CanvasItem(id: note, title: "另一个条目", text: "不可读取推演")
            let session = BoardSession(items: source + [duplicate, collision], layout: layout, selection: nil)
            XCTAssertEqual(session.blocked, [source[0].id, note])
            XCTAssertNil(session.source[note])
            XCTAssertNil(session.source[duplicate.id])
            session.select(note)
            session.perform(.remove)
            XCTAssertTrue(session.confirmingRemoval)
            XCTAssertEqual(session.state.node(note)?.privateText, "私人推演")
            session.confirmRemoval()
            XCTAssertNil(session.state.node(note))
            session.receive(items: source, layout: session.state.layout, selection: nil)
            XCTAssertTrue(session.blocked.isEmpty)
            XCTAssertEqual(session.source[source[0].id], source[0])
        }
    }

    func testMarkedTextIsNotPersistedDuringComposition() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let session = BoardSession(items: [], layout: CanvasLayout(), selection: nil)
            session.updateSize(CGSize(width: 760, height: 440))
            session.perform(.note)
            let id = try XCTUnwrap(session.editing)
            let coordinator = BoardEditor.Coordinator(session, id: id)
            let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 180))
            let notification = Notification(name: NSText.didChangeNotification, object: editor)
            editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(editor.hasMarkedText())
            coordinator.textDidChange(notification)
            XCTAssertEqual(session.state.node(id)?.privateText, "")
            editor.insertText("拼", replacementRange: editor.markedRange())
            coordinator.textDidChange(notification)
            XCTAssertFalse(editor.hasMarkedText())
            XCTAssertEqual(session.state.node(id)?.privateText, "拼")
        }
    }

    func testPDFPageAndRevisionCacheAreLocalAndBounded() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("content/数学/复数/复数根/附件/讲义.pdf")
        let cache = BoardRasterCache()
        let request = RasterRequest(url: url, revision: "one", pixels: 768, page: 1, retry: 0)
        let first = try await cache.load(request)
        XCTAssertEqual(first.pageCount, 2)
        XCTAssertLessThanOrEqual(first.image.width, 768)
        XCTAssertEqual(first.image.height, 768)
        let cached = try await cache.load(request)
        XCTAssertTrue(cached === first)
        let newer = try await cache.load(RasterRequest(url: url, revision: "two", pixels: 768, page: 1, retry: 0))
        XCTAssertFalse(newer === first)
        let second = try await cache.load(RasterRequest(url: url, revision: "two", pixels: 768, page: 2, retry: 0))
        XCTAssertFalse(newer === second)
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/attachment.pdf"))
        do {
            _ = try await cache.load(RasterRequest(url: remote, revision: "two", pixels: 768, page: 1, retry: 0))
            XCTFail("不应读取网络资源")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission)
        }
    }
}
#endif
