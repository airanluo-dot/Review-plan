#if os(macOS)
import AppKit

/// Print the same TextKit runs as the reader, including native formula cells.
/// The caller supplies only public text and original names, never a user profile.
@MainActor
public enum ReadingPDF {
    public struct Section {
        public let title: String
        public let blocks: [String]
        public init(title: String, blocks: [String]) {
            self.title = title
            self.blocks = blocks
        }
    }

    public static func render(title: String, sections: [Section], originals: [String]) throws -> Data {
        let bytes = NSMutableData()
        var paper = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let sink = CGDataConsumer(data: bytes as CFMutableData),
            let context = CGContext(consumer: sink, mediaBox: &paper, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let writer = Writer(context: context, paper: paper)
        var problem: Error?
        // Resolve semantic colors against paper even in a dark window.
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            writer.nextPage()
            defer { writer.finish() }
            do {
                writer.heading(title, size: 25)
                for section in sections {
                    writer.heading(section.title, size: 18)
                    for block in section.blocks {
                        for slice in try ReadingSection.plan(block) {
                            try Task.checkCancellation()
                            autoreleasepool {
                                let page = ReadingPage(
                                    markdown: slice.markdown, size: 13,
                                    linksEnabled: false, origin: slice.position)
                                writer.draw(page.attributed)
                            }
                        }
                        writer.y += 8
                    }
                }
                if !originals.isEmpty {
                    writer.heading("附件清单", size: 18)
                    writer.plain("PDF 仅列出文件名。需要原件时，请从 Mac 另行分享资料包。")
                    for name in originals { writer.plain("•  " + name) }
                }
            } catch { problem = error }
        }
        if let problem { throw problem }
        return bytes as Data
    }

    @MainActor private final class Writer {
        let context: CGContext
        let paper: CGRect
        let margin: CGFloat = 44
        var width: CGFloat { paper.width - 2 * margin }
        var y: CGFloat = 0
        var number = 0

        init(context: CGContext, paper: CGRect) {
            self.context = context
            self.paper = paper
        }

        func nextPage() {
            if number > 0 { endPage() }
            number += 1
            context.beginPDFPage(nil)
            context.saveGState()
            context.setFillColor(NSColor.white.cgColor)
            context.fill(paper)
            context.translateBy(x: 0, y: paper.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let footer = "ReviewPlan   ·   只读副本，不会同步更改                                     第 \(number) 页"
            (footer as NSString).draw(
                at: CGPoint(x: margin, y: paper.height - 32),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 10),
                    .foregroundColor: NSColor.darkGray,
                ])
            y = margin
        }

        private func endPage() {
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
            context.endPDFPage()
        }

        func finish() {
            endPage()
            context.closePDF()
        }

        func heading(_ text: String, size: CGFloat) {
            if y + size * 3.5 > paper.height - margin { nextPage() }
            y += 6
            draw(
                NSAttributedString(
                    string: text,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.black,
                    ]))
            y += 8
        }

        func plain(_ text: String) {
            draw(
                NSAttributedString(
                    string: text,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black,
                    ]))
            y += 4
        }

        func draw(_ text: NSAttributedString) {
            let storage = NSTextStorage(attributedString: text)
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            // Walk complete line fragments. A large equation stays intact and
            // scales independently of the surrounding paragraphs.
            var index = 0
            while index < manager.numberOfGlyphs {
                var range = NSRange()
                let rect = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
                let used = manager.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil)
                let height = max(1, rect.height, used.height)
                let scale = min(1, width / max(width, used.width), (paper.height - 2 * margin) / height)
                if y + height * scale > paper.height - margin { nextPage() }
                context.saveGState()
                context.translateBy(x: margin, y: y)
                context.scaleBy(x: scale, y: scale)
                let offset = CGPoint(x: -min(0, used.minX), y: -rect.minY)
                manager.drawGlyphs(forGlyphRange: range, at: offset)
                context.restoreGState()
                y += height * scale
                index = max(index + 1, NSMaxRange(range))
            }
        }
    }
}
#endif
