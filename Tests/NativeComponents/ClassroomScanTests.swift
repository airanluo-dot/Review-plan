import AppKit
import CoreGraphics
import CoreText
import ImageIO
import PDFKit
import StudyCore
import Testing
import UniformTypeIdentifiers
import Vision

@testable import StudyStore

extension NativeSyncTests {
    /// Draw a synthetic scan without a text layer. The source pixels are
    /// counter-clockwise from the intended reading orientation. Only the PDF
    /// rotation metadata turns them into a wide horizontal line for Vision.
    private func makeRotatedScan(in directory: URL) throws -> URL {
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
        return destination
    }

    // This check is separate from the hosted geometry check. It must pass
    // the public application import path without any replacement OCR engine.
    @Test(.enabled(if: !HostedPixelReader.available,
        "Apple Vision recognition must be verified on a native Mac, not inferred from hosted offline pixels."))
    func classroomNativeVisionRecognizesRotatedScan() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = try makeRotatedScan(in: directory)
        let input = try LearningMediaImport.prepare(destination)
        let result = try await Task.detached { try NativeStudyImport.read(input) }.value
        try verifyRotatedScan(result)
        print("NATIVE_PDF_SCAN shippingVision=true")
    }

    @Test func classroomRotatedScanKeepsBothEdgesAndRejectsAReplacedOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = try makeRotatedScan(in: directory)
        let input = try LearningMediaImport.prepare(destination)
        let result = try await Task.detached {
            try NativeStudyImport.read(input, recognizeScan: { image in
                do {
                    let text = try NativeStudyImport.recognize(image)
                    print("NATIVE_PDF_SCAN vision=native")
                    return text
                } catch {
                    try Task.checkCancellation()
                    let cause = error as NSError
                    // The error originates solely from the native recognition
                    // call above, not from PDF geometry, import, or collection.
                    // Framework errors may bridge through Core ML or Swift
                    // error domains rather than VNErrorDomain.
                    print("NATIVE_PDF_SCAN nativeFailureDomain=\(cause.domain) code=\(cause.code)")
                    guard HostedPixelReader.available, !(error is ContentError),
                        let folder = ProcessInfo.processInfo.environment["REVIEWPLAN_COMPONENT_EVIDENCE"]
                    else { throw error }
                    // This runs only for a synthetic scan on hosted CI.
                    // Require both original words from actual rendered
                    // pixels, not hard-coded labels or the PDF text layer.
                    let url = URL(fileURLWithPath: folder).appendingPathComponent(
                        "classroom-rotated-scan-\(UUID().uuidString).png")
                    let writer = try #require(CGImageDestinationCreateWithURL(
                        url as CFURL, UTType.png.identifier as CFString, 1, nil))
                    CGImageDestinationAddImage(writer, image, nil)
                    try #require(CGImageDestinationFinalize(writer))
                    let text = try HostedPixelReader.read(url)
                    print("NATIVE_PDF_SCAN vision=unavailable offlinePixels=true code=\(cause.code)")
                    return text
                }
            })
        }.value
        try verifyRotatedScan(result)
        try Data("Replaced".utf8).write(to: destination, options: .atomic)
        #expect(throws: (any Error).self) { try NativeStudyImport.read(input) }
    }
    private func verifyRotatedScan(_ result: ParsedStudyText) throws {
        #expect(result.kind == .pdf)
        let line = try #require(result.passages.first)
        #expect(line.page == 1)
        #expect(line.text.localizedCaseInsensitiveContains("algebra"))
        #expect(line.text.localizedCaseInsensitiveContains("graph"))
    }
}
