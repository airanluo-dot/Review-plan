import Foundation
import StudyCore

public struct VaultManifest: VaultRecord {
    public static let path = "reviewplan-vault.json"
    public static let features = ["stable-ids-v1", "tombstones-v1", "asset-registry-v1", "hydration-v1"]
    public let format = "reviewplan-vault"
    public let schemaVersion = 1
    public let contentFormatVersion = 1
    public var vaultId: UUID
    public var displayName: String
    public var contentRoot: String
    public var stateRoot: String
    public var syncRoot: String
    public var inboxRoot: String
    public var personalStatePolicy: String
    public var assetMode: String
    public var requiredFeatures: [String]
    public var additional: [String: VaultValue] = [:]

    public init(
        displayName: String, vaultId: UUID = UUID(), contentRoot: String = "content", stateRoot: String = "state",
        syncRoot: String = "sync", inboxRoot: String = "inbox",
        personalStatePolicy: String = "private-repository-only", assetMode: String = "git-lfs-hybrid",
        requiredFeatures: [String] = VaultManifest.features
    ) {
        self.vaultId = vaultId
        self.displayName = displayName
        self.contentRoot = contentRoot
        self.stateRoot = stateRoot
        self.syncRoot = syncRoot
        self.inboxRoot = inboxRoot
        self.personalStatePolicy = personalStatePolicy
        self.assetMode = assetMode
        self.requiredFeatures = requiredFeatures
    }

    public var roots: [String] { [contentRoot, stateRoot, syncRoot, inboxRoot] }

    public func manages(_ path: String) -> Bool {
        path == Self.path || path == ".gitattributes" || roots.contains { path.hasPrefix($0 + "/") }
    }

    public func registryPath(_ lessonId: UUID) -> String {
        "\(syncRoot)/assets/\(lessonId.uuidString.lowercased()).json"
    }

    public init(fields: VaultFields) throws {
        var json = fields
        guard try json.string("format") == "reviewplan-vault" else { throw VaultWire.error("format") }
        try json.version()
        try json.version("contentFormatVersion")
        vaultId = try json.uuid("vaultId")
        displayName = try json.string("displayName", limit: 200)
        contentRoot = try json.string("contentRoot")
        stateRoot = try json.string("stateRoot")
        syncRoot = try json.string("syncRoot")
        inboxRoot = try json.string("inboxRoot")
        personalStatePolicy = try json.string("personalStatePolicy")
        assetMode = try json.string("assetMode")
        requiredFeatures = try json.array("requiredFeatures").map {
            guard case .text(let value) = $0 else { throw VaultWire.error("requiredFeatures") }
            return value
        }
        additional = json
        guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            ["private-repository-only", "disabled"].contains(personalStatePolicy),
            ["git-small-files", "git-lfs-hybrid"].contains(assetMode),
            requiredFeatures.count == Self.features.count, Set(requiredFeatures) == Set(Self.features)
        else {
            throw ContentError(Self.path, "资料库需要未知能力、缺少必需功能或版本过新。不会降级写出。")
        }
        var reserved = [ContentPath.key(Self.path)]
        var names = [String: String]()
        for root in roots {
            try ContentPath.validate(root)
            var prefix = ""
            for part in root.components(separatedBy: "/") {
                let key = ContentPath.key(part)
                guard !ContentPath.ignored(key),
                    ![
                        "sources", "src", "source", "app", "tests", "uitests", "package.swift", "scripts", "script",
                        "service", "config",
                        "library", "caches", "tmp", "var", "private", "build", "dist", "git",
                    ].contains(key), !key.hasSuffix(".xcodeproj"), !key.hasSuffix(".xcworkspace")
                else { throw ContentError(root, "协议目录不能包含源码、隐藏目录或本机工作区。") }
                prefix += prefix.isEmpty ? part : "/" + part
                let folded = ContentPath.key(prefix)
                if let previous = names[folded], !previous.utf8.elementsEqual(prefix.utf8) {
                    throw ContentError(root, "不同协议目录使用了有歧义的路径写法。")
                }
                names[folded] = prefix
            }
            let key = ContentPath.key(root)
            guard !reserved.contains(where: { key == $0 || key.hasPrefix($0 + "/") || $0.hasPrefix(key + "/") })
            else { throw ContentError(root, "资料库目录不能重叠或彼此嵌套。") }
            reserved.append(key)
        }
    }

    public var fields: VaultFields {
        VaultWire.combine(
            additional,
            [
                "format": .text(format), "schemaVersion": .number(1), "vaultId": .uuid(vaultId),
                "displayName": .text(displayName), "contentRoot": .text(contentRoot),
                "contentFormatVersion": .number(1), "stateRoot": .text(stateRoot), "syncRoot": .text(syncRoot),
                "inboxRoot": .text(inboxRoot), "personalStatePolicy": .text(personalStatePolicy),
                "assetMode": .text(assetMode), "requiredFeatures": .array(requiredFeatures.map(VaultValue.text)),
            ])
    }
}

public struct VaultContentHash: VaultRecord {
    public let algorithm = "sha256"
    public var hex: String
    public var additional: [String: VaultValue] = [:]
    public init(hex: String) { self.hex = hex }

    public init(fields: VaultFields) throws {
        var json = fields
        guard try json.string("algorithm") == algorithm else { throw VaultWire.error("algorithm") }
        hex = try json.oid("hex", sha256: true)
        additional = json
    }

    public var fields: VaultFields {
        VaultWire.combine(additional, ["algorithm": .text(algorithm), "hex": .text(hex)])
    }
}

public struct VaultStorage: VaultRecord {
    public var kind: String
    public var gitBlobOid: String?
    public var lfsOid: String?
    public var additional: [String: VaultValue] = [:]

    private init(kind: String, gitBlobOid: String? = nil, lfsOid: String? = nil) {
        self.kind = kind
        self.gitBlobOid = gitBlobOid
        self.lfsOid = lfsOid
    }

    public static func git(_ oid: String? = nil) -> Self { .init(kind: "git", gitBlobOid: oid) }
    public static func lfs(_ oid: String) -> Self { .init(kind: "lfs", lfsOid: oid) }

    public init(fields: VaultFields) throws {
        var json = fields
        kind = try json.string("kind")
        switch kind {
        case "git":
            if json["gitBlobOid"] != nil { gitBlobOid = try json.oid("gitBlobOid") }
            guard json["lfsOid"] == nil else { throw VaultWire.error("lfsOid") }
        case "lfs":
            lfsOid = try json.oid("lfsOid", sha256: true)
            guard json["gitBlobOid"] == nil else { throw VaultWire.error("gitBlobOid") }
        default: throw VaultWire.error("storage.kind")
        }
        additional = json
    }

    public var fields: VaultFields {
        var result = additional
        result["kind"] = .text(kind)
        result["gitBlobOid"] = gitBlobOid.map(VaultValue.text)
        result["lfsOid"] = lfsOid.map(VaultValue.text)
        return result
    }
}

public struct VaultAttachment: VaultRecord, Identifiable {
    public var attachmentId: UUID
    public var relativePath: String
    public var byteLength: Int64
    public var mediaType: String
    public var contentHash: VaultContentHash
    public var storage: VaultStorage
    public var additional: [String: VaultValue] = [:]
    public var id: UUID { attachmentId }

    public init(
        attachmentId: UUID, relativePath: String, byteLength: Int64, mediaType: String, sha256: String,
        storage: VaultStorage
    ) {
        self.attachmentId = attachmentId
        self.relativePath = relativePath
        self.byteLength = byteLength
        self.mediaType = mediaType
        contentHash = .init(hex: sha256)
        self.storage = storage
    }

    public init(fields: VaultFields) throws {
        var json = fields
        attachmentId = try json.uuid("attachmentId")
        relativePath = try json.string("relativePath")
        byteLength = try json.nonnegative("byteLength")
        mediaType = try json.string("mediaType", limit: 255)
        contentHash = try .init(fields: json.object("contentHash"))
        storage = try .init(fields: json.object("storage"))
        additional = json
        try ContentPath.validate(relativePath)
        guard relativePath.hasPrefix("附件/"),
            !relativePath.components(separatedBy: "/").contains(where: ContentPath.ignored),
            ContentPath.attachmentTypes.contains((relativePath as NSString).pathExtension.lowercased()),
            storage.kind != "lfs" || storage.lfsOid == contentHash.hex
        else { throw ContentError(relativePath, "附件路径、类型或 LFS 原件摘要与登记信息不符。") }
    }

    public var fields: VaultFields {
        VaultWire.combine(
            additional,
            [
                "attachmentId": .uuid(attachmentId), "relativePath": .text(relativePath),
                "byteLength": .number(Decimal(byteLength)), "mediaType": .text(mediaType),
                "contentHash": .object(contentHash.fields), "storage": .object(storage.fields),
            ])
    }
}

public struct VaultRegistry: VaultRecord {
    public let schemaVersion = 1
    public var lessonId: UUID
    public var attachments: [VaultAttachment]
    public var additional: [String: VaultValue] = [:]

    public init(lessonId: UUID, attachments: [VaultAttachment]) {
        self.lessonId = lessonId
        self.attachments = attachments
    }

    public init(fields: VaultFields) throws {
        var json = fields
        try json.version()
        lessonId = try json.uuid("lessonId")
        var ids = Set<UUID>()
        var paths = Set<String>()
        attachments = try json.array("attachments").map {
            guard case .object(let item) = $0 else { throw VaultWire.error("attachments") }
            let value = try VaultAttachment(fields: item)
            guard ids.insert(value.attachmentId).inserted,
                paths.insert(ContentPath.key(value.relativePath)).inserted
            else { throw ContentError(value.relativePath, "同一课次中附件编号或路径重复。") }
            return value
        }
        additional = json
    }

    public var fields: VaultFields {
        VaultWire.combine(
            additional,
            [
                "schemaVersion": .number(1), "lessonId": .uuid(lessonId),
                "attachments": .array(attachments.map { .object($0.fields) }),
            ])
    }
}
