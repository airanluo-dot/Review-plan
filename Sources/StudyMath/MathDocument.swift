import Foundation

/// A single pass through Markdown. Keep ordinary text verbatim so it can still
/// be rendered by the native Markdown reader or recovered without a round trip.
struct MathDocument {
    enum Run: Equatable {
        case text(String)
        case formula(MathFormula, source: String, display: Bool)
        case failure(MathDiagnostic)

        var source: String {
            switch self {
            case .text(let text): return text
            case .formula(_, let source, _): return source
            case .failure(let error): return error.source
            }
        }
    }

    let runs: [Run]

    init(_ markdown: String) {
        var scanner = Scanner(markdown)
        runs = scanner.scan()
    }

    private struct Scanner {
        let text: String
        var cursor: String.Index
        var line = 1
        var column = 1

        init(_ text: String) {
            self.text = text
            cursor = text.startIndex
        }

        private var current: Character? { cursor < text.endIndex ? text[cursor] : nil }

        private mutating func advance(_ count: Int = 1) {
            for _ in 0..<count where cursor < text.endIndex {
                if text[cursor].isNewline { line += 1; column = 1 } else { column += 1 }
                text.formIndex(after: &cursor)
            }
        }

        mutating func scan() -> [Run] {
            var result: [Run] = []
            var start = cursor
            while let ch = current {
                if ch == "\u{60}" || (ch == "~" && column <= 4 && text[cursor...].hasPrefix("~~~")) {
                    skipCode(ch)
                } else if ch == "]", text[cursor...].hasPrefix("](") {
                    skipDestination()
                } else if ch == "$" || ch == "\\" {
                    let end: String
                    let display: Bool
                    if ch == "$" {
                        display = text[cursor...].hasPrefix("$$")
                        end = display ? "$$" : "$"
                    } else if text[cursor...].hasPrefix("\\(") {
                        display = false
                        end = "\\)"
                    } else if text[cursor...].hasPrefix("\\[") {
                        display = true
                        end = "\\]"
                    } else {
                        advance(2)
                        continue
                    }
                    if start < cursor { result.append(.text(String(text[start..<cursor]))) }
                    result.append(expression(endingWith: end, display: display))
                    start = cursor
                } else {
                    advance()
                }
            }
            if start < cursor { result.append(.text(String(text[start...]))) }
            return result
        }

        private mutating func skipCode(_ marker: Character) {
            let atStart = column <= 4
            var length = 0
            while current == marker { advance(); length += 1 }
            let fenced = atStart && length >= 3
            while let ch = current {
                if ch.isNewline && !fenced { return }
                if ch == marker {
                    let leading = column <= 4
                    var count = 0
                    while current == marker { advance(); count += 1 }
                    if fenced ? (leading && count >= length) : count == length { return }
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

        private mutating func expression(endingWith end: String, display: Bool) -> Run {
            let start = cursor
            let startLine = line, startColumn = column
            advance(end.count)
            let body = cursor
            let bodyLine = line, bodyColumn = column
            // Unclosed delimiters stop at a line (inline) or a paragraph
            // boundary (display), so subsequent paragraphs remain readable.
            while let ch = current {
                if ch.isNewline && (!display || column == 1) { break }
                if ch == end.first, text[cursor...].hasPrefix(end) {
                    let source = String(text[body..<cursor])
                    advance(end.count)
                    let raw = String(text[start..<cursor])
                    do {
                        return .formula(try MathSyntax.parse(source), source: raw, display: display)
                    } catch let failure as MathDiagnostic {
                        return .failure(MathDiagnostic(
                            line: bodyLine + failure.line - 1,
                            column: failure.column + (failure.line == 1 ? bodyColumn - 1 : 0),
                            message: failure.message,
                            source: raw
                        ))
                    } catch {
                        return .failure(MathDiagnostic(
                            line: bodyLine, column: bodyColumn, message: error.localizedDescription, source: raw
                        ))
                    }
                }
                advance(ch == "\\" ? 2 : 1)
            }
            let raw = String(text[start..<cursor])
            let amount = text[body..<cursor]
            if end == "$", amount.first?.isNumber == true,
               amount.allSatisfy({ $0.isNumber || "., ".contains($0) }) { return .text(raw) }
            return .failure(MathDiagnostic(
                line: startLine, column: startColumn, message: "缺少结束标记 " + end, source: raw
            ))
        }
    }
}
