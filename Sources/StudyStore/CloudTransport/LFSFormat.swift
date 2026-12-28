import Foundation
import StudyCore

/// Git blob IDs and Git LFS IDs have distinct wire formats. Accept only the
/// canonical v1 pointer. Unsupported extensions need a parser that preserves them.
public struct LFSPointer: Hashable, Codable, Sendable {
    public let oid: String
    public let size: Int64

    public init(oid: String, size: Int64) throws {
        guard GitBlobHash.valid(oid, length: 64), size >= 0 else {
            throw CloudTransportError.invalidPointer
        }
        self.oid = oid
        self.size = size
    }

    public init(data: Data) throws {
        guard data.count < 1024, let string = String(data: data, encoding: .utf8) else {
            throw CloudTransportError.invalidPointer
        }
        let lines = string.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 4, lines[0] == "version https://git-lfs.github.com/spec/v1",
            lines[1].hasPrefix("oid sha256:"), lines[2].hasPrefix("size "),
            let size = Int64(lines[2].dropFirst(5))
        else { throw CloudTransportError.invalidPointer }
        try self.init(oid: String(lines[1].dropFirst(11)), size: size)
        guard self.data == data else { throw CloudTransportError.invalidPointer }
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            oid: fields.decode(String.self, forKey: .oid),
            size: fields.decode(Int64.self, forKey: .size))
    }

    public var data: Data {
        Data("version https://git-lfs.github.com/spec/v1\noid sha256:\(oid)\nsize \(size)\n".utf8)
    }
}

public enum LFSAttributes {
    private static let start = "# ReviewPlan LFS v1 begin "
    private static let end = "# ReviewPlan LFS v1 end"
    private static let suffix = " filter=lfs diff=lfs merge=lfs -text"

    /// Replace only a checked block. All other bytes (including CRLF and any
    /// missing final newline) survive a round trip. An edited block is a conflict.
    public static func merging(_ existing: Data?, paths: [String]) throws -> Data {
        let original = existing ?? Data()
        guard original.count <= ContentPath.maxText,
            let text = String(data: original, encoding: .utf8), !text.utf8.contains(0)
        else { throw CloudTransportError.attributesConflict }
        var outside = original
        if text.contains(start) || text.contains(end) {
            let bytes = Array(original)
            let lines = bytes.split(separator: 10, omittingEmptySubsequences: false)
            let starts = lines.indices.filter { lines[$0].starts(with: start.utf8) }
            let ends = lines.indices.filter { lines[$0].elementsEqual(end.utf8) }
            guard starts.count == 1, ends.count == 1,
                let first = starts.first, let last = ends.first, first + 1 < last
            else { throw CloudTransportError.attributesConflict }
            let signature = String(decoding: lines[first].dropFirst(start.utf8.count), as: UTF8.self)
            let body = Data(bytes[lines[first + 1].startIndex..<lines[last].startIndex])
            let separatorAdded = signature.hasPrefix("+")
            guard signature == (separatorAdded ? "+" : "") + Digest.of(body),
                ((first + 1)..<last).allSatisfy({ index in
                    lines[index].starts(with: "\"/".utf8)
                        && lines[index].suffix(suffix.utf8.count).elementsEqual(suffix.utf8)
                })
            else { throw CloudTransportError.attributesConflict }
            let lower =
                lines[first].startIndex
                - (separatorAdded && last + 2 == lines.count && lines.last?.isEmpty == true ? 1 : 0)
            let upper = min(lines[last].endIndex + 1, bytes.count)
            guard lower >= 0 else { throw CloudTransportError.attributesConflict }
            outside = Data(bytes.prefix(lower)) + Data(bytes.dropFirst(upper))
        }
        guard !paths.isEmpty else { return outside }

        var keys = Set<String>()
        var rules = Data()
        for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            try ContentPath.validate(path)
            guard keys.insert(ContentPath.key(path)).inserted else { throw CloudTransportError.attributesConflict }
            // C-style quoting is parsed first, then Git's wildcard matcher.
            // Two backslashes in the serialized pattern leave one for wildmatch.
            var pattern = "\"/"
            for scalar in path.unicodeScalars {
                if "*?[]".unicodeScalars.contains(scalar) { pattern += "\\\\" }
                if scalar == "\"" { pattern += "\\" }
                pattern.unicodeScalars.append(scalar)
            }
            pattern += "\"" + suffix + "\n"
            rules.append(contentsOf: pattern.utf8)
            guard rules.count <= ContentPath.maxText else { throw CloudTransportError.capacity }
        }
        let appendNewline = !outside.isEmpty && outside.last != 10
        if appendNewline { outside.append(10) }
        outside.append(contentsOf: (start + (appendNewline ? "+" : "") + Digest.of(rules) + "\n").utf8)
        outside.append(rules)
        outside.append(contentsOf: (end + "\n").utf8)
        guard outside.count <= ContentPath.maxText else { throw CloudTransportError.capacity }
        return outside
    }
}
