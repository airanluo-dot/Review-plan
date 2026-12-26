import Foundation

/// Ephemeral view slices, never persisted as content identities. Boundaries
/// are chosen on the same scanner as validation, without parsing, measuring
/// or retaining syntax trees for offscreen equations.
struct ReadingSection: Identifiable, Sendable {
    let id: Int
    let position: MathPosition
    let markdown: String

    static func requiresPaging(_ markdown: String) -> Bool {
        if markdown.utf8.count > 12_288 { return true }
        // A short but unusually dense exercise can still contain hundreds of
        // expressions. Avoid constructing all those attachments in one frame.
        var delimiters = 0
        for byte in markdown.utf8 where byte == 36 || byte == 92 {
            delimiters += 1
            if delimiters > 128 { return true }
        }
        return false
    }

    static func plan(_ input: String) throws -> [Self] {
        try Task.checkCancellation()
        var markdown = input
        markdown.makeContiguousUTF8()
        var scanner = MathScanner(markdown, cancellable: true)
        var start = markdown.startIndex
        var origin = scanner.position
        var formulas = 0
        var sections: [ReadingSection] = []

        func flush() {
            guard start < scanner.cursor else { return }
            sections.append(
                ReadingSection(
                    id: sections.count, position: origin, markdown: String(markdown[start..<scanner.cursor])))
            start = scanner.cursor
            origin = scanner.position
            formulas = 0
        }

        while let token = scanner.current {
            let formula = scanner.advanceToken()
            if formula != nil { formulas += 1 }
            let bytes = markdown.utf8.distance(from: start, to: scanner.cursor)
            let completeLine = scanner.position.column == 1
            let lines = scanner.position.line - origin.line
            // Prefer a paragraph break. A long single line may instead wrap at
            // a full token. A formula or escape remains atomic. The source
            // position carries the current Markdown fence into the next section.
            if (completeLine && (lines >= 48 || bytes >= 8192 || formulas >= 32))
                || (bytes >= 12_288 && (formula != nil || token.isWhitespace || token.isPunctuation))
                || bytes >= 16_384 || formulas >= 64
            {
                try Task.checkCancellation()
                flush()
            }
        }
        try Task.checkCancellation()
        flush()
        return sections
    }
}
