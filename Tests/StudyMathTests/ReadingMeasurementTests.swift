#if os(macOS)
import AppKit
import XCTest
@testable import StudyMath

final class ReadingMeasurementTests: XCTestCase {
    func testProposedWidthsCannotToggleLiveScrollersOrChangeTextSelection() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let scroll = ReadingScroll(frame: NSRect(x: 0, y: 0, width: 620, height: 200))
            let source = "第一步\n\n$$(z+1)^2=z^2+2z+1=-4$$\n\n第二步\n\n$$z+1=\\pm 2i$$"
            scroll.update(markdown: source, size: 17, onLink: nil)
            let actual = scroll.measure(width: 620)
            scroll.setFrameSize(actual)
            scroll.layoutSubtreeIfNeeded()
            let frame = scroll.reader.frame
            let selection = NSRange(location: 0, length: 2)
            scroll.reader.setSelectedRange(selection)
            let storage = try XCTUnwrap(scroll.reader.textStorage)
            let before = NSAttributedString(attributedString: storage)

            for _ in 0..<3 {
                for width: CGFloat? in [nil, 0, 1, 120, .infinity, 310, 620, 800] {
                    let size = scroll.preferredSize(width: width)
                    XCTAssertTrue(size.height.isFinite && size.height > 0)
                    XCTAssertFalse(scroll.hasHorizontalScroller)
                    XCTAssertEqual(scroll.reader.frame, frame)
                    XCTAssertEqual(scroll.reader.selectedRange(), selection)
                    XCTAssertTrue(storage.isEqual(to: before))
                }
            }
            XCTAssertEqual(scroll.preferredSize(width: 620), actual)
            let proposal = scroll.preferredSize(width: 120)
            scroll.setFrameSize(proposal)
            scroll.layoutSubtreeIfNeeded()
            XCTAssertTrue(scroll.hasHorizontalScroller)
        }
    }

    func testPreviewFollowsTheCardBoundsAndDoesNotAdvertisePanning() async {
        await MainActor.run {
            _ = NSApplication.shared
            let scroll = ReadingScroll(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
            scroll.overflowHint = "双击查看全文"
            scroll.maximumHeight = 120
            for source in [
                String(repeating: "一段很长的推导。\n", count: 20), "$$" + String(repeating: "a+", count: 30) + "b$$",
            ] {
                scroll.update(markdown: source, size: 15, onLink: nil)
                let size = scroll.measure(width: 240)
                XCTAssertLessThanOrEqual(size.height, 120)
                XCTAssertFalse(scroll.hasHorizontalScroller)
                XCTAssertTrue(
                    scroll.reader.subviews.compactMap { $0 as? NSTextField }.contains {
                        !$0.isHidden && $0.stringValue == "双击查看全文"
                    })
            }
        }
    }
}
#endif
