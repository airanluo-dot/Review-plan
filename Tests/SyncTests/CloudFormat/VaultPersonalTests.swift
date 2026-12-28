import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct VaultPersonalTests {
    @Test func strictWhitelistPreservesLocalOnlyStateBoardAndUnknownFieldBoundary() throws {
        let f = VaultTestKit(), base = try f.make(asset: true)
        let note = UUID()
        var source = Personal(), entry = ProgressEntry()
        entry.favorite = true
        entry.mastery = .learning
        entry.note = "私人笔记"
        source.entries[f.first] = entry
        source.boards[f.lesson] = try f.board(note: note, text: "草图", pan: 891, selected: true)
        let copyID = UUID()
        source.alternatives = [
            BoardCopy(
                id: copyID, lesson: f.lesson, saved: Date(timeIntervalSinceReferenceDate: 10),
                data: try f.board(note: note, text: "冲突草图", pan: 952, selected: true))
        ]
        source.positions[f.lesson] = ReadingPosition(
            lesson: f.lesson, module: f.module, block: f.first, fraction: 0.75)
        source.recent = [f.lesson]
        source.eventTimes = [
            "module:\(f.module)": Date(timeIntervalSinceReferenceDate: 13.1234567),
            "asset:\(f.lesson)/附件/原件.txt": Date(timeIntervalSinceReferenceDate: -12_345.625),
        ]
        source.imports["DO_NOT_SHARE_RECEIPT"] = [UUID()]
        source.sources["DO_NOT_SHARE_SOURCE"] = Baseline(revision: "SECRET_REVISION", entries: [:])
        source.trash = [
            .init(id: UUID(), lesson: f.lesson, title: "TRASH_SECRET", date: Date(), directory: "A/U/L", files: [:])
        ]
        let state = try f.format.projectPersonal(source, into: base, scope: .init(), deviceID: f.device)
        let index = try f.format.validate(state)
        #expect(index.statePaths.count == 4)
        let encoded = try index.statePaths.keys.map { try f.text($0, state) }.joined()
        for term in [
            "viewport", "selectedNoteID", "DO_NOT_SHARE", "TRASH_SECRET", "SECRET_REVISION",
            "\"positions\"", "\"recent\"", "authorization", "securityScopedBookmark",
        ] {
            #expect(!encoded.contains(term))
        }
        #expect(encoded.contains("私人笔记") && encoded.contains("冲突草图"))
        #expect(encoded.contains(f.asset.vaultString))
        var local = Personal()
        local.boards[f.lesson] = try f.board(note: note, text: "旧图", pan: 215, selected: true)
        local.recent = [f.lesson]
        local.positions[f.lesson] = ReadingPosition(lesson: f.lesson, block: f.second)
        local.imports["RECEIPT"] = [UUID()]
        let applied = try f.format.applyPersonal(from: state, to: local, scope: .init(), deviceID: UUID())
        #expect(applied.entry(f.first) == entry)
        #expect(applied.eventTimes == source.eventTimes)
        #expect(applied.recent == local.recent && applied.positions == local.positions)
        #expect(applied.imports == local.imports)
        #expect(applied.boardCopies.map(\.id) == [copyID])
        let board = try #require(applied.boards[f.lesson])
        let fields = try VaultWire.fields(board)
        #expect(fields["viewport"] == (try VaultWire.fields(try #require(local.boards[f.lesson])))["viewport"])
        #expect(fields["selectedNoteID"]?.text == note.uuidString)
        #expect(try VaultBoard(local: board) == VaultBoard(local: #require(source.boards[f.lesson])))
        #expect(
            try f.format.projectPersonal(applied, into: state, scope: .init(), deviceID: f.device, previous: state)
                == state)
        let none = try f.format.projectPersonal(source, into: base, scope: .none, deviceID: f.device)
        #expect(none == base)
        #expect(try f.format.applyPersonal(from: state, to: local, scope: .none, deviceID: UUID()) == local)
        var bad = state
        let key = "state/entries/" + f.first.vaultString + ".json"
        var values = try VaultWire.fields(f.store.read(try #require(state.files[key])))
        values["token"] = .text("rejected")
        bad.files[key] = try f.store.store(VaultWire.encode(values))
        #expect(throws: (any Error).self) { try f.format.validate(bad) }
        var corrupted = source
        corrupted.boards[f.lesson] = Data(#"{"version":2, "token":"not-valid"}"#.utf8)
        #expect(throws: (any Error).self) {
            try f.format.projectPersonal(corrupted, into: base, scope: .init(), deviceID: f.device)
        }
    }

    @Test func personalMigrationInterruptionsAreRepeatableAndDoNotWriteLocalPersonal() throws {
        let f = VaultTestKit(), base = try f.make(asset: true)
        var original = Personal(), entry = ProgressEntry()
        entry.note = "必须保留"
        original.entries[f.first] = entry
        original.eventTimes = ["asset:\(f.lesson)/附件/原件.txt": Date(timeIntervalSinceReferenceDate: 940)]
        original.boards[f.lesson] = try f.board(note: UUID(), text: "旧白板")
        let bytes = try original.encoded()
        let complete = try f.format.projectPersonal(original, into: base, scope: .init(), deviceID: f.device)
        let count = try f.format.validate(complete).statePaths.count
        #expect(count == 3)
        for limit in 0..<count {
            f.store.failAfter(limit)
            #expect(throws: CloudTransportError.disk) {
                try f.format.projectPersonal(original, into: base, scope: .init(), deviceID: f.device)
            }
            f.store.failAfter(nil)
            let reopened = try Personal.decode(bytes)
            #expect(reopened == original)
            let retried = try f.format.projectPersonal(reopened, into: base, scope: .init(), deviceID: f.device)
            #expect(retried == complete)
        }
    }

    @Test func followsStableAttachmentIdentityAcrossRenameAndPreservesOriginalFileNanoseconds() throws {
        let f = VaultTestKit(), original = try f.make(asset: true)
        var local = Personal()
        let date = Date(timeIntervalSinceReferenceDate: 102_938.12345)
        local.eventTimes = ["asset:\(f.lesson)/附件/原件.txt": date]
        let fileTime = try JSONDecoder().decode(
            FileMoment.self, from: Data(#"{"seconds":1672943112,"nanos":120345678}"#.utf8))
        let timestamps = [f.asset: fileTime, f.module: fileTime]
        let first = try f.format.projectFileTimes(timestamps, into: original)
        let base = try f.format.projectPersonal(local, into: first, scope: .init(), deviceID: f.device)
        let renamed = f.lessonPath + "/附件/重命名.txt"
        var next = base
        next.files[renamed] = next.files[f.original]
        next.files[f.original] = nil
        var registry = try #require(f.format.validate(base).registries[f.lesson])
        registry.attachments[0].relativePath = "附件/重命名.txt"
        next.files[f.registry] = try f.store.store(registry.encoded())
        let body = try f.text(f.path, base).replacingOccurrences(of: "原件.txt", with: "重命名.txt")
        next.files[f.path] = try f.store.store(Data(body.utf8))
        next = try f.format.projectPersonal(local, into: next, scope: .init(), deviceID: f.device, previous: base)
        let applied = try f.format.applyPersonal(
            from: next, to: local, scope: .init(), deviceID: f.device, previous: base)
        #expect(applied.eventTimes == ["asset:\(f.lesson)/附件/重命名.txt": date])
        let localOnly = try f.format.applyPersonal(
            from: next, to: local, scope: .none, deviceID: f.device, previous: base)
        #expect(localOnly.eventTimes == applied.eventTimes)
        #expect(try f.format.fileTimes(in: next) == timestamps)
        #expect(try f.format.validate(next).entities[f.asset]?.path == renamed)
        #expect(
            try f.format.projectPersonal(applied, into: next, scope: .init(), deviceID: f.device, previous: next)
                == next)
    }

    @Test func privateFieldsMergeIndependentlySameFieldNeverUsesLocalTime() throws {
        let f = VaultTestKit(), base = try f.make()
        var local = Personal(), remote = Personal()
        local.entries[f.first, default: .init()].note = "备注左"
        remote.entries[f.first, default: .init()].favorite = true
        remote.entries[f.first, default: .init()].mastery = .mastered
        let a = try f.format.projectPersonal(local, into: base, scope: .init(), deviceID: f.device)
        let b = try f.format.projectPersonal(remote, into: base, scope: .init(), deviceID: UUID())
        let merge = try f.merged(base, a, b)
        #expect(merge.conflicts.isEmpty)
        let combined = try f.format.applyPersonal(
            from: merge.candidate, to: local, scope: .init(), deviceID: f.device)
        let outcome = combined.entry(f.first)
        #expect(outcome.note == "备注左" && outcome.favorite && outcome.mastery == .mastered)
        remote.entries[f.first]?.note = "备注右"
        let c = try f.format.projectPersonal(remote, into: base, scope: .init(), deviceID: UUID())
        let overlap = try f.merged(base, a, c)
        #expect(overlap.conflicts.count == 1)
        #expect(overlap.working == a && overlap.candidate == c)
        let historical = try f.format.restore(
            snapshot: c, historical: a, entityID: f.first, baseCommit: VaultTestKit.h1, privateCategory: "entries")
        #expect(historical == a)
        var cleared = combined
        cleared.entries[f.first] = nil
        let projection = try f.format.projectPersonal(
            cleared, into: merge.candidate, scope: .init(), deviceID: f.device)
        let deleted = try f.format.reconcileOperations(
            base: merge.candidate, local: projection, baseCommit: VaultTestKit.h1)
        #expect(try f.format.validate(deleted).tombstones.values.first?.entityKind == "personal-entry")
        let new = try f.format.applyPersonal(from: deleted, to: combined, scope: .init(), deviceID: f.device)
        #expect(new.entries[f.first] == nil)
        #expect(deleted.files[f.path] == base.files[f.path])
    }

    @Test func conflictRetainsTwoReadableBoardVersionsAndIgnoresViewportEdits() throws {
        let f = VaultTestKit(), initial = try f.make(), note = UUID()
        func project(_ text: String, _ pan: Int) throws -> VaultSnapshot {
            var personal = Personal()
            personal.boards[f.lesson] = try f.board(note: note, text: text, pan: pan)
            return try f.format.projectPersonal(personal, into: initial, scope: .init(), deviceID: f.device)
        }
        let base = try project("原始", 5), local = try project("一", 42), remote = try project("二", 816)
        #expect(try project("原始", 912) == base)
        let conflict = try f.merged(base, local, remote)
        let item = try #require(conflict.conflicts.first)
        #expect(item.localPath?.contains("/boards/") == true)
        let resolved = try f.merged(base, local, remote, choices: [item.id: .both])
        #expect(resolved.conflicts.isEmpty)
        let applied = try f.format.applyPersonal(
            from: resolved.candidate, to: .init(), scope: .init(), deviceID: f.device)
        let current = try #require(applied.boards[f.lesson])
        let old = try #require(applied.boardCopies.first)
        #expect(try VaultBoard(local: current) == VaultBoard(local: f.board(note: note, text: "二")))
        #expect(try VaultBoard(local: old.data) == VaultBoard(local: f.board(note: note, text: "一")))
        #expect(try f.format.validate(resolved.candidate).entities.values.filter { $0.kind == "lesson" }.count == 1)
    }

    @Test func devicePositionsCanBeRetrievedWithoutMovingLocalReader() throws {
        let f = VaultTestKit(), base = try f.make(), second = UUID()
        var a = Personal(), b = Personal()
        a.positions[f.lesson] = .init(lesson: f.lesson, module: f.module, block: f.second, fraction: 0.125)
        b.positions[f.lesson] = .init(lesson: f.lesson, module: f.module, block: f.first, fraction: 0.875)
        let scope = PersonalScope(reading: true)
        let left = try f.format.projectPersonal(a, into: base, scope: scope, deviceID: f.device)
        let right = try f.format.projectPersonal(b, into: base, scope: scope, deviceID: second)
        let merged = try f.merged(base, left, right)
        #expect(merged.conflicts.isEmpty)
        let positions = try f.format.readingPositions(in: merged.candidate)
        #expect(positions[f.device] == a.positions && positions[second] == b.positions)
        let applied = try f.format.applyPersonal(from: merged.candidate, to: a, scope: scope, deviceID: f.device)
        #expect(applied.positions == a.positions && applied.recent == a.recent)
        #expect(
            try f.format.projectPersonal(applied, into: merged.candidate, scope: scope, deviceID: f.device)
                == merged.candidate)
    }

    @Test func stableEventIDsDeduplicateAndSchedulesRecomputeFromUnion() throws {
        let f = VaultTestKit(), base = try f.make()
        let a = VaultReviewEvent(
            subjectID: f.first, role: "block", date: Date(timeIntervalSinceReferenceDate: 13), result: .again)
        let b = VaultReviewEvent(
            subjectID: f.first, role: "block", date: Date(timeIntervalSinceReferenceDate: 19), result: .good)
        let left = try f.format.recording(a, in: base, scope: .init())
        let right = try f.format.recording(b, in: base, scope: .init())
        #expect(try f.format.recording(a, in: left, scope: .init()) == left)
        let result = try f.merged(base, left, right)
        let events = try f.format.reviewEvents(in: result.candidate)
        #expect(events.count == 2)
        #expect(try VaultReviewEvent.schedules(events + [b, a]) == [f.first: b.date.addingTimeInterval(172_800)])
        let invalid = VaultReviewEvent(id: a.id, subjectID: f.first, role: "block", date: a.date, result: .hard)
        #expect(throws: (any Error).self) { try f.format.recording(invalid, in: left, scope: .init()) }
        #expect(throws: CloudTransportError.forbidden) { try f.format.recording(b, in: left, scope: .none) }
        let changed = try f.format.recording(invalid, in: base, scope: .init())
        #expect(throws: (any Error).self) { try f.merged(left, left, changed) }
    }
}

extension VaultPersonalTests {
    @Test func conflictResolutionKeepsIndependentProgressAndNeverDuplicatesDisabledPrivateScope() throws {
        let f = VaultTestKit(), raw = try f.make()
        var state = Personal()
        state.entries[f.first, default: .init()].note = "初始"
        state.boards[f.lesson] = try f.board(note: UUID(), text: "专属布局")
        let base = try f.format.projectPersonal(state, into: raw, scope: .init(), deviceID: f.device)
        var a = state, b = state
        a.entries[f.first]?.note = "保留的本机备注"
        b.entries[f.first]?.note = "另一份备注"
        b.entries[f.first]?.favorite = true
        b.entries[f.first]?.mastery = .mastered
        let local = try f.format.projectPersonal(a, into: base, scope: .init(), deviceID: f.device)
        let remote = try f.format.projectPersonal(b, into: base, scope: .init(), deviceID: UUID())
        let issue = try #require(f.merged(base, local, remote).conflicts.first)
        let resolved = try f.merged(base, local, remote, choices: [issue.id: .local])
        let final = try f.format.applyPersonal(
            from: resolved.candidate, to: state, scope: .init(), deviceID: f.device)
        #expect(final.entry(f.first).note == "保留的本机备注")
        #expect(final.entry(f.first).mastery == .mastered && final.entry(f.first).favorite)
        var l = base, r = base
        l.files[f.path] = try f.document("本机文档")
        r.files[f.path] = try f.document("远程文档")
        let active = try #require(f.merged(base, l, r).conflicts.first)
        let copied = try f.format.merge(
            base: base, local: l, remote: r, remoteCommit: VaultTestKit.h1,
            choices: [active.id: .both], personalScope: .none)
        let index = try f.format.validate(copied.candidate)
        #expect(index.entities.values.filter { $0.kind == "lesson" }.count == 2)
        #expect(index.statePaths.count == 2)
        #expect(
            copied.candidate.files.filter { $0.key.hasPrefix("state/") }
                == base.files.filter { $0.key.hasPrefix("state/") })
    }

    @Test func historyOnlyUsesAuthorizedStateCategories() throws {
        let f = VaultTestKit(), raw = try f.make()
        var state = Personal()
        state.entries[f.first, default: .init()].note = "旧备注"
        state.boards[f.lesson] = try f.board(note: UUID(), text: "旧布局")
        let previous = try f.format.projectPersonal(state, into: raw, scope: .init(), deviceID: f.device)
        let limited = PersonalScope(progress: true, boards: false, times: false)
        let restored = try f.format.restore(
            snapshot: raw, historical: previous, entityID: f.lesson,
            baseCommit: VaultTestKit.h1, includePersonal: true, personalScope: limited)
        #expect(try f.format.validate(restored).statePaths.count == 1)
        #expect(restored.files.keys.contains(where: { $0.hasPrefix("state/entries/") }))
        #expect(throws: CloudTransportError.forbidden) {
            try f.format.restore(
                snapshot: raw, historical: previous, entityID: f.lesson,
                baseCommit: VaultTestKit.h1, privateCategory: "boards", personalScope: limited)
        }
    }
}
