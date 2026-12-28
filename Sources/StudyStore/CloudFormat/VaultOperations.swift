import Foundation
import StudyCore

/// Private records refer to content UUIDs. A deleted note and a deleted
/// bookmark on that same UUID must not delete the underlying study object.
struct VaultSubject: Hashable, Sendable {
    static let kinds: Set<String> = [
        "course", "unit", "lesson", "module", "block", "attachment", "personal-entry", "board", "review-event",
    ]
    let kind: String
    let id: UUID
    let scope: String?

    init(kind: String, id: UUID, scope: String? = nil) {
        self.kind = kind
        self.id = id
        self.scope = scope ?? (kind == "personal-entry" ? "entries" : kind == "board" ? "boards" : nil)
    }

    var key: String { "\(kind)/\(id.uuidString.lowercased())/\(scope ?? "")" }

    static func state(_ category: String, id: UUID) -> Self {
        .init(kind: category == "boards" ? "board" : "personal-entry", id: id, scope: category)
    }
}

private struct VaultOperation {
    var subject: VaultSubject
    var vaultId: UUID
    var baseCommit: String
    var parentId: UUID?

    init(_ json: inout VaultFields) throws {
        try json.version()
        vaultId = try json.uuid("vaultId")
        let kind = try json.string("entityKind")
        guard VaultSubject.kinds.contains(kind) else { throw VaultWire.error("entityKind") }
        let id = try json.uuid("entityId")
        let category = json["stateCategory"] != nil ? try json.string("stateCategory") : nil
        if let category {
            guard
                (kind == "board" && category == "boards")
                    || (kind == "personal-entry" && ["entries", "time-overrides", "positions"].contains(category))
            else { throw VaultWire.error("stateCategory") }
        }
        subject = .init(kind: kind, id: id, scope: category)
        baseCommit = try json.oid("baseCommit")
        if json["parentId"] != nil { parentId = try json.uuid("parentId") }
        guard parentId != id else { throw VaultWire.error("parentId") }
    }

    static func fields(vaultId: UUID, subject: VaultSubject, baseCommit: String, parentId: UUID?) -> VaultFields {
        var result: VaultFields = [
            "schemaVersion": .number(1), "vaultId": .uuid(vaultId), "entityKind": .text(subject.kind),
            "entityId": .uuid(subject.id), "baseCommit": .text(baseCommit),
        ]
        result["parentId"] = parentId.map(VaultValue.uuid)
        result["stateCategory"] = subject.scope.map(VaultValue.text)
        return result
    }
}

public struct VaultTombstone: VaultRecord, Identifiable {
    public let schemaVersion = 1
    public let vaultId: UUID
    public let entityId: UUID
    public let entityKind: String
    public let baseCommit: String
    public let parentId: UUID?
    public let deletionId: UUID
    public let deletedAt: String?
    public let stateCategory: String?
    public let additional: [String: VaultValue]
    public var id: UUID { deletionId }

    var subject: VaultSubject { .init(kind: entityKind, id: entityId, scope: stateCategory) }

    public init(
        vaultId: UUID, entityId: UUID, entityKind: String, baseCommit: String, parentId: UUID? = nil,
        deletionId: UUID = UUID(), deletedAt: String? = nil, stateCategory: String? = nil,
        additional: [String: VaultValue] = [:]
    ) {
        self.vaultId = vaultId
        self.entityId = entityId
        self.entityKind = entityKind
        self.baseCommit = baseCommit
        self.parentId = parentId
        self.deletionId = deletionId
        self.deletedAt = deletedAt
        self.stateCategory = stateCategory
        self.additional = additional
    }

    public init(fields: VaultFields) throws {
        var json = fields
        let operation = try VaultOperation(&json)
        self.init(
            vaultId: operation.vaultId, entityId: operation.subject.id, entityKind: operation.subject.kind,
            baseCommit: operation.baseCommit, parentId: operation.parentId, deletionId: try json.uuid("deletionId"),
            deletedAt: try json.date("deletedAt"), stateCategory: operation.subject.scope, additional: json)
    }

    public var fields: VaultFields {
        var result = VaultOperation.fields(
            vaultId: vaultId, subject: subject, baseCommit: baseCommit, parentId: parentId)
        result["deletionId"] = .uuid(deletionId)
        result["deletedAt"] = deletedAt.map(VaultValue.text)
        return VaultWire.combine(additional, result)
    }

    public func path(in manifest: VaultManifest) -> String {
        "\(manifest.syncRoot)/tombstones/\(entityKind)/\(entityId.uuidString.lowercased())/\(deletionId.uuidString.lowercased()).json"
    }
}

public struct VaultRestore: VaultRecord, Identifiable {
    public let schemaVersion = 1
    public let vaultId: UUID
    public let entityId: UUID
    public let entityKind: String
    public let baseCommit: String
    public let parentId: UUID?
    public let restoreId: UUID
    public let restoresDeletionId: UUID
    public let restoredAt: String?
    public let stateCategory: String?
    public let additional: [String: VaultValue]
    public var id: UUID { restoreId }

    var subject: VaultSubject { .init(kind: entityKind, id: entityId, scope: stateCategory) }

    public init(
        vaultId: UUID, entityId: UUID, entityKind: String, baseCommit: String, parentId: UUID? = nil,
        restoreId: UUID = UUID(), restoresDeletionId: UUID, restoredAt: String? = nil, stateCategory: String? = nil,
        additional: [String: VaultValue] = [:]
    ) {
        self.vaultId = vaultId
        self.entityId = entityId
        self.entityKind = entityKind
        self.baseCommit = baseCommit
        self.parentId = parentId
        self.restoreId = restoreId
        self.restoresDeletionId = restoresDeletionId
        self.restoredAt = restoredAt
        self.stateCategory = stateCategory
        self.additional = additional
    }

    public init(fields: VaultFields) throws {
        var json = fields
        let operation = try VaultOperation(&json)
        self.init(
            vaultId: operation.vaultId, entityId: operation.subject.id, entityKind: operation.subject.kind,
            baseCommit: operation.baseCommit, parentId: operation.parentId, restoreId: try json.uuid("restoreId"),
            restoresDeletionId: try json.uuid("restoresDeletionId"), restoredAt: try json.date("restoredAt"),
            stateCategory: operation.subject.scope, additional: json)
    }

    public var fields: VaultFields {
        var result = VaultOperation.fields(
            vaultId: vaultId, subject: subject, baseCommit: baseCommit, parentId: parentId)
        result["restoreId"] = .uuid(restoreId)
        result["restoresDeletionId"] = .uuid(restoresDeletionId)
        result["restoredAt"] = restoredAt.map(VaultValue.text)
        return VaultWire.combine(additional, result)
    }

    public func path(in manifest: VaultManifest) -> String {
        "\(manifest.syncRoot)/restores/\(entityKind)/\(entityId.uuidString.lowercased())/\(restoreId.uuidString.lowercased()).json"
    }
}

public struct VaultSourceEntry: VaultRecord {
    public let originalPath: String
    public let claimedRelativePath: String
    public let gitBlobOid: String
    /// Always the Git blob length, even when that blob is a pointer.
    public let byteLength: Int64
    public let additional: [String: VaultValue]
    public var blob: VaultBlob { VaultBlob(oid: gitBlobOid, size: byteLength) }

    public init(originalPath: String, claimedRelativePath: String, gitBlobOid: String, byteLength: Int64) {
        self.originalPath = originalPath
        self.claimedRelativePath = claimedRelativePath
        self.gitBlobOid = gitBlobOid
        self.byteLength = byteLength
        additional = [:]
    }

    public init(fields: VaultFields) throws {
        var json = fields
        originalPath = try json.string("originalPath")
        claimedRelativePath = try json.string("claimedRelativePath")
        gitBlobOid = try json.oid("gitBlobOid")
        byteLength = try json.nonnegative("byteLength")
        additional = json
        try ContentPath.validate(originalPath)
        try ContentPath.validate(claimedRelativePath)
        guard claimedRelativePath.hasPrefix("original/") else { throw VaultWire.error("claimedRelativePath") }
    }

    public var fields: VaultFields {
        VaultWire.combine(
            additional,
            [
                "originalPath": .text(originalPath), "claimedRelativePath": .text(claimedRelativePath),
                "gitBlobOid": .text(gitBlobOid), "byteLength": .number(Decimal(byteLength)),
            ])
    }
}

public struct VaultIntakeMapping: VaultRecord {
    public let sourceRelativePath: String
    public let entityId: UUID
    public let entityKind: String
    public let additional: [String: VaultValue]

    public init(sourceRelativePath: String, entityId: UUID, entityKind: String) {
        self.sourceRelativePath = sourceRelativePath
        self.entityId = entityId
        self.entityKind = entityKind
        additional = [:]
    }

    public init(fields: VaultFields) throws {
        var json = fields
        sourceRelativePath = try json.string("sourceRelativePath")
        try ContentPath.validate(sourceRelativePath)
        entityId = try json.uuid("entityId")
        entityKind = try json.string("entityKind")
        guard VaultSubject.kinds.contains(entityKind) else { throw VaultWire.error("entityKind") }
        additional = json
    }

    public var fields: VaultFields {
        VaultWire.combine(
            additional,
            [
                "sourceRelativePath": .text(sourceRelativePath), "entityId": .uuid(entityId),
                "entityKind": .text(entityKind),
            ])
    }
}

public struct VaultIntake: VaultRecord, Identifiable {
    public let schemaVersion = 1
    public let vaultId: UUID
    public let intakeId: UUID
    public let status: String
    public let sourceCommit: String
    public let sourceEntries: [VaultSourceEntry]
    public let promotionId: UUID?
    public let entityMap: [VaultIntakeMapping]
    public let additional: [String: VaultValue]
    public var id: UUID { intakeId }

    public init(
        vaultId: UUID, intakeId: UUID, status: String, sourceCommit: String, sourceEntries: [VaultSourceEntry],
        promotionId: UUID? = nil, entityMap: [VaultIntakeMapping] = [], additional: [String: VaultValue] = [:]
    ) {
        self.vaultId = vaultId
        self.intakeId = intakeId
        self.status = status
        self.sourceCommit = sourceCommit
        self.sourceEntries = sourceEntries
        self.promotionId = promotionId
        self.entityMap = entityMap
        self.additional = additional
    }

    public init(fields: VaultFields) throws {
        var json = fields
        try json.version()
        vaultId = try json.uuid("vaultId")
        intakeId = try json.uuid("intakeId")
        status = try json.string("status")
        sourceCommit = try json.oid("sourceCommit")
        var originals = Set<String>()
        var claimed = Set<String>()
        sourceEntries = try json.array("sourceEntries").map {
            guard case .object(let fields) = $0 else { throw VaultWire.error("sourceEntries") }
            let entry = try VaultSourceEntry(fields: fields)
            guard originals.insert(ContentPath.key(entry.originalPath)).inserted,
                claimed.insert(ContentPath.key(entry.claimedRelativePath)).inserted
            else { throw VaultWire.error("sourceEntries") }
            return entry
        }
        guard !sourceEntries.isEmpty else { throw VaultWire.error("sourceEntries") }
        switch status {
        case "claimed":
            guard json["promotionId"] == nil, json["entityMap"] == nil else { throw VaultWire.error("status") }
            promotionId = nil
            entityMap = []
        case "consumed":
            promotionId = try json.uuid("promotionId")
            var mapped = Set<String>()
            var targets = Set<UUID>()
            let sources = Set(sourceEntries.map(\.claimedRelativePath))
            entityMap = try json.array("entityMap").map {
                guard case .object(let fields) = $0 else { throw VaultWire.error("entityMap") }
                let mapping = try VaultIntakeMapping(fields: fields)
                guard sources.contains(mapping.sourceRelativePath), targets.insert(mapping.entityId).inserted
                else { throw VaultWire.error("entityMap") }
                mapped.insert(mapping.sourceRelativePath)
                return mapping
            }
            guard mapped == sources else { throw VaultWire.error("entityMap") }
        default: throw VaultWire.error("status")
        }
        additional = json
    }

    public var fields: VaultFields {
        var result = VaultWire.combine(
            additional,
            [
                "schemaVersion": .number(1), "vaultId": .uuid(vaultId), "intakeId": .uuid(intakeId),
                "status": .text(status), "sourceCommit": .text(sourceCommit),
                "sourceEntries": .array(sourceEntries.map { .object($0.fields) }),
            ])
        result["promotionId"] = promotionId.map(VaultValue.uuid)
        if !entityMap.isEmpty { result["entityMap"] = .array(entityMap.map { .object($0.fields) }) }
        return result
    }

    public func path(in manifest: VaultManifest) -> String {
        status == "claimed"
            ? "\(manifest.inboxRoot)/\(intakeId.uuidString.lowercased())/intake.json"
            : "\(manifest.syncRoot)/intake/\(intakeId.uuidString.lowercased()).json"
    }

    public func sourcePath(_ entry: VaultSourceEntry, in manifest: VaultManifest) -> String {
        "\(manifest.inboxRoot)/\(intakeId.uuidString.lowercased())/\(entry.claimedRelativePath)"
    }
}
