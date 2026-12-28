import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct VaultCheckpointTests {
    private func restart(
        _ f: VaultTestKit, _ first: VaultMerge, _ previous: VaultSnapshot?
    ) throws -> VaultMerge {
        #expect(!first.conflicts.isEmpty)
        let anchor = first.rebasedForConflicts(previous: previous)
        _ = try f.format.validate(anchor)
        _ = try f.format.validate(first.candidate)
        _ = try f.format.validate(first.working)
        let encoded = try JSONEncoder().encode(anchor)
        let decoded = try JSONDecoder().decode(VaultSnapshot.self, from: encoded)
        let next = try f.merged(decoded, first.working, first.candidate)
        #expect(next.conflicts.map(\.id) == first.conflicts.map(\.id))
        #expect(next.candidate == first.candidate)
        #expect(next.working == first.working)
        return next
    }

    @Test func initialConflictWithoutCommonBaseAndRenamedFilesSurvivesRestart() throws {
        let f = VaultTestKit(), original = try f.make(asset: true)
        var other = original
        other.files[f.path] = try f.document("同编号另一版本", asset: true)
        let result = try f.merged(nil, original, other)
        _ = try restart(f, result, nil)
        let newID = UUID()
        try f.addAsset("云端不同原件", to: &other, id: newID)
        let second = try f.merged(nil, original, other)
        let reloaded = try restart(f, second, nil)
        let issue = try #require(reloaded.conflicts.first)
        let decision = try f.merged(
            second.rebasedForConflicts(previous: nil), second.working, second.candidate,
            choices: [issue.id: .both])
        #expect(decision.conflicts.isEmpty)
        #expect(try f.format.validate(decision.candidate).attachments.count == 2)
    }

    @Test func manifestUnknownFieldConflictWithoutBaseRetainsBothInputs() throws {
        let f = VaultTestKit()
        var a = try f.empty(), b = a
        var l = f.manifest, r = f.manifest
        l.additional["vendor"] = .number(1)
        r.additional["vendor"] = .number(2)
        a.files[VaultManifest.path] = try f.store.store(l.encoded())
        b.files[VaultManifest.path] = try f.store.store(r.encoded())
        let first = try f.merged(nil, a, b)
        let second = try restart(f, first, nil)
        _ = try restart(f, second, first.rebasedForConflicts(previous: nil))
    }

    @Test func cloudReceiptWithNameCollisionStaysRemoteUntilSelection() throws {
        let f = VaultTestKit()
        var base = try f.make()
        base.files["inbox/导入.txt"] = try f.store.store(Data("收件箱里的文本".utf8))
        let claim = try f.format.claim(snapshot: base, sourceCommit: VaultTestKit.h0, paths: ["inbox/导入.txt"])
        let promoted = try f.format.promote(
            snapshot: claim.snapshot, intakeID: claim.intake.id, destination: .lesson(f.lesson))
        var local = base
        local.files[f.lessonPath + "/导入.md"] = try f.otherDocument("本机不同文件")
        let first = try f.merged(base, local, promoted.snapshot)
        let next = try restart(f, first, base)
        let issue = try #require(next.conflicts.first)
        let anchor = next.rebasedForConflicts(previous: base)
        let decided = try f.merged(anchor, next.working, next.candidate, choices: [issue.id: .both])
        #expect(decided.conflicts.isEmpty)
        let index = try f.format.validate(decided.candidate)
        #expect(index.receipts[claim.intake.id] == promoted.intake)
        #expect(index.entities.values.filter { $0.kind == "lesson" }.count == 2)
    }

    @Test func localDuringPublishForwardMergeIncludesBothSidesWithoutRevertingNextPass() throws {
        let f = VaultTestKit(), original = try f.make(other: true)
        var l1 = original, concurrent = original
        l1.files[f.otherPath] = try f.otherDocument("已上传的本地修改")
        concurrent.files[f.path] = try f.document("远端变更")
        let published = try f.merged(original, l1, concurrent)
        var l2 = l1
        l2.files[f.path] = try f.document("甲", "本机下一次编辑")
        let forward = try f.format.merge(
            base: l1, local: l2, remote: published.working,
            remoteCommit: VaultTestKit.h2, forwarding: true)
        let parsed = try Markdown.parse(f.text(f.path, forward.working), at: f.path)
        #expect(parsed.blocks.map(\.text) == ["远端变更", "本机下一次编辑"])
        let check = try f.merged(published.candidate, forward.working, published.candidate)
        #expect(check.candidate == forward.working)
        l2.files[f.path] = try f.document("本机同块编辑")
        let conflict = try f.format.merge(
            base: l1, local: l2, remote: published.working,
            remoteCommit: VaultTestKit.h2, forwarding: true)
        _ = try restart(f, conflict, l1)
    }

    @Test func selectedRemoteCanOmitUnpublishedAdditionsOnlyWhenForwarding() throws {
        let f = VaultTestKit(), remote = try f.make()
        var l1 = remote
        l1.files[f.lessonPath + "/新增.md"] = try f.otherDocument("本地选择不保留的版本")
        var l2 = l1
        l2.files[f.path] = try f.document("之后的修改")
        #expect(throws: (any Error).self) { try f.merged(l1, l2, remote) }
        let merged = try f.format.merge(
            base: l1, local: l2, remote: remote, remoteCommit: VaultTestKit.h2, forwarding: true)
        #expect(merged.conflicts.isEmpty)
        #expect(merged.working.files[f.lessonPath + "/新增.md"] == nil)
        #expect(merged.working.files[f.path] == l2.files[f.path])
    }

    @Test func provisionalAttachmentIDIsRemappedInBothL1AndLaterL2() throws {
        let f = VaultTestKit(), accepted = UUID()
        let captured = try f.make(asset: true)
        var confirmed = captured
        try f.addAsset("测试原件", to: &confirmed, id: accepted, lfs: true)
        confirmed = try f.format.updatingAttributes(confirmed)
        let adopted = try f.merged(nil, captured, confirmed)
        #expect(adopted.conflicts.isEmpty)
        #expect(try f.format.validate(adopted.candidate).attachments[accepted]?.storage.kind == "lfs")
        var latest = captured
        try f.addAsset("上传途中本机变更", to: &latest)
        let forward = try f.format.merge(
            base: captured, local: latest, remote: confirmed,
            remoteCommit: VaultTestKit.h2, migratingAttachments: true, forwarding: true)
        let view = try f.format.validate(forward.working)
        #expect(forward.conflicts.isEmpty)
        #expect(view.attachments.count == 1)
        #expect(view.attachments[accepted]?.contentHash.hex == Digest.of(Data("上传途中本机变更".utf8)))
        #expect(view.entities[accepted]?.blob == latest.files[f.original])
        #expect(view.attachments[f.asset] == nil)
        let second = try f.merged(confirmed, forward.working, confirmed)
        #expect(second.candidate == forward.working)
    }
}
