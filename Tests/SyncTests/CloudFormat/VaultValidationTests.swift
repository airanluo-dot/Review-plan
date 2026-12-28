import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct VaultValidationTests {
    @Test func acceptsAllSuppliedExamplesWithExactIdentities() throws {
        let root = VaultTestKit.examples.appendingPathComponent("vault")
        let fixture = VaultTestKit(), fm = FileManager.default
        let files = try #require(fm.enumerator(atPath: root.path))
        var snapshot = VaultSnapshot()
        for case let path as String in files {
            let url = root.appendingPathComponent(path)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            snapshot.files[path] = try fixture.store.store(Data(contentsOf: url))
        }
        let index = try fixture.format.validate(snapshot)
        #expect(index.entities.count == 6)
        #expect(index.referenceCount == 1)
        #expect(index.fileCount == 7)
        #expect(index.attachments.values.first?.byteLength == 91)
        let fixtures = VaultTestKit.examples.appendingPathComponent("protocol-fixtures")
        func bytes(_ name: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(name)) }
        let delete = try VaultTombstone.decode(bytes("tombstone.json"))
        let restore = try VaultRestore.decode(bytes("restore.json"))
        #expect(restore.restoresDeletionId == delete.id)
        let claim = try VaultIntake.decode(bytes("intake-claimed.json"))
        let consumed = try VaultIntake.decode(bytes("intake-consumed.json"))
        #expect(claim.sourceEntries == consumed.sourceEntries)
        #expect(claim.id == consumed.id)
        let lfs = try VaultRegistry.decode(bytes("asset-registry-lfs.json"))
        let raw = try bytes("lfs-original.txt"), pointer = try LFSPointer(data: bytes("lfs.pointer"))
        #expect(pointer.oid == Digest.of(raw))
        #expect(pointer.size == raw.count)
        #expect(lfs.attachments.first?.storage.lfsOid == pointer.oid)
        let privateRoot = VaultTestKit.examples.appendingPathComponent("personal")
        let privateFiles = try #require(fm.enumerator(atPath: privateRoot.path))
        for case let path as String in privateFiles where path.hasSuffix(".json") {
            let bytes = try Data(contentsOf: privateRoot.appendingPathComponent(path))
            snapshot.files["state/" + path] = try fixture.store.store(bytes)
        }
        let portable = try fixture.format.validate(snapshot)
        #expect(portable.statePaths.count == 5)
        #expect(try fixture.format.reviewEvents(in: snapshot).count == 1)
        #expect(try fixture.format.readingPositions(in: snapshot).count == 1)
        let recovered = try fixture.format.applyPersonal(
            from: snapshot, to: Personal(), scope: .init(), deviceID: UUID())
        #expect(recovered.boards.count == 1 && recovered.boardCopies.count == 1)
        #expect(recovered.eventTimes?.count == 1 && recovered.entries.count == 1)
    }

    @Test func validEmptyVaultDoesNotMeanMissingOrIncompatible() throws {
        let f = VaultTestKit()
        let index = try f.format.validate(f.empty())
        #expect(index.entities.isEmpty)
        #expect(index.manifest.vaultId != VaultManifest(displayName: "另一个库").vaultId)
        #expect(throws: (any Error).self) { try f.format.validate(VaultSnapshot()) }
        for name in ["schemaVersion", "contentFormatVersion", "format", "assetMode", "requiredFeatures", "vaultId"]
        {
            var values = f.manifest.fields
            values[name] = .number(2)
            #expect(throws: (any Error).self) { try VaultManifest.decode(VaultWire.encode(values)) }
        }
        var unknown = f.manifest
        unknown.requiredFeatures.append("other-version")
        #expect(throws: (any Error).self) { try unknown.encoded() }
        var duplicate = f.manifest
        duplicate.requiredFeatures.append("stable-ids-v1")
        #expect(throws: (any Error).self) { try duplicate.encoded() }
        var withExtensions = f.manifest
        withExtensions.additional["localization"] = .object([
            "value": .number(123), "array": .array([.flag(true), .null]),
        ])
        #expect(try VaultManifest.decode(withExtensions.encoded()) == withExtensions)
    }

    @Test func rejectsUnsafeRootsAliasesDuplicateKeysAndIdentityReuse() throws {
        let f = VaultTestKit(), base = try f.make()
        for bad in [
            "../secret", "C:/bad", "/tmp", ".git", "src/../course", "build", "Sources",
            "state/embedded", "State", "ＳＴＡＴＥ", "a//b", "資料%", "资料.", "x\u{7}",
        ] {
            var manifest = f.manifest
            manifest.contentRoot = bad
            #expect(throws: (any Error).self) { try manifest.encoded() }
        }
        for text in [
            #"{"id":"x","id":"y"}"#, #"{"key":1,"\u006bey":2}"#, #"{"a":1234567890123456789012345678901234567890}"#,
        ] {
            #expect(throws: (any Error).self) { try VaultWire.fields(Data(text.utf8)) }
        }
        var changed = base
        changed.files["Content/other/review.json"] = try f.store.store(Header().encoded())
        #expect(throws: (any Error).self) { try f.format.validate(changed) }
        changed = base
        changed.files[f.lessonPath + "/不同.md"] = base.files[f.path]
        #expect(throws: (any Error).self) { try f.format.validate(changed) }
        changed = base
        changed.files[f.lessonPath + "/Ａ.md"] = base.files[f.path]
        changed.files[f.lessonPath + "/a.md"] = base.files[f.path]
        #expect(throws: (any Error).self) { try f.format.validate(changed) }
        changed = base
        changed.files[f.unitPath + "/review.json"] = nil
        #expect(throws: (any Error).self) { try f.format.validate(changed) }
        changed = base
        changed.files[f.path] = try f.store.store(
            Data(
                "<!-- module {\"version\":1,\"id\":\"\(f.module)\",\"id\":\"\(f.module)\"} -->\n<!-- block {\"id\":\"\(f.first)\"} -->\na"
                    .utf8))
        #expect(throws: (any Error).self) { try f.format.validate(changed) }
        changed = base
        changed.files[f.path] = try f.document("[坏链接](附件/../相邻)", "乙")
        #expect(throws: (any Error).self) { try f.format.validate(changed) }
    }

    @Test func validatesLogicalAttachmentsWithoutReadingOrDeletingRemoteOnlyBytes() throws {
        let f = VaultTestKit()
        var s = try f.make(asset: true)
        let ref = try #require(s.files[f.original])
        f.store.remove(ref)
        let index = try f.format.validate(s)
        #expect(index.entities[f.asset]?.blob == ref)
        #expect(f.store.count(ref) == 0)
        let result = try f.merged(s, s, s)
        #expect(result.candidate == s && result.working == s)
        #expect(f.store.count(ref) == 0)
        s.files[f.original] = nil
        #expect(throws: (any Error).self) { try f.format.validate(s) }
    }

    @Test func checksLFSIdentityOriginalSizeAndPreservesUserRules() throws {
        let f = VaultTestKit()
        var s = try f.make(asset: true)
        try f.addAsset("超过条件的原件", to: &s, lfs: true)
        let original = Data("*.md text eol=lf\r\n*.bin -text".utf8)
        s.files[".gitattributes"] = try f.store.store(original)
        let written = try f.format.updatingAttributes(s)
        let rules = try f.text(".gitattributes", written)
        #expect(rules.hasPrefix(String(decoding: original, as: UTF8.self)))
        #expect(rules.contains(f.original))
        #expect(try f.format.updatingAttributes(written) == written)
        var changed = written
        changed.files[f.original] = try f.store.store(
            LFSPointer(oid: String(repeating: "a", count: 64), size: 1).data)
        #expect(throws: CloudTransportError.invalidPointer) { try f.format.validate(changed) }
        changed = written
        changed.files[f.original] = try f.store.store(Data(repeating: 32, count: 1024))
        #expect(throws: CloudTransportError.invalidPointer) { try f.format.validate(changed) }
        var reduced = VaultBudget()
        reduced.maxLFSObjectBytes = 3
        #expect(throws: CloudTransportError.capacity) {
            try VaultFormat(objects: f.store, budget: reduced).validate(written)
        }
        var back = written
        try f.addAsset("普通原件", to: &back)
        let last = try f.format.updatingAttributes(back)
        #expect(last.files[".gitattributes"] == s.files[".gitattributes"])
    }

    @Test func validatesWholeCandidateAfterCombiningChanges() throws {
        let f = VaultTestKit(), base = try f.make()
        var local = base, remote = base
        local.files[f.lessonPath + "/本机.md"] = try f.store.store(
            Data(Markdown.make(header: Header(), blocks: [(UUID(), "甲")]).utf8))
        remote.files[f.lessonPath + "/云端.md"] = try f.store.store(
            Data(Markdown.make(header: Header(), blocks: [(UUID(), "乙")]).utf8))
        var budget = VaultBudget()
        budget.maxFiles = base.files.count + 1
        let format = VaultFormat(objects: f.store, budget: budget)
        _ = try format.validate(local)
        _ = try format.validate(remote)
        #expect(throws: CloudTransportError.capacity) {
            try format.merge(base: base, local: local, remote: remote, remoteCommit: VaultTestKit.h1)
        }
        budget = VaultBudget()
        budget.maxGitBytes = try format.validate(remote).gitBytes + 1
        let bySize = VaultFormat(objects: f.store, budget: budget)
        #expect(throws: CloudTransportError.capacity) {
            try bySize.merge(base: base, local: local, remote: remote, remoteCommit: VaultTestKit.h1)
        }
        budget = VaultBudget()
        budget.maxEntities = 4
        #expect(throws: CloudTransportError.capacity) {
            try VaultFormat(objects: f.store, budget: budget).validate(base)
        }
        budget = VaultBudget()
        budget.maxReferences = 0
        #expect(throws: CloudTransportError.capacity) {
            try VaultFormat(objects: f.store, budget: budget).validate(f.make(asset: true))
        }
    }
}

extension VaultValidationTests {
    @Test func separateMetadataBudgetCountsParsedFilesAndIgnoresRemoteOnlyOriginals() throws {
        let f = VaultTestKit()
        var data = try f.make(asset: true)
        let original = try #require(data.files[f.original])
        let text = try f.store.store(Data("网页附件等待领取".utf8))
        data.files["inbox/待领取.txt"] = text
        let initial = try f.format.validate(data)
        #expect(initial.parsedBytes == initial.gitBytes - original.size - text.size)
        let claimed = try f.format.claim(snapshot: data, sourceCommit: VaultTestKit.h0, paths: ["inbox/待领取.txt"])
        let next = try f.format.validate(claimed.snapshot)
        #expect(next.parsedBytes == next.gitBytes - original.size - text.size)
        var budget = VaultBudget()
        budget.maxParsedBytes = initial.parsedBytes
        let format = VaultFormat(objects: f.store, budget: budget)
        _ = try format.validate(data)
        #expect(throws: CloudTransportError.capacity) { try format.validate(claimed.snapshot) }
    }

    @Test func smallPointerCannotBeDisguisedAsAGitTextAttachment() throws {
        let f = VaultTestKit()
        var snapshot = try f.make(asset: true)
        let home = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/format-pointer-\(UUID())")
        try FileTree.ensure(home)
        defer { try? FileManager.default.removeItem(at: home) }
        let disk = DiskVaultObjects(home: home, namespace: UUID())
        let pointer = try LFSPointer(oid: Digest.of(Data("原件".utf8)), size: 6)
        try f.addAsset(String(decoding: pointer.data, as: UTF8.self), to: &snapshot)
        for ref in snapshot.files.values { _ = try disk.store(f.store.read(ref)) }
        #expect(throws: CloudTransportError.invalidPointer) { try VaultFormat(objects: disk).validate(snapshot) }
        try f.addAsset("真的原件", to: &snapshot)
        var registry = try #require(f.format.validate(snapshot).registries[f.lesson])
        registry.attachments[0].contentHash.hex = String(repeating: "a", count: 64)
        snapshot.files[f.registry] = try f.store.store(registry.encoded())
        for ref in snapshot.files.values { _ = try disk.store(f.store.read(ref)) }
        #expect(throws: CloudTransportError.invalidObject) { try VaultFormat(objects: disk).validate(snapshot) }
    }
}
