import Foundation

/// Isolate display equations and preserve inline runs within their paragraph.
/// Formatting is applied only after math has been extracted so Markdown never
/// consumes a subscript, a backslash, or the contents of an invalid expression.
struct ReadingParagraph {
    enum Kind: Equatable {
        case body, heading(Int), quote, list, code, display
    }

    var kind: Kind = .body
    var runs: [MathDocument.Run] = []

    static func make(_ document: MathDocument) -> [ReadingParagraph] {
        var result: [ReadingParagraph] = []
        var current = ReadingParagraph()
        var fence: (mark: Character, length: Int)?

        func flush() {
            defer { current = ReadingParagraph() }
            if case .text(let first) = current.runs.first {
                let trimmed = first.drop(while: { $0 == " " })
                if let mark = trimmed.first, mark == "\u{60}" || mark == "~", first.count - trimmed.count <= 3 {
                    let count = trimmed.prefix(while: { $0 == mark }).count
                    if let active = fence, active.mark == mark, count >= active.length,
                       trimmed.dropFirst(count).allSatisfy(\.isWhitespace) {
                        fence = nil
                        return
                    }
                    if fence == nil && count >= 3 { fence = (mark, count); return }
                }
                if fence == nil {
                    let heading = first.prefix(while: { $0 == "#" }).count
                    if (1...6).contains(heading), first.dropFirst(heading).first == " " {
                        current.kind = .heading(heading)
                        current.runs[0] = .text(String(first.dropFirst(heading + 1)))
                    } else if first.hasPrefix("> ") {
                        current.kind = .quote
                        current.runs[0] = .text(String(first.dropFirst(2)))
                    } else if ["- ", "* ", "+ "].contains(String(first.prefix(2))) {
                        current.kind = .list
                        current.runs[0] = .text("•  " + first.dropFirst(2))
                    }
                }
            }
            if fence != nil { current.kind = .code }
            result.append(current)
        }

        for run in document.runs {
            switch run {
            case .text(let text):
                for (i, part) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                    if i > 0 { flush() }
                    if !part.isEmpty {
                        if current.kind == .display { flush() }
                        current.runs.append(.text(String(part)))
                    }
                }
            case .formula(_, _, true):
                if !current.runs.isEmpty { flush() }
                current.kind = .display
                current.runs.append(run)
            case .formula, .failure:
                if current.kind == .display { flush() }
                current.runs.append(run)
            }
        }
        if !current.runs.isEmpty { flush() }
        return result
    }
}
