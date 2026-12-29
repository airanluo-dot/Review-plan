#if os(macOS)
import AppKit
import PDFKit
import XCTest
@testable import StudyMath

final class PlotNativeTests: XCTestCase {
    func testGraphHasNativeVectorCellAndExactClipboardSource() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let raw = #"$$\plot{param a=2;blue,solid,2,1:a*x;orange,dash,1.5,1:sin(x)}$$"#
            let page = ReadingPage(markdown: raw, size: 17, linksEnabled: false)
            let string = page.attributed
            XCTAssertEqual(string.length, 1)
            let attachment = try XCTUnwrap(
                string.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
            let cell = try XCTUnwrap(attachment.attachmentCell as? FormulaCell)
            let image = try XCTUnwrap(cell.image)
            XCTAssertTrue(image.accessibilityDescription?.contains("sin(x)") == true)
            XCTAssertEqual(ReadingTextView.plainText(string, in: NSRange(location: 0, length: 1)), raw)
            let preview = ReadingPage(markdown: raw, size: 15, linksEnabled: false, previewHeight: 128)
            let thumbnail = try XCTUnwrap(
                preview.attributed.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
            XCTAssertLessThan(thumbnail.bounds.height, 128)
            XCTAssertLessThan(thumbnail.bounds.width, attachment.bounds.width)
            let data = try ReadingPDF.render(
                title: "合成图形练习",
                sections: [.init(title: "曲线", blocks: ["图前正文\n\(raw)\n图后正文"])], originals: [])
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let text = try XCTUnwrap(pdf.string).filter { !$0.isWhitespace }
            XCTAssertTrue(text.contains("图前正文"))
            XCTAssertTrue(text.contains("图后正文"))
            XCTAssertFalse(text.contains("\\plot{"))
            XCTAssertEqual(pdf.pageCount, 1)
        }
    }
}
#endif
