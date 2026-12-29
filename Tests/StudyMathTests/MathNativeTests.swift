#if os(macOS)
import AppKit
import XCTest
@testable import StudyMath

/// These checks require the real AppKit text system, including font fallback.
/// They intentionally do not run on the platform-independent Swift runner.
final class MathNativeTests: XCTestCase {
    func testInlineFormulaUsesBaselineAndDrawsInk() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let raw = #"设 $z=\frac{-b\pm\sqrt{b^2-4ac}}{2a}$，求值。"#
            let page = ReadingPage(markdown: raw, size: 18, linksEnabled: false)
            let text = page.attributed
            let index = (text.string as NSString).range(of: "\u{FFFC}").location
            XCTAssertNotEqual(index, NSNotFound)
            guard index != NSNotFound else { return }
            let attachment = try XCTUnwrap(
                text.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment)
            let cell = try XCTUnwrap(attachment.attachmentCell as? FormulaCell)
            XCTAssertLessThan(cell.cellBaselineOffset().y, 0)
            XCTAssertEqual(attachment.bounds.minY, cell.cellBaselineOffset().y)
            let image = try XCTUnwrap(cell.image)
            XCTAssertTrue(image.accessibilityDescription?.contains("根号") == true)
            let bounds = NSRect(origin: .zero, size: image.size)
            let bitmap = try XCTUnwrap(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            context.cgContext.clear(bounds)
            image.draw(in: bounds)
            let pixels = try XCTUnwrap(bitmap.bitmapData)
            XCTAssertTrue(
                (0..<bitmap.pixelsHigh).contains { row in
                    (0..<bitmap.pixelsWide).contains { pixels[row * bitmap.bytesPerRow + $0 * 4 + 3] != 0 }
                })
            XCTAssertEqual(ReadingTextView.plainText(text, in: NSRange(location: 0, length: text.length)), raw)
        }
    }

    func testUnknownCommandShowsCopyableSourceAndKeepsNextFormula() async {
        await MainActor.run {
            _ = NSApplication.shared
            let raw = #"例 $\bad{x}$ 和 **$x_1$**。"#
            let page = ReadingPage(markdown: raw, size: 17, linksEnabled: false)
            let text = page.attributed
            XCTAssertTrue(text.string.contains("未知命令"))
            XCTAssertTrue(text.string.contains(#"$\bad{x}$"#))
            XCTAssertTrue(text.string.contains("\u{FFFC}"))
            XCTAssertEqual(
                ReadingTextView.plainText(text, in: NSRange(location: 0, length: text.length)),
                #"例 $\bad{x}$ 和 $x_1$。"#)
        }
    }

    func testLinkGoesToCallbackOnlyAndResizingKeepsSelection() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let scroll = ReadingScroll(frame: NSRect(x: 0, y: 0, width: 324, height: 180))
            let link = "附件/讲义.pdf"
            let raw = "[两页讲义](\(link))\n\n$$" + String(repeating: "x+", count: 60) + "1$$"
            var received: [String] = []
            scroll.update(markdown: raw, size: 17) { received.append($0) }
            XCTAssertTrue(received.isEmpty)
            let text = try XCTUnwrap(scroll.reader.textStorage)
            let target = try XCTUnwrap(text.attribute(.link, at: 0, effectiveRange: nil))
            scroll.reader.clicked(onLink: target, at: 0)
            scroll.reader.clicked(onLink: "unknown", at: 0)
            XCTAssertEqual(received, [link])
            scroll.reader.setSelectedRange(NSRange(location: 0, length: 2))
            let narrow = scroll.measure(width: 250)
            XCTAssertTrue(scroll.hasHorizontalScroller)
            XCTAssertGreaterThan(scroll.reader.frame.width, narrow.width)
            XCTAssertNotNil(scroll.horizontalScroller)
            XCTAssertFalse(scroll.autohidesScrollers)
            scroll.setFrameSize(narrow)
            scroll.layoutSubtreeIfNeeded()
            XCTAssertEqual(scroll.reader.accessibilityCustomActions()?.count, 2)
            for _ in 0..<32 {
                if !scroll.reader.panFormula(by: 1) { break }
            }
            let style = try XCTUnwrap(
                text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(style.firstLineHeadIndent, scroll.documentVisibleRect.minX, accuracy: 1)
            XCTAssertGreaterThan(scroll.documentVisibleRect.minX, 0)
            XCTAssertEqual(scroll.documentVisibleRect.maxX, scroll.reader.frame.width, accuracy: 1)
            let wide = scroll.measure(width: scroll.reader.frame.width + 60)
            XCTAssertFalse(scroll.hasHorizontalScroller)
            XCTAssertLessThanOrEqual(wide.height, narrow.height)
            XCTAssertEqual(scroll.reader.selectedRange(), NSRange(location: 0, length: 2))
        }
    }

    func testTemporaryHighlightsMatchProseAndFormulaSourceWithoutChangingSelection() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let scroll = ReadingScroll(frame: NSRect(x: 0, y: 0, width: 400, height: 180))
            let source = #"**Café** 茶馆，$\sqrt{2}$。另一个 cafe。"#
            scroll.update(markdown: source, size: 17, highlight: "CAFE", onLink: nil)
            let manager = try XCTUnwrap(scroll.reader.layoutManager)
            let storage = try XCTUnwrap(scroll.reader.textStorage)
            let original = NSAttributedString(attributedString: storage)
            XCTAssertNotNil(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
            let selection = NSRange(location: 0, length: 4)
            scroll.reader.setSelectedRange(selection)
            scroll.update(markdown: source, size: 17, highlight: #"\sqrt"#, onLink: nil)
            let position = (storage.string as NSString).range(of: "\u{FFFC}").location
            XCTAssertNotEqual(position, NSNotFound)
            guard position != NSNotFound else { return }
            XCTAssertNil(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
            XCTAssertNotNil(
                manager.temporaryAttribute(.backgroundColor, atCharacterIndex: position, effectiveRange: nil))
            scroll.update(markdown: source, size: 17, highlight: "", onLink: nil)
            XCTAssertNil(
                manager.temporaryAttribute(.backgroundColor, atCharacterIndex: position, effectiveRange: nil))
            XCTAssertEqual(scroll.reader.selectedRange(), selection)
            XCTAssertTrue(storage.isEqual(to: original))
        }
    }

    func testKeyboardSelectionAndPrivatePasteboardRoundTrip() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let scroll = ReadingScroll(frame: NSRect(x: 0, y: 0, width: 240, height: 100))
            let raw =
                "$" + String(repeating: "x+", count: 50)
                + #"\frac{1}{2}\begin{aligned}x&=y\\&=z\end{aligned}\begin{cases}1&x\in[0,1)\\0&x>1\end{cases}$"#
            scroll.update(markdown: raw, size: 17, onLink: nil)
            scroll.setFrameSize(scroll.measure(width: 240))
            scroll.layoutSubtreeIfNeeded()
            let enter = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
                ))
            scroll.reader.setSelectedRange(NSRange(location: 0, length: 0))
            scroll.reader.keyDown(with: enter)
            XCTAssertEqual(scroll.reader.selectedRange(), NSRange(location: 0, length: 1))
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.declareTypes([.string], owner: nil)
            XCTAssertTrue(scroll.reader.writeSelection(to: board, type: .string))
            XCTAssertEqual(board.string(forType: .string), raw)
            scroll.contentView.scroll(to: .zero)

            let right = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0, windowNumber: 0,
                    context: nil, characters: "\u{F72D}", charactersIgnoringModifiers: "\u{F72D}",
                    isARepeat: false, keyCode: 121
                ))
            scroll.reader.keyDown(with: right)
            XCTAssertGreaterThan(scroll.documentVisibleRect.minX, 0)
            let back = try XCTUnwrap(scroll.reader.accessibilityCustomActions()?.first { $0.name == "向左查看公式" })
            XCTAssertEqual(back.handler?(), true)
            XCTAssertEqual(scroll.documentVisibleRect.minX, 0, accuracy: 1)
        }
    }
}
#endif
