#if os(macOS)
import AppKit

extension NSAttributedString.Key {
    /// Empty for generated diagnostics, the exact original spelling for equations.
    static let mathSource = Self("ReviewPlan.MathSource")
}

/// Builds one selectable TextKit document per study block. The caller owns
/// link handling. No file is loaded while interpreting or drawing Markdown.
@MainActor
final class ReadingPage {
    private let size: CGFloat
    private let images = FormulaImage()
    private let linksEnabled: Bool
    private let previewHeight: CGFloat?
    private(set) var links: [String: String] = [:]
    struct Column {
        let range: NSRange
        let style: NSParagraphStyle
        let minimum: CGFloat
    }
    private var paragraphMinimum: CGFloat = 0
    private(set) var columns: [Column] = []
    private(set) var widestFormula: CGFloat = 0
    let attributed = NSMutableAttributedString(string: "")

    init(
        markdown: String, size: CGFloat, linksEnabled: Bool, origin: MathPosition = .init(),
        previewHeight: CGFloat? = nil
    ) {
        self.previewHeight = previewHeight
        self.size = MathStyle(size: size, display: false).em
        self.linksEnabled = linksEnabled
        let paragraphs = ReadingParagraph.make(MathDocument(markdown, origin: origin))
        for (i, paragraph) in paragraphs.enumerated() {
            let start = attributed.length
            paragraphMinimum = 0
            append(paragraph)
            widestFormula = max(widestFormula, paragraphMinimum)
            if i < paragraphs.count - 1 {
                let height = paragraph.runs.isEmpty ? self.size * 0.48 : self.size
                attributed.append(
                    NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: height)]))
            }
            let style = NSMutableParagraphStyle()
            style.lineSpacing = self.size * 0.22
            switch paragraph.kind {
            case .display:
                style.alignment = .center
                style.paragraphSpacingBefore = self.size * 0.32
                style.paragraphSpacing = self.size * 0.32
            case .heading:
                style.paragraphSpacing = self.size * 0.28
            case .quote:
                style.firstLineHeadIndent = self.size
                style.headIndent = self.size
            case .list:
                style.headIndent = self.size
            default: break
            }
            let range = NSRange(location: start, length: attributed.length - start)
            attributed.addAttribute(.paragraphStyle, value: style, range: range)
            columns.append(Column(range: range, style: style, minimum: paragraphMinimum))
        }
    }

    private func append(_ paragraph: ReadingParagraph) {
        let em: CGFloat
        let heading: Bool
        if case .heading(let level) = paragraph.kind {
            em = size * max(1.04, 1.68 - CGFloat(level) * 0.13)
            heading = true
        } else {
            em = size
            heading = false
        }
        if paragraph.kind == .code {
            let code = paragraph.runs.map(\.source).joined()
            attributed.append(NSAttributedString(string: code, attributes: attributes(em, .code)))
            return
        }
        // Formulas can sit inside emphasis. Parse the whole line once, with
        // collision-free markers, then restore each attachment in source order.
        var marker = "\u{E000}"
        if paragraph.runs.contains(where: { $0.source.contains(marker) }) {
            marker = "\u{E000}" + UUID().uuidString + "\u{E001}"
        }
        var inserts: [MathDocument.Run] = []
        var raw = ""
        for run in paragraph.runs {
            if case .text(let value) = run { raw += value } else { raw += marker; inserts.append(run) }
        }
        guard !raw.isEmpty else { return }
        let targets = linksEnabled ? originalLinks(in: raw) : [:]
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = try? AttributedString(markdown: raw, options: options)
        // When syntax consumed a marker (e.g. a malformed link), preserve the
        // entire text literally and still show every formula and diagnostic.
        let formatted: AttributedString
        if let parsed,
            inserts.isEmpty || String(parsed.characters).components(separatedBy: marker).count == inserts.count + 1
        {
            formatted = parsed
        } else {
            formatted = AttributedString(raw)
        }

        var index = 0
        for run in formatted.runs {
            let text = String(formatted.characters[run.range])
            var intent = run.inlinePresentationIntent ?? []
            if heading { intent.insert(.stronglyEmphasized) }
            var attrs = attributes(em, intent)
            if paragraph.kind == .quote { attrs[.foregroundColor] = NSColor.secondaryLabelColor }
            if let url = run.link ?? run.imageURL, let target = targets[url.relativeString] {
                let key = "review-link-\(links.count)"
                links[key] = target
                attrs[.link] = key
                attrs[.toolTip] = target
            }
            for (part, segment) in text.components(separatedBy: marker).enumerated() {
                if part > 0 && index < inserts.count {
                    append(inserts[index], size: em)
                    index += 1
                }
                if !segment.isEmpty {
                    attributed.append(NSAttributedString(string: segment, attributes: attrs))
                }
            }
        }
    }

    private func attributes(_ em: CGFloat, _ intent: InlinePresentationIntent) -> [NSAttributedString.Key: Any] {
        let weight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .semibold : .regular
        var font =
            intent.contains(.code)
            ? NSFont.monospacedSystemFont(ofSize: em * 0.92, weight: weight)
            : NSFont.systemFont(ofSize: em, weight: weight)
        if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        var result: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        if intent.contains(.strikethrough) { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return result
    }

    private func append(_ run: MathDocument.Run, size em: CGFloat) {
        switch run {
        case .formula(let formula, let source, let display):
            let attachment = images.attachment(formula, size: em * (display ? 1.13 : 1), display: display)
            insert(attachment, source: source, size: em)
        case .plot(let plot, let source):
            do {
                let image = try PlotRenderer.attachment(plot, size: em, previewHeight: previewHeight)
                insert(image.cell, source: source, size: em)
                // Let TextKit wrap long expressions and paginate them as
                // actual Unicode text. Copying the complete item emits the
                // single original plot instruction, with no generated labels.
                for caption in image.captions {
                    attributed.append(
                        NSAttributedString(
                            string: "\n" + caption,
                            attributes: [
                                .font: NSFont.monospacedSystemFont(ofSize: max(11, em * 0.82), weight: .regular),
                                .foregroundColor: NSColor.secondaryLabelColor, .mathSource: "",
                            ]))
                }
            } catch {
                // A drawing failure must keep the complete item copyable.
                attributed.append(NSAttributedString(string: source, attributes: attributes(em, .code)))
            }
        case .failure(let error):
            let location = error.errorDescription ?? error.message
            attributed.append(
                NSAttributedString(
                    string: "⚠︎ \(location)  ",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: em * 0.9, weight: .medium),
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .mathSource: "",
                    ]))
            attributed.append(NSAttributedString(string: error.source, attributes: attributes(em, .code)))
        case .text: break
        }
    }

    private func insert(_ attachment: NSTextAttachment, source: String, size em: CGFloat) {
        paragraphMinimum = max(paragraphMinimum, attachment.bounds.width + 2 * em)
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttributes(
            [.mathSource: source, .toolTip: source, .font: NSFont.systemFont(ofSize: em)],
            range: NSRange(location: 0, length: string.length))
        attributed.append(string)
    }

    /// Only permit an explicit Markdown target. Reject auto-detected URLs and
    /// give the caller the *original* relative path, before URL normalization.
    private func originalLinks(in text: String) -> [String: String] {
        guard text.contains("](") else { return [:] }
        var result: [String: String] = [:]
        for suffix in text.components(separatedBy: "](").dropFirst() {
            guard let end = suffix.firstIndex(of: ")") else { continue }
            let raw = String(suffix[..<end])
            if let url = URL(string: raw) { result[url.relativeString] = raw }
        }
        return result
    }
}
#endif
