import Foundation
import StudyCore
import Testing

@testable import StudyStore

final class FormatObjects: VaultObjects, @unchecked Sendable {
    private let lock = NSLock()
    private var values = [String: Data]()
    private var reads = [String: Int]()
    private var beforeFailure: Int?

    func failAfter(_ count: Int?) { lock.withLock { beforeFailure = count } }

    func read(_ blob: VaultBlob) throws -> Data {
        try lock.withLock {
            guard let value = values[blob.oid] else { throw CloudTransportError.invalidObject }
            reads[blob.oid, default: 0] += 1
            return value
        }
    }

    func store(_ data: Data) throws -> VaultBlob {
        let oid = GitBlobHash.oid(data)
        try lock.withLock {
            if let count = beforeFailure {
                if count == 0 { throw CloudTransportError.disk }
                beforeFailure = count - 1
            }
            values[oid] = data
        }
        return VaultBlob(oid: oid, size: Int64(data.count))
    }

    func remove(_ ref: VaultBlob) { lock.withLock { values[ref.oid] = nil } }
    func count(_ ref: VaultBlob) -> Int { lock.withLock { reads[ref.oid] ?? 0 } }
}

struct VaultTestKit {
    static let h0 = String(repeating: "1", count: 40)
    static let h1 = String(repeating: "2", count: 40)
    static let h2 = String(repeating: "3", count: 40)
    static let h3 = String(repeating: "4", count: 40)
    static var examples: URL {
        let root: URL
        if let configured = ProcessInfo.processInfo.environment["REVIEWPLAN_SOURCE_ROOT"] {
            root = URL(fileURLWithPath: configured)
        } else {
            root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
        }
        return root.appendingPathComponent("Docs/Sync/examples")
    }

    let store = FormatObjects()
    let course = UUID(), unit = UUID(), lesson = UUID(), module = UUID(), first = UUID(), second = UUID()
    let other = UUID(), otherDoc = UUID(), otherBlock = UUID()
    let asset = UUID(), device = UUID()
    let manifest = VaultManifest(displayName: "用于测试的课程")
    var format: VaultFormat { VaultFormat(objects: store) }
    var coursePath: String { "content/语文" }
    var unitPath: String { coursePath + "/第一单元" }
    var lessonPath: String { unitPath + "/课次" }
    var path: String { lessonPath + "/讲义.md" }
    var original: String { lessonPath + "/附件/原件.txt" }
    var otherPath: String { unitPath + "/其他/笔记.md" }
    var registry: String { manifest.registryPath(lesson) }
    var title: String { "讲义" }

    func document(
        _ a: String = "甲", _ b: String = "乙", title: String? = nil, order: Int? = nil, asset: Bool = false
    ) throws -> VaultBlob {
        let header = Header(id: module, title: title ?? self.title, order: order, kind: "text")
        let body = try Markdown.make(
            header: header, blocks: [(first, a), (second, b + (asset ? "\n[查看](附件/原件.txt)" : ""))])
        return try store.store(Data(body.utf8))
    }

    func otherDocument(_ body: String) throws -> VaultBlob {
        try store.store(Data(Markdown.make(header: Header(id: otherDoc), blocks: [(otherBlock, body)]).utf8))
    }

    func make(asset: Bool = false, other: Bool = false) throws -> VaultSnapshot {
        var snapshot = try empty()
        snapshot.files[coursePath + "/review.json"] = try store.store(Header(id: course).encoded())
        snapshot.files[unitPath + "/review.json"] = try store.store(Header(id: unit).encoded())
        snapshot.files[lessonPath + "/review.json"] = try store.store(Header(id: lesson).encoded())
        snapshot.files[path] = try document(asset: asset)
        if asset { try addAsset("测试原件", to: &snapshot) }
        if other {
            snapshot.files[unitPath + "/其他/review.json"] = try store.store(Header(id: self.other).encoded())
            snapshot.files[otherPath] = try otherDocument("初始")
        }
        return snapshot
    }

    func empty() throws -> VaultSnapshot {
        .init(files: [VaultManifest.path: try store.store(manifest.encoded())])
    }

    func addAsset(_ text: String, to snapshot: inout VaultSnapshot, id: UUID? = nil, lfs: Bool = false) throws {
        let data = Data(text.utf8), hash = Digest.of(data)
        let version = try store.store(lfs ? LFSPointer(oid: hash, size: Int64(data.count)).data : data)
        let item = VaultAttachment(
            attachmentId: id ?? asset, relativePath: "附件/原件.txt", byteLength: Int64(data.count),
            mediaType: "text/plain",
            sha256: hash, storage: lfs ? .lfs(hash) : .git(version.oid))
        snapshot.files[original] = version
        snapshot.files[registry] = try store.store(VaultRegistry(lessonId: lesson, attachments: [item]).encoded())
    }

    func deleteLesson(_ snapshot: VaultSnapshot, at head: String = VaultTestKit.h0) throws -> VaultSnapshot {
        var next = snapshot
        next.files = next.files.filter { !$0.key.hasPrefix(lessonPath + "/") && $0.key != registry }
        return try format.reconcileOperations(base: snapshot, local: next, baseCommit: head)
    }

    func text(_ path: String, _ snapshot: VaultSnapshot) throws -> String {
        let blob = try #require(snapshot.files[path])
        return String(decoding: try store.read(blob), as: UTF8.self)
    }

    func merged(
        _ b: VaultSnapshot?, _ l: VaultSnapshot, _ r: VaultSnapshot, choices: [String: VaultChoice] = [:]
    ) throws -> VaultMerge {
        try format.merge(base: b, local: l, remote: r, remoteCommit: Self.h2, choices: choices)
    }

    func board(note: UUID, text: String, pan: Int = 24, selected: Bool = false) throws -> Data {
        var root: [String: Any] = [
            "version": 1, "hiddenIDs": [second.uuidString],
            "nodes": [
                ["id": first.uuidString, "frame": [[0.0, 0.0], [336, 216]]],
                ["id": note.uuidString, "privateText": text, "frame": [[23.125, -11.0], [336, 216]]],
            ],
            "viewport": ["translation": [pan, 22], "scale": 1.0],
        ]
        if selected { root["selectedNoteID"] = note.uuidString }
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }
}
