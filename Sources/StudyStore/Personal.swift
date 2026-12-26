import Foundation
import StudyCore

public enum Mastery: String, CaseIterable, Codable, Sendable {
    case fresh = "未学习", learning = "复习中", mastered = "已掌握"
}

public struct ProgressEntry: Codable, Equatable, Sendable {
    public var favorite = false
    public var mastery: Mastery = .fresh
    public var note = ""
    public init() {}
}

public struct ReadingPosition: Codable, Equatable, Sendable {
    public var lesson: UUID
    public var module: UUID?
    public var block: UUID?
    public var canvas: Bool
    public var anchor: UUID?
    /// Relative alignment inside an oversized block, independent of title, file path and font size.
    public var fraction: Double?
    public init(
        lesson: UUID, module: UUID? = nil, block: UUID? = nil, canvas: Bool = false, anchor: UUID? = nil,
        fraction: Double? = nil
    ) {
        self.lesson = lesson
        self.module = module
        self.block = block
        self.canvas = canvas
        self.anchor = anchor
        self.fraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }
}

struct FileVersion: Codable, Equatable, Sendable {
    let path: String
    let digest: String
}

struct Baseline: Codable, Equatable, Sendable {
    let revision: String
    var entries: [String: FileVersion]
}

public struct TrashEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let lesson: UUID
    public let title: String
    public let date: Date
    let directory: String
    let files: [String: String]
}

public struct BoardCopy: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let lesson: UUID
    public let saved: Date
    public let data: Data
}

public struct Personal: Codable, Equatable, Sendable {
    public internal(set) var version = 1
    public internal(set) var entries = [UUID: ProgressEntry]()
    public internal(set) var boards = [UUID: Data]()
    var alternatives: [BoardCopy]?
    public var boardCopies: [BoardCopy] { alternatives ?? [] }
    public internal(set) var positions = [UUID: ReadingPosition]()
    public internal(set) var recent = [UUID]()
    public internal(set) var trash = [TrashEntry]()
    var sources = [String: Baseline]()
    var imports = [String: [UUID]]()
    // Keys follow Catalog.filesByIdentity and survive deletion and renaming.
    var eventTimes: [String: Date]?
    // Persist only associations that carry private data. Keep tombstones after removal.
    var roles: [UUID: String]?

    mutating func observe(_ id: UUID?, as role: String?) throws {
        guard let id, let role else { return }
        if let prior = roles?[id], prior != role {
            throw ContentError(id.uuidString, "此 UUID 已用于不同类型，私人记录没有合并。请核对资料。")
        }
        if roles == nil { roles = [:] }
        roles?[id] = role
    }

    func checkRoles(in catalog: Catalog) throws {
        for (id, expected) in roles ?? [:] {
            if let current = catalog.roles[id], current != expected {
                throw ContentError(catalog.identities[id] ?? id.uuidString, "已有学习记录的 UUID 被用于不同层级。私人记录已保留，请恢复原 ID。")
            }
        }
    }

    public init() {}
    public func entry(_ id: UUID) -> ProgressEntry { entries[id] ?? ProgressEntry() }
    public func revision(for source: String) -> String? { sources[source]?.revision }
    public var last: ReadingPosition? { recent.first.flatMap { positions[$0] } }

    static func decode(_ data: Data?) throws -> Self {
        guard let data else { return Personal() }
        struct Schema: Decodable { let version: Int }
        let decoder = JSONDecoder()
        let version = try decoder.decode(Schema.self, from: data).version
        if version == 0 || version == 1 {
            let keys: Set<String> =
                version == 0
                ? ["version", "entries"]
                : [
                    "version", "entries", "boards", "positions", "recent", "trash", "sources", "imports", "roles",
                    "alternatives", "eventTimes",
                ]
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                Set(json.keys).isSubset(of: keys)
            else {
                throw ContentError("personal.json", "存在未知的私人数据字段，已停止写入以保留原文")
            }
        }
        switch version {
        case 0:
            // v0 stored only per-item progress. Decode to a copy; the next write preserves the old bytes.
            struct Legacy: Decodable { let entries: [UUID: ProgressEntry] }
            var state = Personal()
            state.entries = try decoder.decode(Legacy.self, from: data).entries
            return state
        case 1:
            let result = try decoder.decode(Personal.self, from: data)
            for (key, date) in result.eventTimes ?? [:] {
                guard EventClock.valid(date) else { throw ContentError("personal.json", "私人日期无效") }
                if key.hasPrefix("module:"), UUID(uuidString: String(key.dropFirst(7))) != nil { continue }
                let parts = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
                guard key.hasPrefix("asset:"), parts.count == 2, parts[1].hasPrefix("附件/"),
                    UUID(uuidString: String(parts[0].dropFirst(6))) != nil
                else {
                    throw ContentError("personal.json", "私人日期的资料身份无效")
                }
                try ContentPath.validate(String(parts[1]))
            }
            for item in result.trash {
                try ContentPath.validate(item.directory)
                guard item.directory.components(separatedBy: "/").count == 3 else {
                    throw ContentError(item.directory, "恢复路径无效")
                }
                for path in item.files.keys {
                    try ContentPath.validate(path)
                    guard path.hasPrefix(item.directory + "/") else { throw ContentError(path, "回收站记录越界") }
                }
            }
            return result
        default:
            throw ContentError("personal.json", "个人数据版本过新。原文件已保留，请升级 Review plan。")
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= ContentPath.maxFile else { throw ContentError("personal.json", "个人数据过大，原版本保留") }
        return data
    }
}
