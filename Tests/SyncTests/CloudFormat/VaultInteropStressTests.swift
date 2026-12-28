import Foundation
import StudyCore
import Testing

@testable import StudyStore

#if canImport(StudyCanvas)
import StudyCanvas
#endif

/// Deterministic entity IDs and a small state space make every race reproducible.
/// No randomness, timing assumptions, or external file names select a winner.
private func scenarioID(_ ordinal: Int) -> UUID {
    let digits = String(format: "%012llx", UInt64(ordinal))
    return UUID(uuidString: "00000000-0000-4000-8000-" + digits)!
}

private struct PlacementVault {
    enum Place: String, CaseIterable {
        case original, renamed, moved, movedAndRenamed

        var lesson: UUID { self == .moved || self == .movedAndRenamed ? scenarioID(5) : scenarioID(4) }
        var filename: String { self == .renamed || self == .movedAndRenamed ? "新名字.txt" : "原件.txt" }
        var directory: String { lesson == scenarioID(4) ? "content/C/U/A" : "content/C/U/B" }
        var path: String { directory + "/附件/" + filename }
    }

    let store = FormatObjects()
    let manifest = VaultManifest(displayName: "兼容性测试", vaultId: scenarioID(1))
    let asset = scenarioID(6), module = scenarioID(7), block = scenarioID(8)
    var format: VaultFormat { .init(objects: store) }

    func original(_ revision: Int) -> Data { Data("原件版本 \(revision)".utf8) }

    func snapshot(_ location: Place, revision: Int = 0, lfs: Bool = false, omitGitOID: Bool = false) throws
        -> VaultSnapshot
    {
        var files = [VaultManifest.path: try store.store(manifest.encoded())]
        for (name, ordinal) in [("C", 2), ("C/U", 3), ("C/U/A", 4), ("C/U/B", 5)] {
            files["content/" + name + "/review.json"] = try store.store(Header(id: scenarioID(ordinal)).encoded())
        }
        let bytes = original(revision), sha = Digest.of(bytes), size = Int64(bytes.count)
        let ref = try store.store(lfs ? LFSPointer(oid: sha, size: size).data : bytes)
        let relative = "附件/" + location.filename
        let item = VaultAttachment(
            attachmentId: asset, relativePath: relative, byteLength: size,
            mediaType: "text/plain", sha256: sha,
            storage: lfs ? .lfs(sha) : .git(omitGitOID ? nil : ref.oid))
        let registry = VaultRegistry(lessonId: location.lesson, attachments: [item])
        files[manifest.registryPath(location.lesson)] = try store.store(registry.encoded())
        files[location.path] = ref
        let text = try Markdown.make(
            header: Header(id: module, kind: "attachment", source: relative),
            blocks: [(block, "[讲义](\(relative))")])
        files[location.directory + "/文档.md"] = try store.store(Data(text.utf8))
        let view = VaultSnapshot(files: files)
        return try lfs ? format.updatingAttributes(view) : view
    }

    func merge(
        _ base: VaultSnapshot, _ left: VaultSnapshot, _ right: VaultSnapshot,
        choices: [String: VaultChoice] = [:]
    ) throws -> VaultMerge {
        try format.merge(base: base, local: left, remote: right, remoteCommit: VaultTestKit.h2, choices: choices)
    }
}

struct VaultInteropStressTests {
    @Test(arguments: [false, true])
    func attachmentRenameMoveAndConcurrentBytes(lfs: Bool) throws {
        let f = PlacementVault(), baseline = try f.snapshot(.original, lfs: lfs)
        var visited = 0, overlaps = 0, resolved = 0
        var failures = [String]()
        for first in PlacementVault.Place.allCases {
            for second in PlacementVault.Place.allCases {
                for (a, b) in [(0, 0), (1, 0), (0, 2), (1, 2)] {
                    visited += 1
                    let name = "\(first.rawValue):\(a) ↔ \(second.rawValue):\(b)"
                    do {
                        let left = try f.snapshot(first, revision: a, lfs: lfs)
                        let right = try f.snapshot(second, revision: b, lfs: lfs)
                        let result = try f.merge(baseline, left, right)
                        let movedBoth = first != second && first != .original && second != .original
                        let changedBoth = a != 0 && b != 0
                        let conflict = movedBoth || changedBoth
                        if result.conflicts.count != (conflict ? 1 : 0) {
                            failures.append(name + " unexpected conflict count \(result.conflicts.count)")
                            continue
                        }
                        if conflict {
                            overlaps += 1
                            if result.working != left || result.candidate != right {
                                failures.append(name + " lost unresolved side")
                            }
                        }
                        let modes: [VaultChoice] = conflict ? [.local, .remote, .both] : [.local]
                        for choice in modes {
                            let checked: VaultMerge
                            if let issue = result.conflicts.first {
                                checked = try f.merge(baseline, left, right, choices: [issue.id: choice])
                            } else {
                                checked = result
                            }
                            let view = try f.format.validate(checked.candidate)
                            resolved += 1
                            guard checked.conflicts.isEmpty, checked.working == checked.candidate else {
                                failures.append(name + " still unresolved")
                                continue
                            }
                            if choice == .both {
                                let observed = view.attachments.values.map { $0.contentHash.hex }.sorted()
                                let expected = [Digest.of(f.original(a)), Digest.of(f.original(b))].sorted()
                                if observed != expected || view.referenceCount != 2 {
                                    failures.append(name + " copy lost evidence")
                                }
                                continue
                            }
                            let location =
                                movedBoth
                                ? (choice == .local ? first : second)
                                : (first == .original ? second : first)
                            let version = changedBoth ? (choice == .local ? a : b) : max(a, b)
                            let expected = try f.snapshot(location, revision: version, lfs: lfs)
                            if view.entities[f.asset]?.path != location.path
                                || view.attachments[f.asset]?.contentHash.hex != Digest.of(f.original(version))
                                || view.entities[f.asset]?.blob != expected.files[location.path]
                                || view.references[f.module] != Set([location.path])
                                || view.entities[f.module]?.parentId != location.lesson
                            {
                                failures.append(name + " \(choice.rawValue) wrong path or bytes")
                            }
                            if lfs && checked.candidate.files[".gitattributes"] != expected.files[".gitattributes"]
                            {
                                failures.append(name + " stale LFS attributes")
                            }
                        }
                    } catch {
                        failures.append(name + " \(error)")
                    }
                }
            }
        }
        print(
            "MATRIX lfs=\(lfs) combinations=\(visited) overlaps=\(overlaps) checked=\(resolved) failures=\(failures.count) first=\(failures.prefix(3))"
        )
        #expect(visited == 64 && overlaps > 0)
        #expect(failures.isEmpty, "路径和字节错误 \(failures.prefix(6))")
    }

    @Test func conversionVersusEditWhenGitOIDIsOptionalMustKeepRecoverableConflict() throws {
        let f = PlacementVault()
        let b = try f.snapshot(.original, omitGitOID: true)
        let l = try f.snapshot(.original, lfs: true)
        let r = try f.snapshot(.original, revision: 1, omitGitOID: true)
        let result = try f.merge(b, l, r)
        let collision = try #require(result.conflicts.first)
        #expect(result.working == l && result.candidate == r)
        let userSelected = try f.merge(b, l, r, choices: [collision.id: .remote])
        #expect(
            try f.format.validate(userSelected.candidate).entities[f.asset]?.blob
                == r.files[PlacementVault.Place.original.path])
    }

    @Test func markedMarkdownRearrivalGetsIndependentIDsOnlyForProvenDistinctArrival() throws {
        let f = PlacementVault(), path = "inbox/编号讲义.md"
        let original = """
            <!-- module {"version":1,"id":"\(scenarioID(30))","title":"原始模块","privateExtension":{"retained":true}} -->
            <!-- block {"id":"\(scenarioID(31))","extra":[1,2,3]} -->
            同样字节再次上传
            """
        let ref = try f.store.store(Data(original.utf8))
        var first = try f.snapshot(.original)
        first.files[path] = ref
        let claim = try f.format.claim(
            snapshot: first, sourceCommit: VaultTestKit.h0, paths: [path], intakeID: scenarioID(32))
        let imported = try f.format.promote(
            snapshot: claim.snapshot, intakeID: claim.intake.id,
            destination: .lesson(scenarioID(4)), promotionID: scenarioID(33))
        var second = imported.snapshot
        second.files[path] = ref
        let repeatClaim = try f.format.claim(
            snapshot: second, sourceCommit: VaultTestKit.h1, paths: [path], intakeID: scenarioID(34))
        let twice = try f.format.promote(
            snapshot: repeatClaim.snapshot, intakeID: repeatClaim.intake.id,
            destination: .lesson(scenarioID(4)), promotionID: scenarioID(35))
        let view = try f.format.validate(twice.snapshot)
        try f.format.verifyHistory(view, trees: [VaultTestKit.h0: first, VaultTestKit.h1: second])
        #expect(view.receipts.count == 2)
        let one = Set(imported.intake.entityMap.map(\.entityId)), two = Set(twice.intake.entityMap.map(\.entityId))
        #expect(one.isDisjoint(with: two))
        #expect(one.contains(scenarioID(30)) && one.contains(scenarioID(31)))
        let module = try #require(twice.intake.entityMap.first(where: { $0.entityKind == "module" }))
        let blob = try #require(view.entities[module.entityId]?.blob)
        let text = String(decoding: try f.store.read(blob), as: UTF8.self)
        #expect(text.contains("同样字节再次上传"))
        #expect(text.contains(#""extra":[1,2,3]"#) && text.contains(#""privateExtension":{"retained":true}"#))
        let raw = try #require(twice.intake.entityMap.first(where: { $0.entityKind == "attachment" }))
        #expect(view.entities[raw.entityId]?.blob == ref)
        var bad = imported.snapshot
        bad.files[path] = try f.store.store(Data((original + "不同来源").utf8))
        let wrong = try f.format.claim(snapshot: bad, sourceCommit: VaultTestKit.h2, paths: [path])
        #expect(throws: (any Error).self) {
            try f.format.promote(
                snapshot: wrong.snapshot, intakeID: wrong.intake.id, destination: .lesson(scenarioID(5)))
        }
    }

    @Test func derivedReaderNameMayNotConflictWithIgnoredMetadata() throws {
        let f = PlacementVault(), path = "inbox/README.txt"
        var raw = try f.snapshot(.original)
        raw.files[path] = try f.store.store(Data("普通转录".utf8))
        let claim = try f.format.claim(snapshot: raw, sourceCommit: VaultTestKit.h1, paths: [path])
        let promoted = try f.format.promote(
            snapshot: claim.snapshot, intakeID: claim.intake.id, destination: .lesson(scenarioID(4)))
        let view = try f.format.validate(promoted.snapshot)
        let target = try #require(promoted.intake.entityMap.first { $0.entityKind == "module" })
        let resulting = try #require(view.entities[target.entityId])
        #expect(!ContentPath.ignored((resulting.path as NSString).lastPathComponent))
    }

    @Test func lowercasedLegacyTimeKeysAndAbsentOptionalFieldsRoundTrip() throws {
        let f = PlacementVault()
        let base = try f.snapshot(.original)
        var old = Personal()
        old.entries[f.block, default: .init()].note = "旧档"
        var minimal = try #require(try JSONSerialization.jsonObject(with: old.encoded()) as? [String: Any])
        minimal["alternatives"] = NSNull()
        minimal["roles"] = nil
        minimal["eventTimes"] = nil
        let decoded = try Personal.decode(JSONSerialization.data(withJSONObject: minimal))
        #expect(decoded.entry(f.block).note == "旧档")
        let v0: [String: Any] = ["version": 0, "entries": try #require(minimal["entries"])]
        let legacy = try Personal.decode(JSONSerialization.data(withJSONObject: v0))
        #expect(legacy.entries == decoded.entries)
        for input in [decoded, legacy] {
            let converted = try f.format.projectPersonal(
                input, into: base, scope: .init(), deviceID: scenarioID(50))
            let roundtrip = try f.format.applyPersonal(
                from: converted, to: .init(), scope: .init(), deviceID: scenarioID(51))
            #expect(roundtrip.entries == input.entries)
            #expect(roundtrip.eventTimes == nil && roundtrip.boardCopies.isEmpty)
        }

        // Distinct case spellings of UUIDs are semantically equal in a v1
        // legacy key. The filename itself retains its original spelling.
        let test = VaultTestKit()
        var sample = try test.make(asset: true)
        let module = UUID(uuidString: "aebca8bb-b7ca-4ebf-99fa-a2c77ba8b158")!
        sample.files[test.path] = try test.store.store(
            Data(
                Markdown.make(
                    header: Header(id: module), blocks: [(test.first, "既有正文")]
                ).utf8))
        var state = decoded
        state.entries = [:]
        state.eventTimes = ["module:" + module.vaultString: Date(timeIntervalSinceReferenceDate: 17)]
        let input = try Personal.decode(state.encoded())
        let projected = try test.format.projectPersonal(input, into: sample, scope: .init(), deviceID: test.device)
        #expect(try test.format.validate(projected).statePaths.count == 1)
        let applied = try test.format.applyPersonal(
            from: projected, to: .init(), scope: .init(), deviceID: test.device)
        #expect(applied.eventTimes?["module:" + module.uuidString] == Date(timeIntervalSinceReferenceDate: 17))
    }
}

private struct LifecycleScenario {
    let f = PlacementVault()
    let root = PlacementVault.Place.original.directory
    var path: String { root + "/文档.md" }
    var remaining: UUID { scenarioID(91) }

    func document(live: Bool) throws -> VaultBlob {
        var pieces = [(remaining, "不会被删除的另一个块")]
        if live { pieces.insert((f.block, "要恢复的原始正文"), at: 0) }
        return try f.store.store(Data(Markdown.make(header: Header(id: f.module), blocks: pieces).utf8))
    }

    func tombstone(_ ordinal: Int, head: String = VaultTestKit.h0) -> VaultTombstone {
        VaultTombstone(
            vaultId: f.manifest.vaultId, entityId: f.block, entityKind: "block", baseCommit: head,
            parentId: f.module, deletionId: scenarioID(100 + ordinal), additional: ["observedPath": .text(path)])
    }

    func initial() throws -> VaultSnapshot {
        var state = try f.snapshot(.original)
        state.files[path] = try document(live: true)
        return state
    }

    func snapshot(mask: Int, round: Int = 0) throws -> VaultSnapshot {
        var state = try initial()
        state.files[path] = try document(live: mask == 7)
        for number in 0..<3 {
            let deletion = tombstone(number)
            state.files[deletion.path(in: f.manifest)] = try f.store.store(deletion.encoded())
            if mask & (1 << number) != 0 {
                let operation = VaultRestore(
                    vaultId: f.manifest.vaultId, entityId: f.block, entityKind: "block",
                    baseCommit: VaultTestKit.h1, parentId: f.module,
                    restoreId: scenarioID(200 + round * 10 + number),
                    restoresDeletionId: deletion.id)
                state.files[operation.path(in: f.manifest)] = try f.store.store(operation.encoded())
            }
        }
        return state
    }
}

extension VaultInteropStressTests {
    @Test func deletionResolutionPowersetNeverSynthesizesLiveContent() throws {
        let run = LifecycleScenario(), original = try run.initial()
        let deleted = try run.snapshot(mask: 0)
        let proof = [VaultTestKit.h0: original, VaultTestKit.h1: deleted]
        let inputs = try (0...7).map { try run.snapshot(mask: $0) }
        var checked = 0, stalled = 0
        var failures = [String]()
        for (mask, snapshot) in inputs.enumerated() {
            let view = try run.f.format.validate(snapshot)
            #expect(view.tombstones.count == 3 && view.restores.count == mask.nonzeroBitCount)
            #expect((view.entities[run.f.block] != nil) == (mask == 7))
            try run.f.format.verifyHistory(view, trees: proof)
            for (other, counterpart) in inputs.enumerated() {
                checked += 1
                do {
                    let result = try run.f.merge(deleted, snapshot, counterpart)
                    let accepted = try run.f.format.validate(result.candidate)
                    try run.f.format.verifyHistory(accepted, trees: proof)
                    let payloadAbsent = mask < 7 && other < 7 && mask | other == 7
                    if payloadAbsent {
                        stalled += 1
                        if result.conflicts.isEmpty || result.candidate != counterpart || result.working != snapshot
                        {
                            failures.append("\(mask)+\(other) silently closed all deletions without bytes")
                        }
                    } else {
                        if !result.conflicts.isEmpty || accepted.restores.count != (mask | other).nonzeroBitCount
                            || (accepted.entities[run.f.block] != nil) != (mask == 7 || other == 7)
                        {
                            failures.append("\(mask)+\(other) incorrect operation union")
                        }
                    }
                } catch { failures.append("\(mask)+\(other) \(error)") }
            }
        }
        print("CYCLE combinations=\(checked) missingPayloadConflicts=\(stalled) failures=\(failures.count)")
        #expect(checked == 64)
        #expect(failures.isEmpty, "\(failures.prefix(3))")
    }

    @Test func laterDeleteStillWinsAgainstOldRestoreProofAndBadWitnessFails() throws {
        let run = LifecycleScenario(), prior = try run.initial(), deleted = try run.snapshot(mask: 0)
        let originalRestore = try run.snapshot(mask: 7)
        let independent = try run.snapshot(mask: 7, round: 1)
        var removedAgain = originalRestore
        let last = run.tombstone(4, head: VaultTestKit.h2)
        removedAgain.files[run.path] = try run.document(live: false)
        removedAgain.files[last.path(in: run.f.manifest)] = try run.f.store.store(last.encoded())
        let history = [
            VaultTestKit.h0: prior, VaultTestKit.h1: deleted, VaultTestKit.h2: originalRestore,
            VaultTestKit.h3: removedAgain,
        ]
        let cloud = try run.f.format.validate(removedAgain)
        try run.f.format.verifyHistory(cloud, trees: history)
        let merge = try run.f.format.merge(
            base: deleted, local: independent, remote: removedAgain, remoteCommit: VaultTestKit.h3)
        let issue = try #require(merge.conflicts.first)
        #expect(merge.working == independent && merge.candidate == removedAgain)
        for choice in [VaultChoice.local, .remote, .both] {
            let resolution = try run.f.format.merge(
                base: deleted, local: independent, remote: removedAgain,
                remoteCommit: VaultTestKit.h3, choices: [issue.id: choice])
            let index = try run.f.format.validate(resolution.candidate)
            #expect(resolution.conflicts.isEmpty)
            try run.f.format.verifyHistory(index, trees: history)
            #expect((index.entities[run.f.block] != nil) == (choice == .local))
            if choice == .local {
                #expect(
                    index.restores.values.contains(where: {
                        $0.restoresDeletionId == last.id && $0.baseCommit == VaultTestKit.h3
                    }))
            }
        }
        for bad in [0, 1, 2, 3] {
            var trees = history
            switch bad {
            case 0: trees[VaultTestKit.h1]?.files[run.tombstone(0).path(in: run.f.manifest)] = nil
            case 1:
                var rewritten = run.tombstone(1).fields
                rewritten["extra"] = .text("历史回执已被改写")
                trees[VaultTestKit.h1]?.files[run.tombstone(1).path(in: run.f.manifest)] = try run.f.store.store(
                    VaultWire.encode(rewritten))
            case 2: trees[VaultTestKit.h2]?.files[run.path] = try run.document(live: false)
            default:
                var replaced = run.f.manifest
                replaced.vaultId = scenarioID(500)
                trees[VaultTestKit.h0]?.files[VaultManifest.path] = try run.f.store.store(replaced.encoded())
            }
            #expect(throws: (any Error).self) { try run.f.format.verifyHistory(cloud, trees: trees) }
        }
    }

    @Test func repeatedArrivalCannotReuseAnExistingTransactionOrOperationIdentity() throws {
        let run = LifecycleScenario()
        var raw = try run.snapshot(mask: 0)
        let first = "inbox/A.txt", second = "inbox/B.txt"
        let original = try run.f.store.store(Data("相同的原件".utf8))
        raw.files[first] = original
        raw.files[second] = original
        let claimed = try run.f.format.claim(
            snapshot: raw, sourceCommit: VaultTestKit.h2, paths: [first], intakeID: scenarioID(300))
        #expect(throws: (any Error).self) {
            try run.f.format.claim(
                snapshot: raw, sourceCommit: VaultTestKit.h2, paths: [first], intakeID: run.f.block)
        }
        #expect(throws: (any Error).self) {
            try run.f.format.promote(
                snapshot: claimed.snapshot, intakeID: claimed.intake.id,
                destination: .lesson(scenarioID(4)), promotionID: run.f.manifest.vaultId)
        }
        let winner = try run.f.format.promote(
            snapshot: claimed.snapshot, intakeID: claimed.intake.id,
            destination: .lesson(scenarioID(4)), promotionID: scenarioID(301))
        #expect(throws: (any Error).self) {
            try run.f.format.claim(
                snapshot: winner.snapshot, sourceCommit: VaultTestKit.h3,
                paths: [second], intakeID: scenarioID(301))
        }
        let another = try run.f.format.claim(
            snapshot: winner.snapshot, sourceCommit: VaultTestKit.h3, paths: [second],
            intakeID: scenarioID(302))
        #expect(throws: (any Error).self) {
            try run.f.format.promote(
                snapshot: another.snapshot, intakeID: another.intake.id,
                destination: .lesson(scenarioID(5)), promotionID: claimed.intake.id)
        }
    }

    @Test func fileMomentExtensionsMergeWithoutTreatingTheClockAsAuthority() throws {
        let f = PlacementVault(), initial = try f.snapshot(.original)
        let path = "sync/file-times/" + f.module.vaultString + ".json"
        func adding(_ a: Int, _ b: Int, seconds: Int) throws -> VaultSnapshot {
            var snapshot = initial
            let fields: VaultFields = [
                "schemaVersion": .number(1), "entityId": .uuid(f.module),
                "modifiedSeconds": .number(Decimal(seconds)), "modifiedNanos": .number(475),
                "unknownA": .number(Decimal(a)), "unknownB": .number(Decimal(b)),
            ]
            snapshot.files[path] = try f.store.store(VaultWire.encode(fields))
            return snapshot
        }
        let base = try adding(0, 0, seconds: 1000)
        let a = try adding(1, 0, seconds: 1000)
        let b = try adding(0, 2, seconds: 900)
        let joint = try f.merge(base, a, b)
        let blob = try #require(joint.candidate.files[path])
        let fields = try VaultWire.fields(f.store.read(blob))
        #expect(fields["unknownA"] == .number(1) && fields["unknownB"] == .number(2))
        #expect(fields["modifiedSeconds"] == .number(900) && fields["modifiedNanos"] == .number(475))
        let opposite = try adding(2, 0, seconds: 2000)
        let conflict = try f.merge(base, a, opposite)
        #expect(conflict.conflicts.count == 1)
        #expect(conflict.working == a && conflict.candidate == opposite)
    }
}

extension VaultInteropStressTests {
    @Test func repeatedRawPathDoesNotProveAnAlreadyClaimedSourceWasUnclaimed() throws {
        let f = PlacementVault(), path = "inbox/资料.txt"
        var first = try f.snapshot(.original)
        let same = try f.store.store(Data("重复抵达".utf8))
        first.files[path] = same
        let firstClaim = try f.format.claim(
            snapshot: first, sourceCommit: VaultTestKit.h0,
            paths: [path], intakeID: scenarioID(300))
        var replaced = firstClaim.snapshot
        replaced.files[path] = same
        let record = try f.format.validate(firstClaim.snapshot)
        try f.format.verifyHistory(record, trees: [VaultTestKit.h0: first])
        #expect(throws: CloudTransportError.historyUnknown) {
            try f.format.verifyHistory(record, trees: [VaultTestKit.h0: replaced])
        }
        let complete = try f.format.promote(
            snapshot: replaced, intakeID: firstClaim.intake.id,
            destination: .lesson(scenarioID(4)), promotionID: scenarioID(301))
        let consumed = try f.format.validate(complete.snapshot)
        #expect(consumed.historyRequirements.keys.contains(VaultTestKit.h0))
        #expect(
            consumed.historyExclusions[VaultTestKit.h0] == [
                firstClaim.intake.path(in: f.manifest), complete.intake.path(in: f.manifest),
            ])
        #expect(throws: CloudTransportError.historyUnknown) {
            try f.format.verifyHistory(consumed, trees: [VaultTestKit.h0: complete.snapshot])
        }
        let next = try f.format.claim(
            snapshot: complete.snapshot, sourceCommit: VaultTestKit.h2,
            paths: [path], intakeID: scenarioID(302))
        let view = try f.format.validate(next.snapshot)
        let trees = [VaultTestKit.h0: first, VaultTestKit.h2: complete.snapshot]
        try f.format.verifyHistory(view, trees: trees)
        let staleRetry = try f.format.claim(
            snapshot: next.snapshot, sourceCommit: VaultTestKit.h0,
            paths: [path], intakeID: scenarioID(303), expected: [path: same])
        #expect(staleRetry.intake == complete.intake && staleRetry.snapshot == next.snapshot)
        #expect(view.claims.count == 1 && view.receipts.count == 1)
    }

    @Test func independentlyEditedBoardsRemainExchangeableAfterAStoreReopen() async throws {
        let f = PlacementVault(), lesson = scenarioID(4), note = scenarioID(700)
        let workspace = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/format-board-\(UUID())")
        let files = workspace.appendingPathComponent("content"), home = workspace.appendingPathComponent("private")
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileTree.ensure(files)
        try FileTree.ensure(home)
        let corpus = try f.snapshot(.original)
        for (path, ref) in corpus.files where path.hasPrefix("content/") {
            try FileTree.write(f.store.read(ref), path: String(path.dropFirst(8)), root: files)
        }
        func bytes(_ text: String, pan: Int, x: Double) throws -> Data {
            let fields: [String: Any] = [
                "version": 1, "hiddenIDs": [scenarioID(701).uuidString],
                "nodes": [
                    ["id": f.block.uuidString, "frame": [[14.25, -91.125], [336.0, 216.0]]],
                    ["id": note.uuidString, "frame": [[x, 10.5], [336.0, 216.0]], "privateText": text],
                ],
                "viewport": ["scale": 1.5, "translation": [pan, -31]],
                "selectedNoteID": note.uuidString,
            ]
            let bytes = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
            #if canImport(StudyCanvas)
            let native = try JSONDecoder().decode(CanvasLayout.self, from: bytes)
            return try JSONEncoder().encode(native)
            #else
            return bytes
            #endif
        }
        let baseData = try bytes("基础", pan: 20, x: 51.5)
        let oldData = try bytes("更早的副本", pan: 22, x: 52.75)
        let aData = try bytes("本机布局", pan: 123, x: 103.03125)
        let bData = try bytes("云端布局", pan: 812, x: -816.4375)
        let library = Library(root: files, home: home)
        _ = try await library.scan()
        _ = try await library.saveBoard(lesson, expected: nil, value: baseData)
        let start = try await library.saveBoard(lesson, expected: nil, value: oldData)
        let starter = try #require(start.boardCopies.first)
        let local = try await library.saveBoard(lesson, expected: baseData, value: aData)
        var remote = start
        remote.boards[lesson] = bData
        let scope = PersonalScope(progress: false, boards: true, times: false)
        let base = try f.format.projectPersonal(start, into: corpus, scope: scope, deviceID: scenarioID(10))
        let left = try f.format.projectPersonal(
            local, into: corpus, scope: scope, deviceID: scenarioID(10), previous: base)
        let right = try f.format.projectPersonal(
            remote, into: corpus, scope: scope, deviceID: scenarioID(11), previous: base)
        let open = try f.merge(base, left, right)
        let issue = try #require(open.conflicts.first)
        let kept = try f.merge(base, left, right, choices: [issue.id: .both])
        let installed = try f.format.applyPersonal(
            from: kept.candidate, to: local, scope: scope,
            deviceID: scenarioID(10), previous: left)
        #expect(installed.boardCopies.count == 2)
        #expect(installed.boardCopies.contains(starter))
        try FileTree.write(installed.encoded(), path: "personal.json", root: home)
        let reopened = Library(root: files, home: home)
        let persisted = try await reopened.scan().personal
        let active = try #require(persisted.boards[lesson])
        let other = try #require(persisted.boardCopies.first { $0.id != starter.id })
        #expect(try VaultBoard(local: active) == VaultBoard(local: bData))
        #expect(try VaultBoard(local: other.data) == VaultBoard(local: aData))
        #if canImport(StudyCanvas)
        let native = try JSONDecoder().decode(CanvasLayout.self, from: active)
        let nativeCopy = try JSONDecoder().decode(CanvasLayout.self, from: other.data)
        #expect(native.viewport.translation.x == 123 && native.selectedNoteID == note)
        #expect(native.nodes.last?.privateText == "云端布局" && native.frame(for: note)?.origin.x == -816.4375)
        #expect(nativeCopy.nodes.last?.privateText == "本机布局" && nativeCopy.frame(for: note)?.origin.x == 103.03125)
        print(
            "BOARD nativeCanvas=true persistedAlternatives=\(persisted.boardCopies.count) localViewport=\(native.viewport.translation.x)"
        )
        #else
        print("BOARD nativeCanvas=false persistedAlternatives=\(persisted.boardCopies.count)")
        #endif
        let swapped = try await reopened.exchangeBoard(other, expected: active)
        let returned = try await Library(root: files, home: home).scan().personal
        #expect(returned == swapped)
        #expect(try VaultBoard(local: #require(returned.boards[lesson])) == VaultBoard(local: aData))
        #expect(returned.boardCopies.contains(where: { $0.data == active }))
        #expect(returned.boardCopies.contains(starter))
        let published = try f.format.projectPersonal(
            returned, into: corpus, scope: scope, deviceID: scenarioID(10),
            previous: kept.candidate)
        let newDevice = try f.format.applyPersonal(
            from: published, to: Personal(), scope: scope, deviceID: scenarioID(80))
        #expect(newDevice.boardCopies.count == 2)
        let nextLayout = try #require(newDevice.boards[lesson])
        #expect(try VaultBoard(local: nextLayout) == VaultBoard(local: aData))
        #if canImport(StudyCanvas)
        let nextNative = try JSONDecoder().decode(CanvasLayout.self, from: nextLayout)
        #expect(nextNative.viewport.translation.x == 24 && nextNative.selectedNoteID == nil)
        #expect(nextNative.referencedIDs == [f.block])
        for copy in newDevice.boardCopies { _ = try JSONDecoder().decode(CanvasLayout.self, from: copy.data) }
        #endif
    }

    @Test func conflictingLegacyUUIDCasingCannotSilentlyDropOneTimestamp() throws {
        let f = VaultTestKit()
        var current = try f.make()
        let module = UUID(uuidString: "6ceaa6a0-b85c-4292-9f3c-e5582f4793b9")!
        current.files[f.path] = try f.store.store(
            Data(
                Markdown.make(
                    header: Header(id: module),
                    blocks: [(f.first, "内容")]
                ).utf8))
        var past = Personal()
        past.eventTimes = [
            "module:" + module.vaultString: Date(timeIntervalSinceReferenceDate: 7),
            "module:" + module.uuidString: Date(timeIntervalSinceReferenceDate: 8),
        ]
        #expect(throws: (any Error).self) {
            try f.format.projectPersonal(past, into: current, scope: .init(), deviceID: f.device)
        }
        #expect(past.eventTimes?.count == 2)
    }
}

extension VaultInteropStressTests {
    @Test func newOptionalValuesPreserveExactUnicodeAndRequiredCapabilitiesCannotBeSmuggled() throws {
        let f = PlacementVault()
        let ordinary = try f.snapshot(.original)
        func variant(_ text: String) throws -> VaultSnapshot {
            var manifest = f.manifest
            manifest.additional["optionalVendor"] = .object([
                "unicode": .text(text), "sequence": .array([.flag(false), .null, .number(Decimal(99))]),
            ])
            var next = ordinary
            next.files[VaultManifest.path] = try f.store.store(manifest.encoded())
            return next
        }
        let b = try variant("base"), l = try variant("cafe\u{301}"), r = try variant("café")
        let merged = try f.merge(b, l, r)
        let issue = try #require(merged.conflicts.first)
        #expect(merged.working == l && merged.candidate == r)
        let kept = try f.merge(b, l, r, choices: [issue.id: .local])
        #expect(kept.candidate.files[VaultManifest.path] == l.files[VaultManifest.path])
        var extra = f.manifest
        extra.requiredFeatures += ["future-identity-rules"]
        let unknown = try VaultWire.encode(extra.fields)
        #expect(throws: (any Error).self) { try VaultManifest.decode(unknown) }
        var bad = b
        bad.files[VaultManifest.path] = try f.store.store(unknown)
        #expect(throws: (any Error).self) { try f.merge(b, l, bad) }
        #expect(b.files[VaultManifest.path] != bad.files[VaultManifest.path])
    }

    @Test func firstStructuredUploadWithBorrowedIDIsRejectedEvenIfAnUnrelatedArrivalHadSameTitle() throws {
        let f = PlacementVault(), path = "inbox/文档.md"
        var raw = try f.snapshot(.original)
        let original = try Markdown.make(header: Header(id: f.module), blocks: [(scenarioID(901), "同编号不同来源")])
        raw.files[path] = try f.store.store(Data(original.utf8))
        let claimed = try f.format.claim(snapshot: raw, sourceCommit: VaultTestKit.h0, paths: [path])
        #expect(throws: (any Error).self) {
            try f.format.promote(
                snapshot: claimed.snapshot, intakeID: claimed.intake.id, destination: .lesson(scenarioID(5)))
        }
        let preserved = try f.format.validate(claimed.snapshot)
        #expect(preserved.claims.count == 1 && preserved.receipts.isEmpty)
        #expect(preserved.entities[f.module]?.path == PlacementVault.Place.original.directory + "/文档.md")
    }

    @Test func UUIDsFromDeletedContentCannotBecomeNewReviewEvents() throws {
        let scenario = LifecycleScenario()
        let snapshot = try scenario.snapshot(mask: 0)
        let invalid = VaultReviewEvent(
            id: scenario.f.block, subjectID: scenario.remaining, role: "block",
            date: Date(timeIntervalSinceReferenceDate: 30), result: .easy)
        #expect(throws: (any Error).self) {
            try scenario.f.format.recording(invalid, in: snapshot, scope: .init())
        }
    }

    @Test func absenceOfAllRestoredBodiesBlocksOnlyTheirGroupAndCanReturnToHistory() throws {
        let scenario = LifecycleScenario()
        let base = try scenario.snapshot(mask: 0)
        var left = try scenario.snapshot(mask: 1)
        let right = try scenario.snapshot(mask: 6)
        let independent = "content/C/U/B/独立.md"
        left.files[independent] = try scenario.f.store.store(
            Data(
                Markdown.make(
                    header: Header(id: scenarioID(801)), blocks: [(scenarioID(802), "另一课次独立改动")]
                ).utf8))
        let paused = try scenario.f.merge(base, left, right)
        let issue = try #require(paused.conflicts.first)
        #expect(issue.needsHistoricalVersion == true)
        #expect(paused.candidate.files[independent] == left.files[independent])
        #expect(paused.candidate.files[scenario.path] == right.files[scenario.path])
        #expect(throws: ContentError.self) {
            try scenario.f.merge(base, left, right, choices: [issue.id: .local])
        }
        let choice = try scenario.f.merge(base, left, right, choices: [issue.id: .remote])
        #expect(choice.conflicts.isEmpty)
        let old = try scenario.initial()
        let restored = try scenario.f.format.restore(
            snapshot: choice.candidate, historical: old,
            entityID: scenario.f.block, baseCommit: VaultTestKit.h3)
        let index = try scenario.f.format.validate(restored)
        try scenario.f.format.verifyHistory(
            index,
            trees: [
                VaultTestKit.h0: old, VaultTestKit.h1: base,
                VaultTestKit.h3: choice.candidate,
            ])
        #expect(index.entities[scenario.f.block] != nil)
        #expect(index.restores.count == 3)
        #expect(restored.files[independent] == left.files[independent])
    }
}
