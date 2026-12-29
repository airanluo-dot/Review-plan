import AppKit
import CoreGraphics
import CoreText
import PDFKit
import StudyStore
import Testing

extension NativeSyncTests {
    /// Draw a synthetic scan without a text layer. The source pixels are
    /// counter-clockwise from the intended reading orientation. Only the PDF
    /// rotation metadata turns them into a wide horizontal line for Vision.
    @Test func classroomRotatedScanKeepsBothEdgesAndRejectsAReplacedOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Synthetic.pdf")
        let context = try #require(
            CGContext(
                data: nil, width: 240, height: 1500, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 1500))
        context.translateBy(x: 240, y: 0)
        context.rotate(by: .pi / 2)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 84, weight: .bold), .foregroundColor: NSColor.black,
        ]
        for (word, offset) in [("ALGEBRA", 50), ("GRAPH", 1120)] {
            let text = NSAttributedString(string: word, attributes: attributes)
            context.textPosition = CGPoint(x: offset, y: 90)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        let bitmap = try #require(context.makeImage())
        let scan = NSImage(cgImage: bitmap, size: NSSize(width: 240, height: 1500))
        let page = try #require(PDFPage(image: scan))
        page.rotation = 90
        let document = PDFDocument()
        document.insert(page, at: 0)
        try #require(document.write(to: destination))
        let saved = try #require(PDFDocument(url: destination)?.page(at: 0))
        #expect(saved.rotation == 90)
        #expect((saved.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let input = try LearningMediaImport.prepare(destination)
        let result = try await Task.detached { try NativeStudyImport.read(input) }.value
        #expect(result.kind == .pdf)
        let line = try #require(result.passages.first)
        #expect(line.page == 1)
        #expect(line.text.localizedCaseInsensitiveContains("algebra"))
        #expect(line.text.localizedCaseInsensitiveContains("graph"))
        try Data("Replaced".utf8).write(to: destination, options: .atomic)
        #expect(throws: (any Error).self) { try NativeStudyImport.read(input) }
    }
}
