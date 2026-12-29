import Foundation

struct MathPosition: Equatable, Sendable {
    var line = 1
    var column = 1
    var fence: MarkdownFence?
}

/// A fence can span many display sections. Track it in the source position so
/// splitting a large code example never runs its embedded LaTeX accidentally.
struct MarkdownFence: Equatable, Sendable {
    let marker: Character
    let length: Int

    static func consume(_ line: Substring, active: inout MarkdownFence?) -> Bool {
        var token = line
        for _ in 0..<3 where token.first == " " { token = token.dropFirst() }
        guard let marker = token.first, marker == "\u{60}" || marker == "~" else { return false }
        let count = token.prefix(while: { $0 == marker }).count
        guard count >= 3 else { return false }
        if let open = active {
            guard marker == open.marker, count >= open.length,
                token.dropFirst(count).prefix(while: { !$0.isNewline }).allSatisfy(\.isWhitespace)
            else { return false }
            active = nil
        } else {
            active = MarkdownFence(marker: marker, length: count)
        }
        return true
    }
}

/// A single pass through Markdown. Keep ordinary text verbatim so it can still
/// be rendered by the native Markdown reader or recovered without a round trip.
struct MathDocument {
    enum Run: Equatable, Sendable {
        case text(String)
        case formula(MathFormula, source: String, display: Bool)
        case plot(FunctionPlot, source: String)
        case failure(MathDiagnostic)

        var source: String {
            switch self {
            case .text(let text): return text
            case .formula(_, let source, _), .plot(_, let source): return source
            case .failure(let error): return error.source
            }
        }
    }

    let runs: [Run]
    let origin: MathPosition

    init(_ markdown: String, origin: MathPosition = .init()) {
        self.origin = origin
        guard Self.mayContainMath(markdown) else {
            runs = markdown.isEmpty ? [] : [.text(markdown)]
            return
        }
        var scanner = MathScanner(markdown, origin: origin)
        var start = markdown.startIndex
        var collected: [Run] = []
        while scanner.current != nil {
            guard let span = scanner.advanceToken() else { continue }
            if start < span.range.lowerBound {
                collected.append(.text(String(markdown[start..<span.range.lowerBound])))
            }
            collected.append(span.resolve(in: markdown))
            start = span.range.upperBound
        }
        if start < scanner.cursor { collected.append(.text(String(markdown[start..<scanner.cursor]))) }
        runs = collected
    }

    /// Validation needs no rendered paragraphs. Stream expressions through
    /// the same scanner, releasing each tree instead of retaining a whole book.
    static func diagnostics(_ markdown: String) -> [MathDiagnostic] {
        guard mayContainMath(markdown) else { return [] }
        var scanner = MathScanner(markdown)
        var issues: [MathDiagnostic] = []
        while scanner.current != nil {
            if let span = scanner.advanceToken(), case .failure(let issue) = span.resolve(in: markdown) {
                issues.append(issue)
            }
        }
        return issues
    }

    private static func mayContainMath(_ text: String) -> Bool {
        text.utf8.contains(36) || text.utf8.contains(92)
    }
}

/// No expression is parsed while locating safe boundaries in a long lecture.
/// The ranges always index the scanner's exact, unmodified string.
struct MathSpan {
    let range: Range<String.Index>
    let body: Range<String.Index>
    let display: Bool
    let position: MathPosition
    let missingEnd: String?

    func resolve(in text: String) -> MathDocument.Run {
        let raw = String(text[range])
        if let missingEnd {
            let amount = text[body]
            if missingEnd == "$", amount.first?.isNumber == true,
                amount.allSatisfy({ $0.isNumber || "., ".contains($0) })
            {
                return .text(raw)
            }
            return .failure(
                MathDiagnostic(
                    line: position.line, column: position.column, message: "缺少结束标记 " + missingEnd, source: raw
                ))
        }
        do {
            let inner = String(text[body])
            if display, inner.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("\\plot{") {
                let plot = try FunctionPlot(source: inner)
                guard plot.curves.contains(where: \.style.visible) else {
                    throw RealFailure.syntax(1, "独立函数图至少需要一条可见曲线")
                }
                return .plot(plot, source: raw)
            }
            return .formula(try MathSyntax.parse(inner), source: raw, display: display)
        } catch let failure as MathDiagnostic {
            return .failure(
                MathDiagnostic(
                    line: position.line + failure.line - 1,
                    column: failure.column + (failure.line == 1 ? position.column - 1 : 0),
                    message: failure.message,
                    source: raw
                ))
        } catch {
            return .failure(
                MathDiagnostic(
                    line: position.line, column: position.column, message: error.localizedDescription, source: raw
                ))
        }
    }
}

struct MathScanner {
    private let text: String
    private(set) var cursor: String.Index
    private(set) var position: MathPosition

    private let cancellable: Bool
    private var remainingBeforeCheck = 2048

    init(_ text: String, origin: MathPosition = .init(), cancellable: Bool = false) {
        self.text = text
        self.cancellable = cancellable
        cursor = text.startIndex
        position = origin
    }

    var current: Character? { cursor < text.endIndex ? text[cursor] : nil }

    private mutating func advance(_ count: Int = 1) {
        for _ in 0..<count where cursor < text.endIndex {
            if text[cursor].isNewline { position.line += 1; position.column = 1 } else { position.column += 1 }
            text.formIndex(after: &cursor)
            if cancellable {
                remainingBeforeCheck -= 1
                if remainingBeforeCheck == 0 {
                    remainingBeforeCheck = 2048
                    if Task.isCancelled { cursor = text.endIndex; return }
                }
            }
        }
    }

    /// Most transcript lines contain no control syntax. Advance their UTF-8
    /// bytes directly, preserving the same grapheme-based origin on the next
    /// line. For non-LF line separators and unusual controls take the normal path.
    private mutating func skipPlainLine() -> Bool {
        let bytes = text.utf8
        for i in bytes[cursor...].prefix(16_384).indices {
            switch bytes[i] {
            case 10:
                cursor = bytes.index(after: i)
                position.line += 1
                return true
            case 11, 12, 13, 36, 92, 96, 126, 0xC2, 0xE2:
                return false
            default: break
            }
        }
        return false
    }

    /// Advance by one safe unit (including a complete formula, escape, code
    /// span or link destination). Ordinary text needs no allocation.
    mutating func advanceToken() -> MathSpan? {
        if position.column == 1 {
            if skipPlainLine() { return nil }
            if MarkdownFence.consume(text[cursor...], active: &position.fence) {
                while let ch = current {
                    advance()
                    if ch.isNewline { break }
                }
                return nil
            }
        }
        guard let ch = current else { return nil }
        if position.fence != nil { advance(); return nil }
        switch ch {
        case "\u{60}": skipInlineCode(ch)
        case "]" where text[cursor...].hasPrefix("]("): skipDestination()
        case "$":
            let display = text[cursor...].hasPrefix("$$")
            return expression(endingWith: display ? "$$" : "$", display: display)
        case "\\":
            if text[cursor...].hasPrefix("\\(") { return expression(endingWith: "\\)", display: false) }
            if text[cursor...].hasPrefix("\\[") { return expression(endingWith: "\\]", display: true) }
            advance(2)
        default: advance()
        }
        return nil
    }

    private mutating func skipInlineCode(_ marker: Character) {
        var length = 0
        while current == marker { advance(); length += 1 }
        while let ch = current, !ch.isNewline {
            if ch == marker {
                var count = 0
                while current == marker { advance(); count += 1 }
                if count == length { return }
            } else {
                advance()
            }
        }
    }

    private mutating func skipDestination() {
        advance(2)
        var nested = 0
        while let ch = current, !ch.isNewline {
            advance()
            if ch == "\\" { advance() }
            if ch == "(" { nested += 1 }
            if ch == ")" {
                if nested == 0 { return }
                nested -= 1
            }
        }
    }

    private mutating func expression(endingWith end: String, display: Bool) -> MathSpan {
        let start = cursor
        let startPosition = position
        advance(end.count)
        let body = cursor
        let bodyPosition = position
        // Unclosed delimiters stop at a line (inline) or a paragraph boundary
        // (display), so subsequent paragraphs remain readable.
        while let ch = current {
            if ch.isNewline && (!display || position.column == 1) { break }
            if ch == end.first, text[cursor...].hasPrefix(end) {
                let content = body..<cursor
                advance(end.count)
                return MathSpan(
                    range: start..<cursor, body: content, display: display,
                    position: bodyPosition, missingEnd: nil)
            }
            advance()
            if ch == "\\", current?.isNewline == false { advance() }
        }
        return MathSpan(
            range: start..<cursor, body: body..<cursor, display: display,
            position: startPosition, missingEnd: end)
    }
}
