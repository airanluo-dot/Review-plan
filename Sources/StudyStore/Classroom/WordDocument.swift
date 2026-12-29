import Foundation
import StudyCore

#if canImport(FoundationXML)
import FoundationXML
#endif
#if os(Linux)
import CZlib
#else
import Compression
#endif

/// Reads only word/document.xml from a single-volume Office Open XML archive.
/// Never extracts paths or follows relationships, linked images or templates.
enum WordDocument {
    static let invalid = ContentError("DOCX", "无法安全读取正文。请检查文件是否损坏、加密或超出容量。")
    static let maxXML = 32 << 20

    static func paragraphs(_ data: Data) throws -> [StudyPassage] {
        let xml = try body(in: data)
        try Task.checkCancellation()
        guard let utf8 = String(data: xml, encoding: .utf8), !utf8.contains("\0"),
            !utf8.contains("<!DOCTYPE"), !utf8.contains("<!ENTITY")
        else { throw invalid }
        let parser = XMLParser(data: xml)
        let delegate = WordText()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let valid = parser.parse()
        try Task.checkCancellation()
        if let error = delegate.failure { throw error }
        guard valid, parser.parserError == nil, !delegate.rows.isEmpty else { throw invalid }
        return delegate.rows
    }

    /// Read ordinary ZIP central-directory sizes. Reject ZIP64 sentinel
    /// values, ambiguous duplicate bodies, inconsistent headers and truncation.
    private static func body(in data: Data) throws -> Data {
        guard (22...(128 << 20)).contains(data.count) else { throw invalid }
        let bytes = data.startIndex == 0 ? data : Data(data)
        func uint(_ offset: Int, _ length: Int) -> Int {
            var result = 0
            for i in 0..<length { result |= Int(bytes[offset + i]) << (8 * i) }
            return result
        }
        func word(_ offset: Int) -> Int { uint(offset, 2) }
        func long(_ offset: Int) -> Int { uint(offset, 4) }
        let first = max(0, bytes.count - 65_557)
        guard
            let footer = stride(from: bytes.count - 22, through: first, by: -1).first(where: {
                bytes[$0] == 0x50 && long($0) == 0x06054b50 && $0 + 22 + word($0 + 20) == bytes.count
            }), long(footer + 4) == 0, word(footer + 8) == word(footer + 10),
            (1...20_000).contains(word(footer + 10))
        else { throw invalid }
        let central = long(footer + 16)
        guard central + long(footer + 12) == footer else { throw invalid }
        let name = Data("word/document.xml".utf8)
        var position = central
        var result: Data?
        for _ in 0..<word(footer + 10) {
            try Task.checkCancellation()
            guard position + 46 <= footer, long(position) == 0x02014b50 else { throw invalid }
            let nameEnd = position + 46 + word(position + 28)
            let next = nameEnd + word(position + 30) + word(position + 32)
            guard next <= footer else { throw invalid }
            defer { position = next }
            guard bytes[(position + 46)..<nameEnd] == name else { continue }
            let offset = long(position + 42)
            let flags = word(position + 8)
            let method = word(position + 10)
            let compressed = long(position + 20)
            let length = long(position + 24)
            guard result == nil, flags & 0x2041 == 0, word(position + 34) == 0,
                (1...maxXML).contains(length), compressed > 0, compressed <= maxXML,
                offset + 30 <= central, long(offset) == 0x04034b50, word(offset + 6) == flags,
                word(offset + 8) == method
            else { throw invalid }
            let end = offset + 30 + word(offset + 26)
            let start = end + word(offset + 28)
            guard start + compressed <= central, bytes[(offset + 30)..<end] == name else { throw invalid }
            if flags & 8 == 0 {
                guard long(offset + 14) == long(position + 16), long(offset + 18) == compressed,
                    long(offset + 22) == length
                else { throw invalid }
            } else {
                // A streaming ZIP may defer sizes to a signed or unsigned
                // descriptor. A missing descriptor is not a complete record.
                let descriptor = start + compressed
                func matches(at positionOfCRC: Int) -> Bool {
                    positionOfCRC + 12 <= central && long(positionOfCRC) == long(position + 16)
                        && long(positionOfCRC + 4) == compressed && long(positionOfCRC + 8) == length
                }
                let signature = descriptor + 4 <= central && long(descriptor) == 0x08074b50
                guard matches(at: descriptor) || (signature && matches(at: descriptor + 4)) else {
                    throw invalid
                }
            }
            let content = bytes[start..<(start + compressed)]
            let xml: Data
            switch method {
            case 0 where length == compressed: xml = Data(content)
            case 8: xml = try inflate(content, length: length)
            default: throw invalid
            }
            guard try checksum(xml) == UInt32(long(position + 16)) else { throw invalid }
            result = xml
        }
        guard position == footer, let result else { throw invalid }
        return result
    }

    private static func inflate(_ bytes: Data, length: Int) throws -> Data {
        // One extra byte distinguishes an exact fit from output truncated to
        // the declared size on platforms using the system Compression framework.
        var result = Data(count: length + 1)
        let ok = result.withUnsafeMutableBytes { destination in
            bytes.withUnsafeBytes { source -> Bool in
                guard let dest = destination.bindMemory(to: UInt8.self).baseAddress,
                    let src = source.bindMemory(to: UInt8.self).baseAddress
                else { return false }
                #if os(Linux)
                return reviewplan_inflate(src, UInt32(source.count), dest, UInt32(length)) != 0
                #else
                return compression_decode_buffer(dest, length + 1, src, source.count, nil, COMPRESSION_ZLIB)
                    == length
                #endif
            }
        }
        guard ok else { throw invalid }
        result.removeLast()
        return result
    }

    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? (value >> 1) ^ 0xedb88320 : value >> 1 }
        return value
    }

    private static func checksum(_ bytes: Data) throws -> UInt32 {
        var value = UInt32.max
        for (index, byte) in bytes.enumerated() {
            if index & 0xffff == 0 { try Task.checkCancellation() }
            value = table[Int(UInt8(truncatingIfNeeded: value) ^ byte)] ^ (value >> 8)
        }
        return ~value
    }
}

private final class WordText: NSObject, XMLParserDelegate {
    private static let namespaces = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://purl.oclc.org/ooxml/wordprocessingml/main",
    ]
    private static let compatibility = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    private struct Run {
        let depth: Int
        var text = ""
    }
    private struct Paragraph {
        let depth: Int
        var text = ""
        var run: Run?
    }

    private var collector = StudyPassageCollector()
    private var paragraphs = [Paragraph]()
    private var depth = 0
    private var skipUntil: Int?
    private var textDepth: Int?
    private var hasDocument = false
    private var inBody = false
    private var sawBody = false
    private(set) var failure: Error?
    var rows: [StudyPassage] { collector.passages }

    private func stop(_ parser: XMLParser, _ error: Error = WordDocument.invalid) {
        if failure == nil { failure = error }
        parser.abortParsing()
    }

    private func append(_ value: String, parser: XMLParser) {
        guard let index = paragraphs.indices.last, paragraphs[index].run != nil else { return }
        let existing = paragraphs[index].text.utf8.count + (paragraphs[index].run?.text.utf8.count ?? 0)
        guard value.utf8.count <= ContentPath.maxText - existing, !Task.isCancelled else {
            stop(parser)
            return
        }
        paragraphs[index].run?.text.append(value)
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI uri: String?,
        qualifiedName: String?, attributes: [String: String] = [:]
    ) {
        depth += 1
        guard depth <= 96, !Task.isCancelled else { stop(parser); return }
        guard skipUntil == nil else { return }
        // No optional Office extension namespaces are interpreted. Use the
        // standard Fallback once, never concatenate Choice and Fallback.
        if uri == Self.compatibility && name == "Choice" {
            skipUntil = depth
            return
        }
        guard Self.namespaces.contains(uri ?? "") else { return }
        if depth == 1 && name == "document" { hasDocument = true; return }
        if hasDocument && depth == 2 && name == "body" {
            guard !sawBody else { stop(parser); return }
            inBody = true
            sawBody = true
            return
        }
        guard inBody else { return }
        if ["del", "moveFrom", "rPrChange", "pPrChange"].contains(name) {
            skipUntil = depth
            return
        }
        if name == "p" {
            paragraphs.append(Paragraph(depth: depth))
            return
        }
        guard let index = paragraphs.indices.last else { return }
        if name == "r" {
            guard paragraphs[index].run == nil else { stop(parser); return }
            paragraphs[index].run = Run(depth: depth)
            return
        }
        guard let runDepth = paragraphs[index].run?.depth else { return }
        if name == "vanish" || name == "webHidden" {
            // With namespaces enabled, Foundation may preserve the qualified
            // attribute name or provide only its local name. Presence without
            // a value means on. Suppress the entire run, including earlier text.
            let values = attributes.filter { $0.key == "val" || $0.key.hasSuffix(":val") }
            if values.count != 1 || !values.values.allSatisfy({ ["0", "off", "false"].contains($0.lowercased()) }) {
                paragraphs[index].run = nil
                textDepth = nil
                skipUntil = runDepth
            }
            return
        }
        guard depth == runDepth + 1 else { return }
        switch name {
        case "t": textDepth = depth
        case "tab": append("\t", parser: parser)
        case "br", "cr": append("\n", parser: parser)
        case "noBreakHyphen": append("‑", parser: parser)
        case "softHyphen": append("\u{00ad}", parser: parser)
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if textDepth == depth, skipUntil == nil { append(string, parser: parser) }
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        guard textDepth == depth, skipUntil == nil else { return }
        guard let value = String(data: block, encoding: .utf8) else { stop(parser); return }
        append(value, parser: parser)
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI uri: String?, qualifiedName: String?
    ) {
        defer { depth -= 1 }
        if let skipped = skipUntil {
            if depth == skipped { skipUntil = nil }
            return
        }
        guard Self.namespaces.contains(uri ?? ""), inBody else { return }
        if name == "body", depth == 2 { inBody = false; return }
        guard let index = paragraphs.indices.last else { return }
        if name == "t", textDepth == depth { textDepth = nil }
        if name == "r", let run = paragraphs[index].run, run.depth == depth {
            paragraphs[index].text.append(run.text)
            paragraphs[index].run = nil
        }
        if name == "p", paragraphs[index].depth == depth {
            let text = paragraphs.removeLast().text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                do { try collector.append(.init(text: text)) } catch { stop(parser, error) }
            }
        }
    }
}
