import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct VaultInboxTests {
    @Test func claimsExactVersionAndPromotesOnceRegardlessOfCompetingDestination() throws {
        let f = VaultTestKit()
        var raw = try f.make(other: true)
        let name = "inbox/网页上传.txt"
        let bytes = Data("网页上传的原始转录。".utf8)
        let source = try f.store.store(bytes)
        raw.files[name] = source
        let take = try f.format.claim(snapshot: raw, sourceCommit: VaultTestKit.h0, paths: [name])
        let evidence = try #require(take.intake.sourceEntries.first)
        let claimed = take.intake.sourcePath(evidence, in: f.manifest)
        #expect(take.snapshot.files[name] == nil)
        #expect(take.snapshot.files[claimed] == source)
        #expect(take.snapshot.files[take.intake.path(in: f.manifest)] != nil)
        let lost = try f.format.claim(
            snapshot: take.snapshot, sourceCommit: VaultTestKit.h0, paths: [name], intakeID: UUID(),
            expected: [name: source])
        #expect(lost == take)
        try f.format.verifyHistory(f.format.validate(take.snapshot), trees: [VaultTestKit.h0: raw])
        let promoted = try f.format.promote(
            snapshot: take.snapshot, intakeID: take.intake.id, destination: .lesson(f.lesson))
        let receipt = promoted.intake
        #expect(receipt.id == take.intake.id && receipt.status == "consumed")
        #expect(receipt.sourceEntries == take.intake.sourceEntries)
        #expect(promoted.snapshot.files[take.intake.path(in: f.manifest)] == nil)
        #expect(promoted.snapshot.files[claimed] == nil)
        let view = try f.format.validate(promoted.snapshot)
        #expect(view.receipts[receipt.id] == receipt)
        #expect(view.claims.isEmpty)
        let assets = try #require(view.registries[f.lesson])
        let assetID = try #require(assets.attachments.first?.id)
        #expect(view.entities[assetID]?.blob == source)
        #expect(Set(receipt.entityMap.map(\.entityKind)) == ["module", "block", "attachment"])
        try f.format.verifyHistory(view, trees: [VaultTestKit.h0: raw])
        let competitor = try f.format.promote(
            snapshot: promoted.snapshot, intakeID: receipt.id, destination: .lesson(f.other), promotionID: UUID())
        #expect(competitor == promoted)
        let next = try f.merged(take.snapshot, take.snapshot, promoted.snapshot)
        #expect(next.candidate == promoted.snapshot)
        var broken = promoted.snapshot
        broken.files[take.intake.path(in: f.manifest)] = take.snapshot.files[take.intake.path(in: f.manifest)]
        broken.files[claimed] = source
        #expect(throws: (any Error).self) { try f.format.validate(broken) }
        var forged = promoted.snapshot
        forged.files[receipt.path(in: f.manifest)] = nil
        #expect(throws: (any Error).self) { try f.merged(promoted.snapshot, promoted.snapshot, forged) }
    }

    @Test func sameBytesAgainAreNewArrivalAndChangedSourceIsNotConsumed() throws {
        let f = VaultTestKit()
        var raw = try f.make()
        let name = "inbox/本周.txt"
        let original = try f.store.store(Data("相同内容".utf8))
        raw.files[name] = original
        let first = try f.format.claim(snapshot: raw, sourceCommit: VaultTestKit.h0, paths: [name])
        var next = first.snapshot
        next.files[name] = original
        let imported = try f.format.promote(
            snapshot: next, intakeID: first.intake.id, destination: .lesson(f.lesson))
        #expect(imported.snapshot.files[name] == original)
        let second = try f.format.claim(snapshot: imported.snapshot, sourceCommit: VaultTestKit.h2, paths: [name])
        #expect(second.intake.id != first.intake.id)
        let completed = try f.format.promote(
            snapshot: second.snapshot, intakeID: second.intake.id, destination: .lesson(f.lesson))
        let index = try f.format.validate(completed.snapshot)
        #expect(index.receipts.count == 2 && index.attachments.count == 2)
        #expect(Set(index.attachments.values.map(\.contentHash.hex)).count == 1)
        #expect(Set(index.attachments.values.map(\.relativePath)).count == 2)
        try f.format.verifyHistory(index, trees: [VaultTestKit.h0: raw, VaultTestKit.h2: imported.snapshot])
        var replaced = second.snapshot
        let entry = try #require(second.intake.sourceEntries.first)
        replaced.files[second.intake.sourcePath(entry, in: f.manifest)] = try f.store.store(Data("已替换".utf8))
        #expect(throws: (any Error).self) {
            try f.format.promote(snapshot: replaced, intakeID: second.intake.id, destination: .lesson(f.lesson))
        }
        var altered = raw
        altered.files[name] = try f.store.store(Data("新的内容".utf8))
        #expect(throws: (any Error).self) {
            try f.format.claim(
                snapshot: altered, sourceCommit: VaultTestKit.h3, paths: [name], expected: [name: original])
        }
        #expect(throws: (any Error).self) {
            try f.format.verifyHistory(
                index, trees: [VaultTestKit.h0: altered, VaultTestKit.h2: imported.snapshot])
        }
    }

    @Test func mixedInboxUsesActualBytesAndPointerLengthAndMaintainsReferences() throws {
        let f = VaultTestKit()
        var base = try f.empty()
        let text = Data("真实原件内容".utf8)
        let pointer = try LFSPointer(oid: Digest.of(text), size: Int64(text.count))
        base.files["inbox/数据.txt"] = try f.store.store(pointer.data)
        base.files["inbox/笔记.md"] = try f.store.store(Data("请看[材料](数据.txt)".utf8))
        let claim = try f.format.claim(
            snapshot: base, sourceCommit: VaultTestKit.h0, paths: ["inbox/数据.txt", "inbox/笔记.md"])
        let origin = try #require(claim.intake.sourceEntries.first(where: { $0.originalPath.hasSuffix(".txt") }))
        #expect(origin.byteLength == pointer.data.count)
        #expect(origin.byteLength != pointer.size)
        let destination = VaultDestination.newCourse(course: "课程", unit: "单元", lesson: "本周")
        let outcome = try f.format.promote(
            snapshot: claim.snapshot, intakeID: claim.intake.id, destination: destination,
            lfsText: [pointer.oid: text], names: ["inbox/数据.txt": "课堂原件.txt"])
        let view = try f.format.validate(outcome.snapshot)
        let item = try #require(view.attachments.values.first(where: { $0.storage.kind == "lfs" }))
        #expect(item.byteLength == pointer.size && item.contentHash.hex == pointer.oid)
        #expect(item.relativePath == "附件/课堂原件.txt")
        #expect(view.referenceCount >= 1)
        #expect(outcome.snapshot.files["content/课程/单元/本周/附件/课堂原件.txt"] == base.files["inbox/数据.txt"])
        #expect(try f.text("content/课程/单元/本周/笔记.md", outcome.snapshot).contains("(附件/课堂原件.txt)"))
        #expect(try f.text("content/课程/单元/本周/课堂原件.md", outcome.snapshot).contains("真实原件内容"))
        #expect(try f.text(".gitattributes", outcome.snapshot).contains("/附件/课堂原件.txt"))
        #expect(throws: CloudTransportError.invalidObject) {
            try f.format.promote(
                snapshot: claim.snapshot, intakeID: claim.intake.id, destination: destination,
                lfsText: [pointer.oid: Data("错误字节".utf8)])
        }
    }

    @Test func rawGitByteConversionAndStructuredMarkdownPreserveTheOriginal() throws {
        let f = VaultTestKit()
        var base = try f.make()
        let module = UUID(), block = UUID()
        let data = Data(try Markdown.make(header: Header(id: module), blocks: [(block, "带标记文档")]).utf8)
        let git = try f.store.store(data)
        let path = "inbox/已整理.md"
        base.files[path] = git
        var budget = VaultBudget()
        budget.gitAttachmentThreshold = 16
        let format = VaultFormat(objects: f.store, budget: budget)
        let claimed = try format.claim(snapshot: base, sourceCommit: VaultTestKit.h0, paths: [path])
        let next = try format.promote(
            snapshot: claimed.snapshot, intakeID: claimed.intake.id,
            destination: .newLesson(unitId: f.unit, title: "新课"))
        let view = try format.validate(next.snapshot)
        #expect(view.entities[module]?.blob == git && view.entities[block]?.parentId == module)
        #expect(next.lfsSources == [Digest.of(data): git])
        #expect(view.attachments.values.first?.storage.lfsOid == Digest.of(data))
        #expect(try f.store.read(git) == data)
    }

    @Test func malformedIntakeDoesNotReadAnythingOutsideSelectedBlobs() throws {
        let f = VaultTestKit()
        var raw = try f.make()
        let name = "inbox/笔记.md"
        let privateFile = try f.store.store(Data("未选中的文件".utf8))
        raw.files["inbox/相邻.txt"] = privateFile
        for target in ["../secret", "file:///private", "相邻.txt", "%2Fetc%2Fpasswd", "./../x", "run:command"] {
            raw.files[name] = try f.store.store(Data("[示例](\(target))".utf8))
            let claimed = try f.format.claim(snapshot: raw, sourceCommit: VaultTestKit.h0, paths: [name])
            #expect(throws: (any Error).self) {
                try f.format.promote(
                    snapshot: claimed.snapshot, intakeID: claimed.intake.id, destination: .lesson(f.lesson))
            }
        }
        #expect(f.store.count(privateFile) == 0)
        raw.files["inbox/脚本.sh"] = privateFile
        #expect(throws: (any Error).self) {
            try f.format.claim(snapshot: raw, sourceCommit: VaultTestKit.h0, paths: ["inbox/脚本.sh"])
        }
        #expect(f.store.count(privateFile) == 0)
        raw.files["inbox/../越界.txt"] = privateFile
        #expect(throws: (any Error).self) { try f.format.validate(raw) }
    }
}
