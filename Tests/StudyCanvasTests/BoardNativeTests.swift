#if os(macOS)
import AppKit
import ImageIO
import XCTest
@testable import StudyCanvas

final class BoardNativeTests: XCTestCase {
    func testFitCommitsBeforeReturningAndReopensOnPrivateCalculation() async throws {
        try await MainActor.run {
            let items = makeItems(7)
            let size = CGSize(width: 650, height: 588)
            let session = BoardSession(items: items, layout: CanvasLayout(), selection: items[2].id)
            var writes = [CanvasLayout]()
            session.write = { writes.append($0) }
            session.updateSize(size)
            session.perform(.note)
            let note = try XCTUnwrap(session.editing)
            session.changedText("z = -1 + 2i", id: note)
            session.finishEditing()
            XCTAssertEqual(session.zoomLabel, "93%")
            session.perform(.fit)
            XCTAssertEqual(session.zoomLabel, "58%")
            let last = try XCTUnwrap(writes.last)
            XCTAssertEqual(last.viewport, session.state.viewport)
            XCTAssertEqual(last.selectedNoteID, note)
            // No delay or disconnect between fitting and taking the persisted value.
            let saved = try JSONDecoder().decode(CanvasLayout.self, from: JSONEncoder().encode(last))
            let restored = BoardSession(items: items, layout: saved, selection: nil)
            var targets = [UUID?]()
            restored.choose = { targets.append($0) }
            restored.updateSize(size)
            restored.receive(items: items, layout: saved, selection: nil)
            restored.updateSize(CGSize(width: 668, height: 588))
            XCTAssertEqual(restored.state.primary, note)
            XCTAssertEqual(restored.state.primaryNode?.privateText, "z = -1 + 2i")
            XCTAssertEqual(restored.state.viewport, last.viewport)
            XCTAssertEqual(restored.zoomLabel, "58%")
            XCTAssertEqual(targets, [nil])
            // A deliberate jump from the reader takes precedence over cold-start focus.
            let jumped = BoardSession(items: items, layout: saved, selection: items[0].id)
            XCTAssertEqual(jumped.state.primary, items[0].id)
        }
    }

    func testContinuousZoomCoalescesAndGestureEndCommitsSynchronously() async throws {
        try await MainActor.run {
            let session = BoardSession(items: makeItems(4), layout: CanvasLayout(), selection: nil)
            session.updateSize(CGSize(width: 820, height: 600))
            var writes = [CanvasLayout]()
            session.write = { writes.append($0) }
            for _ in 0..<96 { session.zoom(1.003, at: CGPoint(x: 122, y: 209)) }
            XCTAssertTrue(writes.isEmpty)
            session.finishViewport()
            let final = try XCTUnwrap(writes.last)
            XCTAssertEqual(writes.count, 1)
            XCTAssertEqual(final.viewport, session.state.viewport)
            session.finishViewport()
            session.disconnect()
            XCTAssertEqual(writes.count, 1)
        }
    }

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

    func testCompactFirstOpenNeverReflowsSavedPositions() async {
        await MainActor.run {
            let items = makeItems(6)
            let board = BoardSession(items: items, layout: CanvasLayout(), selection: items[4].id)
            let size = CGSize(width: 581, height: 588)
            board.updateSize(size)
            for node in board.state.layout.nodes {
                XCTAssertTrue(board.state.screen.contains(board.state.frame(node)))
            }
            let original = board.state.layout
            board.updateSize(CGSize(width: 1_200, height: 770))
            XCTAssertEqual(board.state.layout.nodes, original.nodes)
            let reopened = BoardSession(items: items, layout: original, selection: items[4].id)
            reopened.updateSize(CGSize(width: 800, height: 600))
            XCTAssertEqual(reopened.state.layout.nodes, original.nodes)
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
            other.updateSize(CGSize(width: 900, height: 600))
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

    func testPublishOnlySingleLiveCourseReferences() async throws {
        try await MainActor.run {
            let items = makeItems(4)
            let session = BoardSession(items: items, layout: CanvasLayout(), selection: nil)
            session.updateSize(CGSize(width: 840, height: 600))
            var events = [UUID?]()
            session.choose = { events.append($0) }
            session.select(items[0].id)
            XCTAssertEqual(events, [items[0].id])
            session.begin(at: .zero, panning: false, extending: false)
            XCTAssertNil(events.last ?? nil)
            session.drag(to: CGPoint(x: 180, y: 140), snapping: true)
            XCTAssertEqual(events.last ?? nil, items[0].id)
            session.drag(to: CGPoint(x: 780, y: 200), snapping: true)
            XCTAssertNil(events.last ?? nil)
            session.finish()
            session.select(items[1].id)
            session.select(items[0].id, extending: true)
            XCTAssertNil(events.last ?? nil)
            session.select(items[1].id)
            session.perform(.note)
            let id = try XCTUnwrap(session.editing)
            XCTAssertNil(events.last ?? nil)
            session.finishEditing()
            session.select(items[0].id)
            session.select(id)
            XCTAssertNil(events.last ?? nil)
            session.select(items[3].id)
            session.receive(items: Array(items.prefix(3)), layout: session.state.layout, selection: items[3].id)
            XCTAssertNil(events.last ?? nil)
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
            var selected: UUID? = items[0].id
            var lastReadingAnchor = items[0].id
            session.choose = {
                selected = $0
                if let id = $0 { lastReadingAnchor = id }
            }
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
            XCTAssertNil(selected)
            XCTAssertEqual(lastReadingAnchor, items[1].id)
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
            editor.setMarkedText(
                "pin", selectedRange: NSRange(location: 3, length: 0),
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

    func testBoundedImageDecodeAndReplacedParentDirectory() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        let root = temp.appendingPathComponent("Library", isDirectory: true)
        let folder = root.appendingPathComponent("Attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let url = folder.appendingPathComponent("example.png")
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 1_280, height: 640, bitsPerComponent: 8,
                bytesPerRow: 4 * 1_280, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: 1_280, height: 640))
        let image = try XCTUnwrap(context.makeImage())
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let cache = BoardRasterCache()
        let request = RasterRequest(url: url, revision: "one", pixels: 768, page: 1, retry: 0, libraryRoot: root)
        let thumbnail = try await cache.load(request)
        XCTAssertEqual(thumbnail.image.width, 768)
        XCTAssertEqual(thumbnail.image.height, 384)
        let other = temp.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: other)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: other)
        do {
            _ = try await cache.load(request)
            XCTFail("父目录变为链接后不可沿用缓存或重新加载")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission)
        }
    }

    func testSurfaceCoordinatesAndKeyboardEventRouting() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let items = makeItems(3)
            let board = BoardSession(items: items, layout: CanvasLayout(), selection: nil)
            let rect = NSRect(x: 0, y: 0, width: 820, height: 540)
            let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            let surface = BoardSurface(frame: rect)
            surface.session = board
            board.surface = surface
            board.updateSize(rect.size)
            window.contentView = surface
            @MainActor func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1))
            }
            surface.mouseDown(with: try mouse(.leftMouseDown, NSPoint(x: 62, y: 62)))
            surface.mouseDragged(with: try mouse(.leftMouseDragged, NSPoint(x: 104, y: 128)))
            surface.mouseUp(with: try mouse(.leftMouseUp, NSPoint(x: 104, y: 128)))
            XCTAssertEqual(board.state.primary, items[0].id)
            XCTAssertEqual(board.state.primaryNode?.frame.origin, CGPoint(x: 42, y: 66))
            let tab = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false,
                    keyCode: 48))
            surface.keyDown(with: tab)
            XCTAssertEqual(board.state.primary, items[1].id)
            board.disconnect()
        }
    }

    func testPDFPageAndRevisionCacheAreLocalAndBounded() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("Examples/Starter/数学/复数/复数根/附件/讲义.pdf")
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
