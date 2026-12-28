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

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.favorite == rhs.favorite && lhs.mastery == rhs.mastery && lhs.note.utf8.elementsEqual(rhs.note.utf8)
    }

    private enum CodingKeys: String, CodingKey { case favorite, mastery, note }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.favorite) { favorite = try fields.decode(Bool.self, forKey: .favorite) }
        if fields.contains(.mastery) { mastery = try fields.decode(Mastery.self, forKey: .mastery) }
        if fields.contains(.note) { note = try fields.decode(String.self, forKey: .note) }
    }
}

public struct ReadingPosition: Codable, Equatable, Sendable {
    public var lesson: UUID
    public var module: UUID?
    public var block: UUID?
    public var canvas: Bool
    public var anchor: UUID?
    /// Relative alignment inside an oversized block, independent of title, file path and font size.
    public var fraction: Double?

    private enum CodingKeys: String, CodingKey { case lesson, module, block, canvas, anchor, fraction }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        lesson = try fields.decode(UUID.self, forKey: .lesson)
        module = try fields.decodeIfPresent(UUID.self, forKey: .module)
        block = try fields.decodeIfPresent(UUID.self, forKey: .block)
        canvas = fields.contains(.canvas) ? try fields.decode(Bool.self, forKey: .canvas) : false
        anchor = try fields.decodeIfPresent(UUID.self, forKey: .anchor)
        fraction = try fields.decodeIfPresent(Double.self, forKey: .fraction)
    }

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
    var files: [String: String]
    var archive: TrashArchive? = nil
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
    public internal(set) var reviewEvents = [UUID: VaultReviewEvent]()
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
    // The old time key identifies a lesson/path, not an attachment. Keep an
    // override behind the absent UUID so a replacement cannot inherit it.
    var detachedAttachmentTimes: [UUID: Date]?

    mutating func detachTime(of original: CloudAsset) throws {
        guard let date = eventTimes?.removeValue(forKey: original.key) else { return }
        if eventTimes?.isEmpty == true { eventTimes = nil }
        try retainDetachedTime(date, for: original.id)
    }

    mutating func retainDetachedTime(_ date: Date, for id: UUID) throws {
        guard EventClock.valid(date), detachedAttachmentTimes?[id].map({ $0 == date }) ?? true else {
            throw ContentError("个人时间", "同一附件编号有两份不同的时间，请先核对原件。")
        }
        if detachedAttachmentTimes == nil { detachedAttachmentTimes = [:] }
        detachedAttachmentTimes?[id] = date
    }

    mutating func reattachTime(of original: CloudAsset) throws {
        guard let date = detachedAttachmentTimes?.removeValue(forKey: original.id) else { return }
        if detachedAttachmentTimes?.isEmpty == true { detachedAttachmentTimes = nil }
        guard eventTimes?[original.key].map({ $0 == date }) ?? true else {
            throw ContentError("个人时间", "恢复位置已有另一份时间记录。请先核对文件和记录。")
        }
        if eventTimes == nil { eventTimes = [:] }
        eventTimes?[original.key] = date
    }
    // Persist only associations that carry private data. Keep tombstones after removal.
    var roles: [UUID: String]?
    // Tied to their original local records, never eligible for cloud projection.
    var localExtensions = [PersonalFieldOwner: VaultFields]()

    mutating func observe(_ id: UUID?, as role: String?) throws {
        guard let id, let role else { return }
        guard reviewEvents[id] == nil else {
            throw ContentError("复习记录", "这个编号已用于复习事件，不能再分配给资料。")
        }
        if let prior = roles?[id], prior != role {
            throw ContentError(id.uuidString, "此 UUID 已用于不同类型，私人记录没有合并。请核对资料。")
        }
        if roles == nil { roles = [:] }
        roles?[id] = role
    }

    func checkRoles(in catalog: Catalog) throws {
        if let id = reviewEvents.keys.first(where: { catalog.roles[$0] != nil }) {
            throw ContentError(id.uuidString, "复习事件编号与资料编号重复，已保留原来的记录。")
        }
        if let id = detachedAttachmentTimes?.keys.first(where: { catalog.roles[$0] != nil }) {
            throw ContentError(id.uuidString, "这个 UUID 已有附件的个人时间，不能重新用于课程或文档。")
        }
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

    public init(from decoder: Decoder) throws {
        self.init()
        try readLocalArchive(decoder)
    }

    public func encode(to encoder: Encoder) throws {
        try writeLocalArchive(encoder)
    }

    static func decode(_ data: Data?) throws -> Self {
        guard let data else { return Personal() }
        guard data.count <= ContentPath.maxFile else {
            throw ContentError("personal.json", "个人数据过大，已保留原文件。")
        }
        // Local profiles can contain more records than one portable JSON
        // shard. Bound by the existing archive byte limit and reject duplicate
        // JSON keys or numbers too precise for lossless re-encoding.
        do { try VaultWire.checkedJSON(data, maximumValues: data.count) } catch {
            throw ContentError("personal.json", "个人记录有重复字段、数值超出精度或格式损坏。已保留原文件。")
        }
        do { return try JSONDecoder().decode(Personal.self, from: data) } catch let issue as ContentError {
            throw issue
        } catch { throw ContentError("personal.json", "个人记录字段格式不兼容，已停止覆盖。请核对原文件或升级 ReviewPlan。") }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= ContentPath.maxFile else { throw ContentError("personal.json", "个人数据过大，原版本保留") }
        return data
    }
}
