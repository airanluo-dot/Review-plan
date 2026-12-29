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
            // PDFKit may add layout whitespace between Chinese and Latin runs.
            let compact = content.filter { !$0.isWhitespace }
            let rows = (1...130).map { "小节\($0)·测试文本" }
            let absent = rows.filter { !compact.contains($0) }
            print("READING_PDF pages=\(document.pageCount) rows=\(rows.count - absent.count)/130")
            for i in 0..<document.pageCount {
                let page = try XCTUnwrap(document.page(at: i))
                let tail = (page.string ?? "").suffix(90).replacingOccurrences(of: "\n", with: " ")
                print("READING_PDF syntheticPage=\(i + 1) tail=\(tail)")
                if let path = ProcessInfo.processInfo.environment["REVIEW_PLAN_EVIDENCE"], !path.isEmpty {
                    let folder = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let preview = page.thumbnail(of: NSSize(width: 595, height: 842), for: .mediaBox)
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(preview.tiffRepresentation)))
                    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: folder.appendingPathComponent("reading-pdf-\(i + 1).png"), options: .atomic)
                }
            }
            XCTAssertTrue(absent.isEmpty, "Missing rows: \(absent.prefix(5))")
            for expected in ["复数根", "小节130", "最后一行", "讲义.pdf"] {
                XCTAssertTrue(compact.contains(expected), expected)
            }
            XCTAssertFalse(content.contains("\\begin{cases}"))
        }
    }
}
#endif
