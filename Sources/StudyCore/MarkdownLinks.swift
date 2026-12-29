import Foundation

extension Markdown {
    /// Record only local inline link destinations, never literal examples in
    /// source code. Both loose-file rebasing and managed validation use this scanner.
    public static func localTargets(in source: String) throws -> [NSRange] {
        guard source.utf8.contains(0x5D), source.contains("](") else { return [] }
        let string = source as NSString
        let regex = try NSRegularExpression(pattern: #"\[[^\]\r\n]*\]\(([^)\r\n]*)\)"#)
        var targets = [NSRange]()
        var fence: (character: UInt16, count: Int)?
        var offset = 0
        while offset < string.length {
            try Task.checkCancellation()
            var end = 0
            var contentEnd = 0
            string.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            defer { offset = end }
            var cursor = offset
            while cursor < contentEnd, [32, 9].contains(string.character(at: cursor)) { cursor += 1 }
            guard cursor < contentEnd else { continue }
            let marker = string.character(at: cursor)
            if marker == 96 || marker == 126 {
                let start = cursor
                while cursor < contentEnd, string.character(at: cursor) == marker { cursor += 1 }
                let count = cursor - start
                if let active = fence, active.character == marker, count >= active.count {
                    let rest = string.substring(with: NSRange(location: cursor, length: contentEnd - cursor))
                    if rest.trimmingCharacters(in: .whitespaces).isEmpty { fence = nil }
                    continue
                } else if count >= 3 && fence == nil {
                    fence = (marker, count)
                    continue
                }
            }
            guard fence == nil else { continue }
            let line = NSRange(location: offset, length: contentEnd - offset)
            let matches = regex.matches(in: source, range: line)
            if matches.isEmpty { continue }
            var inline = 0
            cursor = offset
            for hit in matches {
                while cursor < hit.range.location {
                    let char = string.character(at: cursor)
                    if char == 92 {
                        cursor += 2
                    } else if char == 96 {
                        let start = cursor
                        while cursor < contentEnd, string.character(at: cursor) == 96 { cursor += 1 }
                        let run = cursor - start
                        if inline == 0 { inline = run } else if inline == run { inline = 0 }
                    } else {
                        cursor += 1
                    }
                }
                guard inline == 0, cursor == hit.range.location else { continue }
                let range = hit.range(at: 1)
                let value = string.substring(with: range).lowercased()
                if value.hasPrefix("https://") || value.hasPrefix("http://") || value.hasPrefix("#") { continue }
                targets.append(range)
            }
        }
        return targets
    }
}
