import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct LocalPersonalCompatibilityTests {
    private let id = UUID(uuidString: "5684cca9-9894-4079-9de4-bb6220f190a4")!
    private let lesson = UUID(uuidString: "1da211c4-ae77-4214-a5a4-51486ee4d166")!
    private let copy = UUID(uuidString: "8fabb56c-6f7d-4d3c-9909-dfe7e64a44c6")!
    private var secret: [String: Any] {
        ["opaque": ["items": [true, false, NSNull(), "ONLY_FOR_THIS_MAC"], "score": 17.125]]
    }
    private func record(_ extra: [String: Any] = [:]) -> [String: Any] {
        let known: [String: Any] = ["favorite": true, "mastery": "已掌握", "note": "原有备注"]
        return known.merging(extra) { _, x in x }
    }
    private func full() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Personal().encoded()) as? [String: Any])
    }
    private func bytes(_ root: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    private func read(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func extra(_ name: String, root: [String: Any]) throws -> VaultValue? {
        let array = try #require(root[name] as? [Any])
        let item = try #require(array.last as? [String: Any])
        return try VaultWire.fields(bytes(item))["opaque"]
    }

    @Test func olderArchiveAliasesAndDefaultFieldsBecomeAStableV1WithoutChangingSource() throws {
        for version in [0, 1] {
            var old: [String: Any] = version == 0 ? ["version": 0] : try full()
            old["entries"] = [id.vaultString: ["note": "仅有备注"]]
            if version == 1 {
                old["positions"] = [lesson.vaultString: ["lesson": lesson.vaultString]]
                old["eventTimes"] = [
                    "module:" + id.vaultString: 86.125, "asset:" + lesson.vaultString + "/附件/文件.txt": 180.25,
                ]
                old["roles"] = [lesson.vaultString: "folder-3"]
            }
            let original = try bytes(old)
            let state = try Personal.decode(original)
            #expect(state.version == 1)
            #expect(state.entry(id).note == "仅有备注")
            #expect(state.entry(id).mastery == .fresh && !state.entry(id).favorite)
            if version == 1 {
                #expect(state.positions[lesson] == ReadingPosition(lesson: lesson))
                #expect(
                    state.eventTimes?["module:" + id.uuidString] == Date(timeIntervalSinceReferenceDate: 86.125))
                #expect(
                    state.eventTimes?["asset:" + lesson.uuidString + "/附件/文件.txt"]
                        == Date(timeIntervalSinceReferenceDate: 180.25))
            }
            let normalized = try state.encoded()
            #expect(try bytes(old) == original)
            #expect(try Personal.decode(normalized) == state)
            #expect(try Personal.decode(normalized).encoded() == normalized)
        }
    }

    @Test func unknownEntryAndPositionExtensionsRoundTripLocallyButNeverProject() throws {
        let f = VaultTestKit(), base = try f.make()
        var root = try full()
        root["entries"] = [f.first.uuidString, record(secret)] as [Any]
        var position = secret
        position["lesson"] = f.lesson.uuidString
        position["canvas"] = false
        root["positions"] = [f.lesson.uuidString, position] as [Any]
        let original = try bytes(root)
        var state = try Personal.decode(original)
        state.entries[f.first]?.note = "订正后的文字"
        state.positions[f.lesson] = ReadingPosition(
            lesson: f.lesson, module: f.module, block: f.first, fraction: 0.5)
        let encoded = try state.encoded()
        let written = try read(encoded)
        let expected = try VaultWire.fields(bytes(secret))["opaque"]
        #expect(try extra("entries", root: written) == expected)
        #expect(try extra("positions", root: written) == expected)
        #expect(try Personal.decode(encoded) == state)
        let projected = try f.format.projectPersonal(
            state, into: base, scope: .init(reading: true), deviceID: f.device)
        let index = try f.format.validate(projected)
        #expect(index.statePaths.count == 2)
        for path in index.statePaths.keys {
            #expect(try !f.text(path, projected).contains("ONLY_FOR_THIS_MAC"))
            #expect(try !f.text(path, projected).contains("opaque"))
        }
        let applied = try f.format.applyPersonal(
            from: projected, to: state, scope: .init(reading: true), deviceID: f.device)
        #expect(try extra("entries", root: read(applied.encoded())) == expected)
        #expect(try extra("positions", root: read(applied.encoded())) == expected)
        #expect(try JSONDecoder().decode(Personal.self, from: JSONEncoder().encode(applied)) == applied)
    }

    @Test func sourceFileAndCopyExtensionsAreNotLostByAnUnrelatedMutation() throws {
        var root = try full()
        var file = secret
        file["path"] = "课/单元/课次/文档.md"
        file["digest"] = "example"
        var baseline = secret
        baseline["revision"] = "fixture"
        baseline["entries"] = ["module:" + id.uuidString: file]
        root["sources"] = ["test": baseline]
        var version = secret
        version["id"] = copy.uuidString
        version["lesson"] = lesson.uuidString
        version["saved"] = 42
        version["data"] = Data("{}".utf8).base64EncodedString()
        root["alternatives"] = [version]
        var item = secret
        item["id"] = id.uuidString
        item["lesson"] = lesson.uuidString
        item["title"] = "第一课"
        item["date"] = 42
        item["directory"] = "课/单元/课次"
        item["files"] = ["课/单元/课次/文档.md": "fixture"]
        root["trash"] = [item]
        var state = try Personal.decode(bytes(root))
        state.entries[id, default: .init()].note = "仅修改备注"
        let next = try read(state.encoded())
        let expected = try VaultWire.fields(bytes(secret))["opaque"]
        #expect(try extra("trash", root: next) == expected)
        #expect(try extra("alternatives", root: next) == expected)
        let sources = try #require(next["sources"] as? [String: [String: Any]])
        let restored = try #require(sources["test"])
        #expect(try VaultWire.fields(bytes(restored))["opaque"] == expected)
        let entries = try #require(restored["entries"] as? [String: [String: Any]])
        #expect(try VaultWire.fields(bytes(#require(entries["module:" + id.uuidString])))["opaque"] == expected)
        state.sources["test"]?.entries = [:]
        #expect(throws: ContentError.self) { try state.encoded() }
    }

    @Test func ambiguousOrUnsupportedNestedRecordsAbortBeforeOverwritingOldBytes() async throws {
        let workspace = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/personal-compat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let content = workspace.appendingPathComponent("Content"),
            home = workspace.appendingPathComponent("Private")
        try FileTree.ensure(content)
        try FileTree.ensure(home)
        var root = try full()
        for kind in ["duplicate", "future", "required", "tooPrecise", "alias", "badType"] {
            root["entries"] = [id.uuidString, record()] as [Any]
            var data: Data
            switch kind {
            case "duplicate":
                root["entries"] = [id.uuidString, record(), id.vaultString, record(["note": "另一条"])] as [Any]
                data = try bytes(root)
            case "future":
                root["entries"] = [id.uuidString, record(["schemaVersion": 99])] as [Any]
                data = try bytes(root)
            case "required":
                root["entries"] = [id.uuidString, record(["requiredFeatures": ["v17"]])] as [Any]
                data = try bytes(root)
            case "tooPrecise":
                let text = String(decoding: try bytes(root), as: UTF8.self)
                    .replacingOccurrences(
                        of: #""favorite":true"#,
                        with: #""favorite":true,"opaque":123456789012345678901234567890123456789"#)
                data = Data(text.utf8)
            case "alias":
                let text = String(decoding: try bytes(root), as: UTF8.self)
                    .replacingOccurrences(of: #""favorite":true"#, with: #""favorite":true,"f\u0061vorite":false"#)
                data = Data(text.utf8)
            default:
                root["entries"] = [id.uuidString, record(["mastery": 7])] as [Any]
                data = try bytes(root)
            }
            try FileTree.write(data, path: "personal.json", root: home)
            let library = Library(root: content, home: home)
            await #expect(throws: ContentError.self) {
                _ = try await library.remember(ReadingPosition(lesson: lesson))
            }
            #expect(try FileTree.value("personal.json", root: home) == data, "protected \(kind)")
        }
    }

    @Test func v0ExtensionStaysAttachedToItsOwnerAndCannotBeDroppedByClearingTheEntry() async throws {
        let root = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/personal-v0-\(UUID())")
        let home = root.appendingPathComponent("Private"), content = root.appendingPathComponent("Content")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileTree.ensure(home)
        try FileTree.ensure(content)
        let library = Library(root: content, home: home)
        let bytes = try self.bytes(["version": 0, "entries": [id.uuidString, record(secret)] as [Any]])
        try FileTree.write(bytes, path: "personal.json", root: home)
        let initial = try await library.scan()
        var edited = initial.personal.entry(id)
        edited.note = "修改已保存"
        _ = try await library.record(id, expected: initial.personal.entry(id), value: edited)
        let persisted = try #require(try FileTree.value("personal.json", root: home))
        #expect(try FileTree.value("legacy-v0.json", root: home) == bytes)
        #expect(try extra("entries", root: read(persisted)) != nil)
        let reopened = Library(root: content, home: home)
        await #expect(throws: ContentError.self) {
            _ = try await reopened.record(id, expected: edited, value: .init())
        }
        #expect(try FileTree.value("personal.json", root: home) == persisted)
    }
}

extension LocalPersonalCompatibilityTests {
    @Test func expandedDecimalExtensionsStayReadableAfterRepeatedNativeReencoding() throws {
        var root = try full()
        root["entries"] = [id.uuidString, record()] as [Any]
        let original = String(decoding: try bytes(root), as: UTF8.self).replacingOccurrences(
            of: #""favorite":true"#,
            with:
                #""favorite":true,"opaque":{"large":1e100,"small":1.1e-90,"allDigits":12345678901234567890123456789012345678}"#
        )
        let decoded = try Personal.decode(Data(original.utf8))
        let once = try decoded.encoded()
        let normalized = try Personal.decode(once)
        #expect(normalized == decoded)
        #expect(try normalized.encoded() == once)
        let parsed = try VaultWire.fields(once)
        guard case .array(let entries) = parsed["entries"], case .object(let record) = entries.last,
            case .object(let fields) = record["opaque"]
        else {
            Issue.record("Unknown extension fields were dropped")
            return
        }
        #expect(fields["large"] == .number(try JSONDecoder().decode(Decimal.self, from: Data("1e100".utf8))))
        #expect(fields["small"] == .number(try JSONDecoder().decode(Decimal.self, from: Data("1.1e-90".utf8))))
    }
}

extension LocalPersonalCompatibilityTests {
    @Test func manyPrivateRecordsAreNotSubjectToAnIndividualPortableShardLimit() throws {
        struct Archive: Encodable {
            struct Entry: Encodable {
                let favorite: Bool
                let note: String
                let mastery = "复习中"
                let legacyComment: String?
            }
            let version = 1
            var entries = [UUID: Entry]()
            var positions = [UUID: ReadingPosition]()
            let boards = [UUID: Data]()
            let sources = [String: String]()
            let imports = [String: [UUID]]()
            let recent = [UUID]()
            let trash = [TrashEntry]()
        }
        let full = ProcessInfo.processInfo.environment["REVIEWPLAN_PERSONAL_SCALE"] == "1"
        let count = full ? 30_000 : 64
        var old = Archive(), extensible = Set<UUID>()
        for i in 1...count {
            let id = UUID(uuidString: "00000000-0000-4000-8000-" + String(format: "%012llx", UInt64(i)))!
            let comment = i % 5_000 == 1 ? "保留在本机的扩展" : nil
            if comment != nil { extensible.insert(id) }
            old.entries[id] = .init(favorite: i % 2 == 0, note: "样例第 \(i) 条备注", legacyComment: comment)
            old.positions[id] = .init(lesson: id, canvas: i % 2 == 1, fraction: 0.125)
        }
        let original = try JSONEncoder().encode(old)
        let clock = ContinuousClock()
        let start = clock.now
        var decoded = try Personal.decode(original)
        let read = clock.now
        #expect(decoded.positions.count == count && decoded.entries.count == count)
        let target = try #require(extensible.min(by: { $0.uuidString < $1.uuidString }))
        decoded.entries[target]?.note = "更新其中一条备注"
        let next = try decoded.encoded()
        let written = clock.now
        let reopened = try Personal.decode(next)
        #expect(reopened == decoded)
        #expect(reopened.localExtensions.count == extensible.count)
        #expect(reopened.entries[target]?.note == "更新其中一条备注")
        #expect(try reopened.encoded() == next)
        if full {
            print(
                "PROFILE records=\(count) positions=\(count) retained=\(extensible.count) originalBytes=\(original.count) read=\(start.duration(to:read)) encode=\(read.duration(to:written))"
            )
        }
    }
}
