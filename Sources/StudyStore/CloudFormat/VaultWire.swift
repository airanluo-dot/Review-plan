import Foundation
import StudyCore

/// Values of optional extensions are data, never local filenames, executable
/// instructions or a source of entitlement. Keep them on round trips.
public enum VaultValue: Sendable, Codable, Equatable, Hashable {
    case null
    case flag(Bool)
    case number(Decimal)
    case text(String)
    case array([VaultValue])
    case object([String: VaultValue])

    /// Swift String equality folds Unicode-equivalent spellings. Opaque
    /// extension data may use those exact scalars for another application's
    /// semantics. Preserve the spelling or ask instead of assuming equality.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.flag(let a), .flag(let b)): return a == b
        case (.number(let a), .number(let b)): return a == b
        case (.text(let a), .text(let b)): return a.utf8.elementsEqual(b.utf8)
        case (.array(let a), .array(let b)): return a == b
        case (.object(let a), .object(let b)):
            guard a.count == b.count else { return false }
            return a.allSatisfy { key, value in
                guard let index = b.index(forKey: key) else { return false }
                return key.utf8.elementsEqual(b[index].key.utf8) && value == b[index].value
            }
        default: return false
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(String.self) {
            self = .text(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .flag(value)
        } else if let value = try? container.decode(Decimal.self) {
            self = .number(value)
        } else if let value = try? container.decode([Self].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: Self].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .flag(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        case .array(let values): try container.encode(values)
        case .object(let values): try container.encode(values)
        }
    }

    static func uuid(_ value: UUID) -> Self { .text(value.uuidString.lowercased()) }

    var text: String? {
        guard case .text(let value) = self else { return nil }
        return value
    }
}

public typealias VaultFields = [String: VaultValue]

enum VaultWire {
    static func hex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // Only SHA-1 Git repositories are writable. LFS uses SHA-256 separately.
    static func gitOID(_ value: String) -> Bool { hex(value, length: 40) }
    static func sha256(_ value: String) -> Bool { hex(value, length: 64) }

    static func checkedJSON(_ data: Data, maximumValues: Int = 300_000) throws {
        // Bound both nesting and the number of tokens *before* decoding. Reject
        // ambiguous duplicate keys (including escaped and normalized aliases)
        // instead of relying on parser-specific first/last-key behaviour.
        try data.withUnsafeBytes { bytes in
            var scanner = WireScanner(bytes: bytes, maximumValues: maximumValues)
            try scanner.check()
        }
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func fields(_ data: Data) throws -> VaultFields {
        try checkedJSON(data)
        do { return try JSONDecoder().decode(VaultFields.self, from: data) } catch {
            throw ContentError("资料库", "JSON 对象包含无法无损保留的字段。")
        }
    }

    static func combine(_ extra: VaultFields, _ known: VaultFields) -> VaultFields {
        extra.merging(known) { _, known in known }
    }

    static func error(_ field: String) -> ContentError { ContentError(field, "资料库字段缺失、格式错误或版本不受支持。") }
}

private struct WireScanner {
    let bytes: UnsafeRawBufferPointer
    let maximumValues: Int
    var cursor = 0
    var count = 0
    var issue: ContentError { ContentError("资料库", "JSON 格式、嵌套、数字精度或字段数量超限，已停止改写。") }

    mutating func check() throws {
        try scanValue(depth: 0)
        skipSpace()
        guard cursor == bytes.count else { throw issue }
    }

    mutating func skipSpace() {
        while cursor < bytes.count {
            switch bytes[cursor] {
            case 32, 9, 10, 13: cursor += 1
            default: return
            }
        }
    }

    mutating func scanValue(depth: Int) throws {
        skipSpace()
        count += 1
        guard depth <= 40, count <= maximumValues, cursor < bytes.count else { throw issue }
        switch bytes[cursor] {
        case 34: _ = try scanString(key: false)
        case 91, 123:
            let object = bytes[cursor] == 123
            let end: UInt8 = object ? 125 : 93
            cursor += 1
            skipSpace()
            if cursor < bytes.count, bytes[cursor] == end { cursor += 1; return }
            var keys = Set<String>()
            while cursor < bytes.count {
                if object {
                    let key = try scanString(key: true)
                    guard keys.insert(key).inserted else { throw issue }
                    skipSpace()
                    guard cursor < bytes.count, bytes[cursor] == 58 else { throw issue }
                    cursor += 1
                }
                try scanValue(depth: depth + 1)
                skipSpace()
                guard cursor < bytes.count else { throw issue }
                if bytes[cursor] == end { cursor += 1; return }
                guard bytes[cursor] == 44 else { throw issue }
                cursor += 1
                skipSpace()
            }
            throw issue
        default:
            let start = cursor
            // JSONEncoder expands 1e100 to a digit followed by 100 zeros.
            // Count significant mantissa digits, excluding the exponent,
            // leading zeros, and the zero padding from a decimal expansion.
            // JSONDecoder checks the lexical grammar and representable range.
            var digits = 0, padding = 0
            var exponent = false
            token: while cursor < bytes.count {
                let byte = bytes[cursor]
                switch byte {
                case 48...57:
                    if !exponent {
                        if byte != 48 {
                            digits += padding + 1
                            padding = 0
                        } else if digits > 0 {
                            padding += 1
                        }
                    }
                case 101, 69: exponent = true
                case 45, 43, 46, 97...122: break
                default: break token
                }
                cursor += 1
                guard cursor - start <= 512, digits <= 38 else { throw issue }
            }
            guard cursor > start else { throw issue }
        }
    }

    mutating func scanString(key: Bool) throws -> String {
        guard cursor < bytes.count, bytes[cursor] == 34 else { throw issue }
        let start = cursor
        cursor += 1
        var escaped = false
        while cursor < bytes.count {
            if bytes[cursor] == 34 {
                cursor += 1
                guard key else { return "" }
                if escaped {
                    return try JSONDecoder().decode(String.self, from: Data(bytes[start..<cursor]))
                }
                return String(decoding: bytes[(start + 1)..<(cursor - 1)], as: UTF8.self)
            }
            if bytes[cursor] == 92 { escaped = true; cursor += 1 }
            cursor += 1
        }
        throw issue
    }
}

extension Dictionary where Key == String, Value == VaultValue {
    mutating func take(_ key: String) throws -> VaultValue {
        guard let value = removeValue(forKey: key) else { throw VaultWire.error(key) }
        return value
    }

    mutating func string(_ key: String, limit: Int = 960) throws -> String {
        guard case .text(let value) = try take(key), !value.isEmpty, value.unicodeScalars.count <= limit else {
            throw VaultWire.error(key)
        }
        return value
    }

    mutating func uuid(_ key: String) throws -> UUID {
        guard let id = try UUID(uuidString: string(key, limit: 36)) else { throw VaultWire.error(key) }
        return id
    }

    mutating func nonnegative(_ key: String) throws -> Int64 {
        guard case .number(let value) = try take(key), value >= 0, value <= Decimal(Int64.max) else {
            throw VaultWire.error(key)
        }
        let result = NSDecimalNumber(decimal: value).int64Value
        guard Decimal(result) == value else { throw VaultWire.error(key) }
        return result
    }

    mutating func version(_ key: String = "schemaVersion") throws {
        guard try nonnegative(key) == 1 else { throw VaultWire.error(key) }
    }

    mutating func oid(_ key: String, sha256: Bool = false) throws -> String {
        let value = try string(key)
        guard sha256 ? VaultWire.sha256(value) : VaultWire.gitOID(value) else { throw VaultWire.error(key) }
        return value
    }

    mutating func date(_ key: String) throws -> String? {
        guard self[key] != nil else { return nil }
        let value = try string(key)
        guard value.utf8.count >= 20, EventClock.parse(value) != nil else { throw VaultWire.error(key) }
        return value
    }

    mutating func array(_ key: String) throws -> [VaultValue] {
        guard case .array(let values) = try take(key) else { throw VaultWire.error(key) }
        return values
    }

    mutating func object(_ key: String) throws -> VaultFields {
        guard case .object(let values) = try take(key) else { throw VaultWire.error(key) }
        return values
    }
}

public protocol VaultRecord: Codable, Equatable, Sendable {
    init(fields: VaultFields) throws
    var fields: VaultFields { get }
}

extension VaultRecord {
    public init(from decoder: Decoder) throws {
        try self.init(fields: VaultFields(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try fields.encode(to: encoder)
    }

    public static func decode(_ data: Data) throws -> Self {
        try Self(fields: VaultWire.fields(data))
    }

    public func encoded() throws -> Data {
        let value = fields
        _ = try Self(fields: value)
        return try VaultWire.encode(value)
    }
}
