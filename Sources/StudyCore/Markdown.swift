import Foundation

public enum Markdown {
    private struct Marker: Decodable { let id: UUID }

    public static func make(header: Header, blocks: [(UUID, String)]) throws -> String {
        var source = "<!-- module " + String(decoding: try header.encoded(), as: UTF8.self) + " -->\n"
        for (id, text) in blocks {
            source += "<!-- block {\"id\":\"\(id.uuidString.lowercased())\"} -->\n" + text + "\n\n"
        }
        return source
    }

    public static func parse(_ source: String, at path: String) throws -> StudyModule {
        guard source.utf8.count <= ContentPath.maxText, !source.utf8.contains(0) else {
            throw ContentError(path, "Markdown 过大或包含二进制数据")
        }
        let string = source as NSString
        var header: Header?
        var blocks = [StudyBlock]()
        var seen = Set<UUID>()
        var current: (id: UUID, start: Int, line: Int)?
        var offset = 0
        var line = 0
        var fence: Character?
        var fenceLength = 0

        func finish(_ end: Int) throws {
            guard let current else { return }
            var bodyEnd = end
            while bodyEnd > current.start && [10, 13].contains(string.character(at: bodyEnd - 1)) {
                bodyEnd -= 1
            }
            let range = NSRange(location: current.start, length: bodyEnd - current.start)
            // Native slicing avoids re-encoding long paragraphs. Retain the
            // NSString fallback for boundaries that split a grapheme cluster.
            let body: String
            if range.length >= 1024, let bounds = Range(range, in: source) {
                body = String(source[bounds])
            } else {
                body = string.substring(with: range)
            }
            let paths = try attachments(in: body, at: path)
            blocks.append(
                StudyBlock(id: current.id, text: body, attachments: paths, line: current.line, range: range))
        }
        while offset < string.length {
            line += 1
            var end = 0
            var contentsEnd = 0
            string.getLineStart(
                nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            defer { offset = end }
            // A body line starting with an ordinary printable ASCII character
            // cannot open a marker or a fence. Keep the original UTF-16 range
            // and avoid allocating and trimming a second copy of long prose.
            // '<', backtick and '~' always go through marker/fence handling.
            if current != nil, offset < contentsEnd {
                let first = string.character(at: offset)
                if (33...126).contains(first), first != 0x3C, first != 0x60, first != 0x7E { continue }
            }
            let raw = string.substring(with: NSRange(location: offset, length: contentsEnd - offset))
            let value = raw.trimmingCharacters(in: .whitespaces)
            if let first = value.first, first == "\u{60}" || first == "~" {
                let count = value.prefix { $0 == first }.count
                if fence == first, count >= fenceLength,
                    value.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
                {
                    fence = nil
                    continue
                } else if fence == nil && count >= 3 {
                    fence = first
                    fenceLength = count
                    continue
                }
            }
            if fence != nil { continue }
            if value.hasPrefix("<!-- module ") || value.hasPrefix("<!-- block ") {
                let isModule = value.hasPrefix("<!-- module ")
                let label = isModule ? "<!-- module " : "<!-- block "
                guard value.hasSuffix(" -->") else { throw ContentError(path, "第 \(line) 行标记不完整") }
                let data = Data(value.dropFirst(label.count).dropLast(4).utf8)
                if isModule {
                    guard header == nil, line == 1 else { throw ContentError(path, "模块头只能在首行出现一次") }
                    let decoded = try Header.read(data, at: path)
                    header = decoded
                    seen.insert(decoded.id)
                } else {
                    guard header != nil, end > contentsEnd,
                        let marker = try? JSONDecoder().decode(Marker.self, from: data),
                        seen.insert(marker.id).inserted
                    else {
                        throw ContentError(path, "第 \(line) 行的内容块 UUID 重复、损坏或标记不完整")
                    }
                    try finish(offset)
                    current = (marker.id, end, line + 1)
                }
            } else if current == nil && !value.isEmpty {
                throw ContentError(path, "第 \(line) 行缺少模块或内容块标记。散件请用导入功能。")
            }
        }
        guard fence == nil else { throw ContentError(path, "代码围栏未闭合，可能遮住后续内容块") }
        try finish(string.length)
        guard let header, !blocks.isEmpty else { throw ContentError(path, "缺少模块头或内容块") }
        return StudyModule(path: path, header: header, source: source, blocks: blocks)
    }

    public static func attachments(in body: String, at path: String) throws -> [String] {
        let substring = body as NSString
        return try localTargets(in: body).map { range in
            try ContentPath.relativeAttachment(substring.substring(with: range), module: path)
        }
    }
}
