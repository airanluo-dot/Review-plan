import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct VaultLifecycleTests {
    @Test func longOfflineDeletionRestoresByNewOperationsAndProtectsUnrelatedChanges() throws {
        let f = VaultTestKit(), base = try f.make(asset: true, other: true)
        var deleted = try f.deleteLesson(base)
        deleted.files[f.otherPath] = try f.otherDocument("不应被还原")
        let view = try f.format.validate(deleted)
        #expect(Set(view.tombstones.values.map(\.entityId)) == [f.lesson, f.module, f.first, f.second, f.asset])
        #expect(view.entities[f.lesson] == nil)
        try f.format.verifyHistory(view, trees: [VaultTestKit.h0: base])
        let offline = try f.merged(base, base, deleted)
        #expect(offline.conflicts.isEmpty)
        #expect(offline.candidate == deleted && offline.working == deleted)
        let restored = try f.format.restore(
            snapshot: deleted, historical: base, entityID: f.lesson, baseCommit: VaultTestKit.h1)
        let index = try f.format.validate(restored)
        #expect(index.tombstones == view.tombstones)
        #expect(Set(index.restores.values.map(\.restoresDeletionId)) == Set(view.tombstones.keys))
        #expect(index.entities[f.module]?.blob == base.files[f.path])
        #expect(index.entities[f.asset]?.blob == base.files[f.original])
        #expect(restored.files[f.otherPath] == deleted.files[f.otherPath])
        try f.format.verifyHistory(index, trees: [VaultTestKit.h0: base, VaultTestKit.h1: deleted])
        #expect(throws: (any Error).self) {
            try f.format.verifyHistory(index, trees: [VaultTestKit.h0: base, VaultTestKit.h1: base])
        }
        #expect(throws: (any Error).self) {
            try f.format.verifyHistory(index, trees: [VaultTestKit.h0: deleted, VaultTestKit.h1: deleted])
        }
        let check = try f.merged(deleted, deleted, restored)
        #expect(check.candidate == restored)
    }

    @Test func restoreDoesNotReleaseAnIndependentConcurrentDelete() throws {
        let f = VaultTestKit(), base = try f.make()
        let left = try f.deleteLesson(base), right = try f.deleteLesson(base)
        let independent = try f.merged(base, left, right)
        let index = try f.format.validate(independent.candidate)
        #expect(index.tombstones.count == 8)
        #expect(index.openDeletes[.init(kind: "module", id: f.module)]?.count == 2)
        let restored = try f.format.restore(
            snapshot: left, historical: base, entityID: f.lesson, baseCommit: VaultTestKit.h1)
        var unproven = restored
        for (path, ref) in right.files where path.hasPrefix("sync/tombstones") { unproven.files[path] = ref }
        #expect(throws: (any Error).self) { try f.format.validate(unproven) }
        let middle = try f.merged(base, restored, right)
        #expect(middle.conflicts.count == 1)
        #expect(middle.candidate == right)
        #expect(middle.working == restored)
    }

    @Test func invalidRestoreVaultEntityKindAndCauseAreRejected() throws {
        let f = VaultTestKit(), base = try f.make(), deleted = try f.deleteLesson(base)
        let tombstone = try #require(
            f.format.validate(deleted).tombstones.values.first(where: { $0.entityKind == "block" }))
        let operation = VaultRestore(
            vaultId: f.manifest.vaultId, entityId: tombstone.entityId, entityKind: "block",
            baseCommit: VaultTestKit.h1, restoresDeletionId: tombstone.id)
        for (field, value) in [
            ("vaultId", VaultValue.uuid(UUID())), ("entityId", .uuid(f.module)), ("entityKind", .text("module")),
            ("restoresDeletionId", .uuid(UUID())), ("baseCommit", .text(VaultTestKit.h0)),
        ] {
            var record = operation.fields
            record[field] = value
            let next = try VaultRestore(fields: record)
            var damaged = deleted
            damaged.files[next.path(in: f.manifest)] = try f.store.store(next.encoded())
            #expect(throws: (any Error).self) { try f.format.validate(damaged) }
        }
        var original = base
        original.files[f.path] = try f.otherDocument("不同模块")
        #expect(throws: (any Error).self) {
            try f.format.verifyHistory(f.format.validate(deleted), trees: [VaultTestKit.h0: original])
        }
        var removed = deleted
        removed.files[tombstone.path(in: f.manifest)] = nil
        #expect(throws: (any Error).self) { try f.merged(deleted, deleted, removed) }
    }

    @Test func ambiguousAbsenceCannotEraseLiveContent() throws {
        let f = VaultTestKit(), base = try f.make()
        var missing = base
        missing.files[f.path] = nil
        #expect(throws: (any Error).self) { try f.merged(base, base, missing) }
        #expect(throws: (any Error).self) { try f.merged(base, missing, base) }
        #expect(throws: (any Error).self) {
            try f.format.reconcileOperations(base: base, local: missing, baseCommit: nil)
        }
        let clean = try f.format.reconcileOperations(base: base, local: missing, baseCommit: VaultTestKit.h0)
        #expect(try f.format.validate(clean).tombstones.count == 3)
        #expect(try f.merged(base, clean, base).candidate == clean)
        #expect(throws: (any Error).self) { try f.merged(clean, clean, base) }
    }

    @Test func parentDeleteAgainstOfflineEditCanKeepEitherOrBothWithoutResurrection() throws {
        let f = VaultTestKit(), base = try f.make(asset: true, other: true)
        var changed = base
        changed.files[f.path] = try f.document("离线记录", asset: true)
        changed.files[f.otherPath] = try f.otherDocument("可以发布的独立修改")
        let deleted = try f.deleteLesson(base)
        let merge = try f.merged(base, changed, deleted)
        let conflict = try #require(merge.conflicts.first)
        #expect(merge.candidate.files[f.path] == nil)
        #expect(merge.candidate.files[f.otherPath] == changed.files[f.otherPath])
        #expect(merge.working.files[f.path] == changed.files[f.path])
        let preferRemote = try f.merged(base, changed, deleted, choices: [conflict.id: .remote])
        #expect(preferRemote.conflicts.isEmpty && preferRemote.candidate.files[f.path] == nil)
        let preferLocal = try f.merged(base, changed, deleted, choices: [conflict.id: .local])
        #expect(preferLocal.candidate.files[f.path] == changed.files[f.path])
        let revived = try f.format.validate(preferLocal.candidate)
        #expect(revived.restores.count == revived.tombstones.count)
        try f.format.verifyHistory(revived, trees: [VaultTestKit.h0: base, VaultTestKit.h2: deleted])
        let both = try f.merged(base, changed, deleted, choices: [conflict.id: .both])
        let clone = try f.format.validate(both.candidate)
        #expect(clone.entities[f.lesson] == nil)
        #expect(clone.entities.values.filter { $0.kind == "lesson" }.count == 2)
        #expect(clone.attachments.count == 1)
        #expect(clone.attachments[f.asset] == nil)
        #expect(clone.restores.isEmpty)
        let edited = try #require(clone.entities.values.first { $0.kind == "module" && $0.id != f.otherDoc })
        #expect(try f.text(edited.path, both.candidate).contains("离线记录"))
    }

    @Test func deletingAncestorWithNewChildAndDifferentRenamesRequireChoices() throws {
        let f = VaultTestKit(), base = try f.make()
        var local = base
        local.files[f.lessonPath + "/新模块.md"] = try f.otherDocument("离线新文档")
        let deleted = try f.deleteLesson(base)
        let result = try f.merged(base, local, deleted)
        #expect(result.conflicts.count == 1)
        #expect(result.working == local && result.candidate == deleted)
        func rename(to name: String) -> VaultSnapshot {
            var next = base
            for (path, ref) in base.files where path.hasPrefix(f.lessonPath + "/") {
                next.files[path] = nil
                next.files[f.unitPath + "/" + name + path.dropFirst(f.lessonPath.count)] = ref
            }
            return next
        }
        let moved = try f.merged(base, rename(to: "新位置一"), rename(to: "新位置二"))
        #expect(moved.conflicts.count == 1)
        #expect(moved.working == rename(to: "新位置一"))
        #expect(moved.candidate == rename(to: "新位置二"))
    }

    @Test func selectedBlockRecoveryPreservesNewSiblingAndMetadata() throws {
        let f = VaultTestKit(), history = try f.make()
        var current = history
        current.files[f.path] = try f.document("改过的甲", "本轮新增内容", title: "保留当前标题")
        let next = try f.format.restore(
            snapshot: current, historical: history, entityID: f.first, baseCommit: VaultTestKit.h1)
        let document = try Markdown.parse(f.text(f.path, next), at: f.path)
        #expect(document.header.title == "保留当前标题")
        #expect(document.blocks.map(\.text) == ["甲", "本轮新增内容"])
        let onlySecond = try Markdown.make(
            header: Header(id: f.module, kind: "text"), blocks: [(f.second, "本轮新增内容")])
        current.files[f.path] = try f.store.store(Data(onlySecond.utf8))
        let deleted = try f.format.reconcileOperations(base: history, local: current, baseCommit: VaultTestKit.h0)
        let restored = try f.format.restore(
            snapshot: deleted, historical: history, entityID: f.first, baseCommit: VaultTestKit.h1)
        #expect(try f.format.validate(restored).restores.count == 1)
        #expect(try Markdown.parse(f.text(f.path, restored), at: f.path).blocks.map(\.id) == [f.first, f.second])
    }

    @Test func parentProofCannotBeSwappedAndBlockWitnessIsReadOnce() throws {
        let f = VaultTestKit(), base = try f.make()
        let deleted = try f.deleteLesson(base)
        let view = try f.format.validate(deleted)
        let document = try #require(base.files[f.path])
        let before = f.store.count(document)
        try f.format.verifyHistory(view, trees: [VaultTestKit.h0: base])
        #expect(f.store.count(document) - before == 1)
        var different = base
        different.files[f.lessonPath + "/review.json"] = try f.store.store(Header().encoded())
        #expect(throws: CloudTransportError.historyUnknown) {
            try f.format.verifyHistory(view, trees: [VaultTestKit.h0: different])
        }
        var malformed = deleted
        let restore = VaultRestore(
            vaultId: f.manifest.vaultId, entityId: f.module, entityKind: "module",
            baseCommit: VaultTestKit.h1,
            restoresDeletionId: try #require(view.tombstones.values.first(where: { $0.entityId == f.module })?.id))
        malformed.files[restore.path(in: f.manifest)] = try f.store.store(restore.encoded())
        #expect(throws: (any Error).self) { try f.format.validate(malformed) }
    }
}

extension VaultLifecycleTests {
    @Test func deleteAfterUnresolvedMoveUsesTheConfirmedTreeWitnessNotTheOlderGroupBase() throws {
        let f = VaultTestKit(), base = try f.make(asset: true)
        var left = base, right = base
        left.files[f.path] = try f.document("离线笔记", asset: true)
        let movedPath = f.lessonPath + "/云端名称.md"
        right.files[movedPath] = try f.document("改名并更新", asset: true)
        right.files[f.path] = nil
        let first = try f.merged(base, left, right)
        #expect(first.conflicts.count == 1)
        let perGroupBase = first.rebasedForConflicts(previous: base)
        var edited = first.working
        edited.files[f.path] = nil
        // This edit happened after R2 was confirmed, while the unresolved
        // group's common bytes still came from R0 and used the old name.
        let local = try f.format.reconcileOperations(
            base: perGroupBase, local: edited, baseCommit: VaultTestKit.h2)
        let paused = try f.merged(perGroupBase, local, right)
        let conflict = try #require(paused.conflicts.first)
        let accepted = try f.merged(perGroupBase, local, right, choices: [conflict.id: .local])
        let after = try f.format.validate(accepted.candidate)
        try f.format.verifyHistory(after, trees: [VaultTestKit.h2: right])
        #expect(after.entities[f.module] == nil)
        #expect(after.entities[f.asset]?.blob == right.files[f.original])
        #expect(after.tombstones.values.allSatisfy { $0.additional["observedPath"]?.text == movedPath })
    }
}
