import Foundation
import StudyCore

/// Decode an RFC 4180-style UTF-8 table, with CRLF/LF/CR and an optional BOM.
/// Do not reinterpret formulas, skip rows or trim whitespace on behalf of callers.
enum DelimitedText {
    static let maximumBytes = 16 * 1024 * 1024

    static func read(
        _ data: Data, separator: UInt8 = 44, maximumColumns: Int, consume: (Int, [String]) throws -> Void
    ) throws {
        guard [9, 44].contains(separator), maximumColumns > 0, !data.isEmpty, data.count <= maximumBytes,
            !data.contains(0),
            String(data: data, encoding: .utf8) != nil
        else { throw ContentError("表格", "需要非空的 UTF-8 CSV 或 TSV，最大 16 MiB。") }
        let bytes = Array(data)
        var offset = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        var line = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            line += 1
            let invalid = ContentError("表格第 \(line) 条记录", "请检查引号、分隔符及字段数量。")
            var row: [String] = []
            while true {
                guard row.count < maximumColumns else { throw invalid }
                let field: String
                if offset < bytes.count && bytes[offset] == 34 {
                    offset += 1
                    var buffer: [UInt8] = []
                    while true {
                        guard offset < bytes.count else { throw invalid }
                        let byte = bytes[offset]
                        offset += 1
                        if byte == 34 {
                            guard offset < bytes.count && bytes[offset] == 34 else { break }
                            offset += 1
                        }
                        buffer.append(byte)
                    }
                    field = String(decoding: buffer, as: UTF8.self)
                } else {
                    let start = offset
                    while offset < bytes.count && bytes[offset] != 10 && bytes[offset] != 13
                        && bytes[offset] != separator
                    {
                        if bytes[offset] == 34 { throw invalid }
                        offset += 1
                    }
                    field = String(decoding: bytes[start..<offset], as: UTF8.self)
                }
                row.append(field)
                if offset == bytes.count { break }
                let next = bytes[offset]
                offset += 1
                if next == separator { continue }
                if next == 13 && offset < bytes.count && bytes[offset] == 10 { offset += 1 }
                guard next == 10 || next == 13 else { throw invalid }
                break
            }
            try consume(line, row)
        }
    }
}
