#if os(macOS)
import AppKit
import PDFKit
import XCTest
@testable import StudyMath

final class ReadingPDFTests: XCTestCase {
    func testLessonCopyPreservesChinesePaginationAndListsOriginalsOnly() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let text = (1...130).map { "小节\($0) · 测试文本" }.joined(separator: "\n")
            let equation = #"$$f(x)=\begin{cases}x^2 & x<0 \\ \sqrt{x} & x\geq 0\end{cases}$$"#
            let data = try ReadingPDF.render(
                title: "复数根",
                sections: [
                    .init(title: "例题", blocks: [equation, text, "最后一行"])
                ], originals: ["讲义.pdf"])
            let document = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertGreaterThan(document.pageCount, 1)
            let content = try XCTUnwrap(document.string)
            for expected in ["复数根", "小节130", "最后一行", "讲义.pdf"] {
                XCTAssertTrue(content.contains(expected), expected)
            }
            XCTAssertFalse(content.contains("\\begin{cases}"))
        }
    }
}
#endif
