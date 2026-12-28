import Foundation
import StudyCore
import Testing

@testable import StudyStore

/// Every scenario uses a separate pair of filesystem roots and a deterministic
/// in-memory Git / LFS graph. No user's repository, credentials or files.
@Suite struct ArchiveIdentityTests {
    private let bytes = Data("original item".utf8)
    private let oldDate = Date(timeIntervalSince1970: 7)
    private let newDate = Date(timeIntervalSince1970: 73)

    private func fixture(_ options: SyncOptions = .init(), typed: Bool = false) async throws
        -> (Lab, Lesson, CloudAsset, URL)
    {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        let input = lab.root.deletingLastPathComponent().appendingPathComponent("sample.txt")
        try bytes.write(to: input)
        let attached = try await lab.store.attach([input], lesson: lesson.id)
        if typed {
            let doc = try #require(attached.catalog.lessons.first?.modules.first { $0.header.kind == "attachment" })
            let header = Header(id: doc.id, kind: "attachment", source: "附件/sample.txt")
            let text = "[原件](附件/sample.txt)\n" + Self.example + "\n![再看](附件/sample.txt)"
            let body = try Markdown.make(header: header, blocks: [(doc.blocks[0].id, text)])
                .replacingOccurrences(of: "<!-- module {", with: "<!-- module {\"unknown\":{\"keep\":true},")
                .replacingOccurrences(of: "\n", with: "\r\n")
            try Data(body.utf8).write(to: lab.root.appendingPathComponent(doc.path))
            _ = try await lab.store.scan(rebuild: true)
        }
        try await lab.connect(options: options)
        let ref = try #require(try await lab.store.cloudSummary().assets.first)
        return (lab, try await lab.current(), ref, input)
    }

    private static let example = "\u{60}[示例](附件/sample.txt)\u{60}\n~~~txt\n[代码](附件/sample.txt)\n~~~"

    @Test(arguments: [false, true])
    func archivedModuleFollowsRenamedUUIDEvenAfterPathReuse(_ online: Bool) async throws {
        let (source, lesson, item, input) = try await fixture(typed: true)
        let lab = online ? try Lab(source.hub) : source
        if online { try await lab.connect() }
        let module = try #require(lesson.modules.first { $0.header.kind == "attachment" })
        let archived = try await lab.store.trash([module.id])
        let entry = try #require(archived.personal.trash.first)
        #expect(entry.archive?.dependencies == [.init(id: item.id, relativePath: item.attachment.relativePath)])
        _ = try await lab.coordinator.synchronize()
        _ = try await lab.store.renameOriginal(item.id, to: "新名字 (1).txt")
        try Data("replacement".utf8).write(to: input)
        _ = try await lab.store.attach([input], lesson: lesson.id)
        let synced = try await lab.coordinator.synchronize()
        let original = try #require(synced.assets.first { $0.id == item.id })
        let fresh = try #require(synced.assets.first { $0.id != item.id })
        #expect(fresh.path == item.path && original.path != item.path)
        let restored = try await lab.reopen().library.recoverTrash(entry.id)
        let text = try #require(restored.catalog.lessons.flatMap(\.modules).first { $0.id == module.id })
        #expect(text.blocks.flatMap(\.attachments) == [original.path, original.path])
        #expect(text.header.source == "附件/新名字 (1).txt")
        #expect(text.source.contains("\"unknown\":{\"keep\":true}"))
        #expect(text.source.contains(Self.example.replacingOccurrences(of: "\n", with: "\r\n")))
        #expect(text.source.contains("新名字 %281%29.txt"))
        #expect(restored.onlineAttachments.contains(original.path) == online)
        let final = try await lab.reopen().synchronize()
        #expect(final.phase == .synced && final.assets.count == 2)
        let published = await lab.hub.visible()
        #expect(published["content/" + original.path] == bytes)
        #expect(published["content/" + fresh.path] != bytes)
    }

    @Test func absentDependencyCannotBeReplacedBySameBytesAndName() async throws {
        let (lab, lesson, old, input) = try await fixture()
        let module = try #require(lesson.modules.first { $0.header.kind == "attachment" })
        let archived = try await lab.store.trash([module.id])
        let entry = try #require(archived.personal.trash.first)
        _ = try await lab.store.deleteOriginal(old.id)
        _ = try await lab.coordinator.synchronize()
        _ = try await lab.store.attach([input], lesson: lesson.id)
        let fresh = try #require(try await lab.coordinator.synchronize().assets.first)
        #expect(
            old.id != fresh.id && old.path == fresh.path
                && old.attachment.contentHash == fresh.attachment.contentHash)
        let prior = try await lab.store.scan()
        await #expect(throws: ContentError.self) { try await lab.store.recoverTrash(entry.id) }
        let retained = try await lab.reopen().library.scan()
        #expect(prior.personal == retained.personal && retained.catalog.identities[module.id] == nil)
        #expect(try Data(contentsOf: lab.root.appendingPathComponent(fresh.path)) == bytes)
        let archivedFile = lab.home.appendingPathComponent("trash/\(entry.id)/" + module.path)
        #expect(try Data(contentsOf: archivedFile) == Data(module.source.utf8))
    }

    @Test(arguments: [true, false], [true, false])
    func timeOverrideFollowsOnlyItsIDAcrossDeletionAndSamePathReuse(
        _ publishFirst: Bool, _ shared: Bool
    ) async throws {
        let options = SyncOptions(personal: shared ? .init() : .none)
        let (lab, lesson, old, input) = try await fixture(options)
        let before = try await lab.store.scan()
        _ = try await lab.store.setEventTime(
            path: old.path, expected: #require(before.fileTimes[old.path]), to: oldDate)
        _ = try await lab.coordinator.synchronize()
        let peer = try Lab(lab.hub)
        try await peer.connect(options: options)
        if !shared {
            let view = try await peer.store.scan()
            _ = try await peer.store.setEventTime(
                path: old.path, expected: #require(view.fileTimes[old.path]), to: oldDate)
        }
        let deleted = try await lab.store.deleteOriginal(old.id)
        let token = try #require(deleted.personal.trash.first?.id)
        #expect(deleted.personal.detachedAttachmentTimes == [old.id: oldDate])
        if publishFirst {
            _ = try await lab.coordinator.synchronize()
            _ = try await peer.coordinator.synchronize()
        }
        let replaced = try await lab.store.attach([input], lesson: lesson.id)
        let row = try #require(try await lab.store.cloudSummary().assets.first)
        #expect(row.path == old.path && row.id != old.id && replaced.fileTimes[row.path]?.source == .file)
        _ = try await lab.store.setEventTime(
            path: row.path, expected: #require(replaced.fileTimes[row.path]), to: newDate)
        let synced = try await lab.reopen().synchronize()
        #expect(synced.phase == .synced && synced.assets.first?.id == row.id)
        _ = try await peer.coordinator.synchronize()
        let observed = try await peer.store.scan()
        #expect(observed.personal.detachedAttachmentTimes?[old.id] == oldDate)
        #expect(observed.fileTimes[row.path]?.date != oldDate)
        #expect((observed.fileTimes[row.path]?.date == newDate) == shared)
        let published = await lab.hub.visible()
        #expect((published["state/time-overrides/" + old.id.vaultString + ".json"] != nil) == shared)
        #expect((published["state/time-overrides/" + row.id.vaultString + ".json"] != nil) == shared)
        _ = try await lab.store.renameOriginal(row.id, to: "replacement.txt")
        let restored = try await lab.store.recoverTrash(token)
        #expect(restored.fileTimes[old.path]?.date == oldDate)
        #expect(restored.fileTimes[lesson.path + "/附件/replacement.txt"]?.date == newDate)
        #expect(restored.personal.detachedAttachmentTimes == nil)
        _ = try await lab.coordinator.synchronize()
        _ = try await peer.reopen().synchronize()
        let second = try await peer.store.scan()
        #expect(second.fileTimes[old.path]?.date == oldDate)
        #expect(second.personal.detachedAttachmentTimes == nil)
    }

    @Test func unrelatedRestoreCannotResurrectRemovedIDAtAnOccupiedPath() async throws {
        let (lab, lesson, old, input) = try await fixture()
        let module = try #require(lesson.modules.first { $0.header.kind != "attachment" })
        let file = lab.root.appendingPathComponent(module.path)
        let renamed = file.deletingPathExtension().appendingPathExtension("MD")
        try FileManager.default.moveItem(at: file, to: renamed)
        let before = try await lab.store.scan(rebuild: true)
        #expect(before.catalog.identities[module.id]?.hasSuffix(".MD") == true)
        let archived = try await lab.store.trash([module.id])
        let token = try #require(archived.personal.trash.first?.id)
        _ = try await lab.store.deleteOriginal(old.id)
        try Data("replacement".utf8).write(to: input)
        _ = try await lab.store.attach([input], lesson: lesson.id)
        let row = try #require(try await lab.store.cloudSummary().assets.first)
        #expect(row.id != old.id && row.path == old.path)
        let restored = try await lab.store.recoverTrash(token)
        #expect(restored.catalog.identities[module.id] == before.catalog.identities[module.id])
        #expect(try await lab.store.cloudSummary().assets.map(\.id) == [row.id])
        let committed = try await lab.reopen().synchronize()
        #expect(committed.assets.map(\.id) == [row.id] && committed.conflicts.isEmpty)
    }

    @Test func oldUndatedReceiptCannotHideTheDateOfAnIdenticalNewOriginal() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try FileTree.read(SyncFixtures.vault))
        try await lab.connect()
        let previous = try #require(try await lab.store.cloudSummary().assets.first)
        let old = try await lab.coordinator.hydrate(previous.id)
        let input = lab.root.deletingLastPathComponent().appendingPathComponent(old.lastPathComponent)
        try Data(contentsOf: old).write(to: input)
        try FileMoment(date: newDate).install(on: input)
        #expect(try await lab.store.scan().undated.contains(previous.path))
        _ = try await lab.store.deleteOriginal(previous.id)
        let current = try await lab.store.attach([input], lesson: previous.lessonID)
        #expect(
            current.fileTimes[previous.path]?.date == newDate && current.fileTimes[previous.path]?.source == .file)
        let state = try await lab.reopen().synchronize()
        let replacement = try #require(state.assets.first)
        #expect(
            replacement.id != previous.id && replacement.attachment.contentHash == previous.attachment.contentHash)
        #expect(try await lab.store.scan().fileTimes[previous.path]?.date == newDate)
    }
}

extension ArchiveIdentityTests {
    @Test(arguments: [false, true])
    func privateBackupRestoresStableResidentOriginalIntoUnboundLibrary(_ lfs: Bool) async throws {
        let (lab, lesson, item, _) = try await fixture(.init(automatic: true, gitThreshold: lfs ? 1 : 16 << 20))
        try await lab.store.pinOriginal(item.id, pinned: true)
        var entry = ProgressEntry()
        entry.note = "only-private-test-note"
        _ = try await lab.store.record(lesson.id, expected: .init(), value: entry)
        let info = try await lab.store.cloudSummary()
        let binding = try #require(info.binding)
        #expect(!info.pending.isEmpty && info.assets.first?.pinned == true)
        let directory = lab.home.deletingLastPathComponent()
        let publication = directory.appendingPathComponent("public")
        try await lab.store.export(to: publication, includePersonal: false)
        let shared = try FileTree.read(publication)
        #expect(shared[item.path] == bytes)
        #expect(!shared.keys.contains { $0 == "backup.json" || $0.hasPrefix("private/") || $0.hasPrefix("Cloud/") })
        #expect(!shared.values.contains { $0.range(of: Data(entry.note.utf8)) != nil })
        let archive = directory.appendingPathComponent("private.reviewbackup")
        try await lab.store.export(to: archive, includePersonal: true)
        let raw = try String(contentsOf: archive.appendingPathComponent("backup.json"), encoding: .utf8)
        for value in [
            "test-scope", binding.id.vaultString, binding.deviceID.vaultString, "pinned",
            "keepOffline", "cacheCopy", "confirmedCommit", "authorization", "sequence",
        ] {
            #expect(!raw.lowercased().contains(value.lowercased()))
        }
        let fresh = try Lab(MemoryRemote())
        let plan = try await fresh.store.previewRestore(from: archive)
        let image = try await fresh.store.restore(plan)
        #expect(image.personal.entry(lesson.id) == entry)
        let local = try await fresh.store.cloudSummary()
        #expect(local.binding == nil && local.pending.isEmpty && !local.pendingBatch && !local.pendingOperation)
        let original = try #require(local.assets.first)
        #expect(original.id == item.id && original.attachment == item.attachment && original.blob == item.blob)
        #expect(original.isLocal && !original.confirmed && !original.pinned && !original.cacheCopy)
        #expect(try Data(contentsOf: fresh.root.appendingPathComponent(item.path)) == bytes)
        let repeated = try await fresh.store.restore(fresh.store.previewRestore(from: archive))
        #expect(repeated.point == nil)
        let renamed = try await fresh.store.renameOriginal(item.id, to: "renamed.txt")
        let reversed = try await fresh.store.undo(#require(renamed.point))
        #expect(reversed.catalog.lessons.first?.attachments == [item.path])
        await fresh.hub.setup(try emptyVault())
        try await fresh.connect()
        let rebound = try await fresh.store.cloudSummary()
        #expect(rebound.assets.map(\.id) == [item.id] && rebound.assets.first?.isLFS == lfs)
        #expect(rebound.binding?.id != binding.id && rebound.binding?.options.automatic == false)
        let peer = try Lab(fresh.hub)
        try await peer.connect()
        let ready = try await peer.coordinator.hydrate(item.id)
        #expect(try Data(contentsOf: ready) == bytes)
    }

    @Test func samePathAndBytesStillRestoreAndUndoExactOwnerAcrossCommits() async throws {
        let (lab, lesson, old, input) = try await fixture()
        let archive = lab.home.deletingLastPathComponent().appendingPathComponent("version-1")
        try await lab.store.export(to: archive, includePersonal: true)
        _ = try await lab.store.deleteOriginal(old.id)
        _ = try await lab.store.attach([input], lesson: lesson.id)
        let changed = try #require(try await lab.coordinator.synchronize().assets.first)
        #expect(old.id != changed.id && old.path == changed.path && old.blob == changed.blob)
        let restoration = try await lab.store.restore(lab.store.previewRestore(from: archive))
        let point = try #require(restoration.point)
        let published = try await lab.reopen().synchronize()
        #expect(published.phase == .synced && published.assets.map(\.id) == [old.id])
        _ = try await lab.store.undo(point)
        let final = try await lab.reopen().synchronize()
        #expect(final.phase == .synced && final.assets.map(\.id) == [changed.id])
        #expect(try Data(contentsOf: lab.root.appendingPathComponent(old.path)) == bytes)
    }

    @Test func preConnectionAssignmentAndUndoNeverRemoveTheOnlyCopy() async throws {
        let lab = try Lab(MemoryRemote())
        let lesson = try await lab.seed()
        let input = lab.root.deletingLastPathComponent().appendingPathComponent("lesson.txt")
        try bytes.write(to: input)
        let created = try await lab.store.attach([input], lesson: lesson.id)
        let doc = try #require(created.catalog.lessons.first?.modules.first { $0.header.kind == "attachment" })
        let path = try #require(doc.blocks.first?.attachments.first)
        let archived = try await lab.store.trash([doc.id])
        let ref = try #require(archived.personal.trash.first?.archive?.dependencies?.first)
        #expect(try await lab.store.cloudSummary().assets.map(\.id) == [ref.id])
        let restored = try await lab.store.undo(#require(archived.point))
        #expect(restored.catalog.identities[doc.id] == doc.path)
        #expect(try Data(contentsOf: lab.root.appendingPathComponent(path)) == bytes)
        let redone = try await lab.store.undo(#require(restored.point))
        let token = try #require(redone.personal.trash.first?.id)
        let first = lab.home.deletingLastPathComponent().appendingPathComponent("before-connection")
        try await lab.store.export(to: first, includePersonal: true)
        let other = try Lab(MemoryRemote())
        _ = try await other.store.restore(other.store.previewRestore(from: first))
        _ = try await other.store.renameOriginal(ref.id, to: "changed.txt")
        let live = try await other.store.recoverTrash(token)
        #expect(
            live.catalog.lessons.flatMap(\.modules).first { $0.id == doc.id }?.referencedOriginals == [
                "附件/changed.txt"
            ])
    }

    @Test func updatedBytesAndUnrelatedPrivateEditSurviveUndo() async throws {
        let (lab, lesson, item, _) = try await fixture()
        let url = lab.root.appendingPathComponent(item.path)
        let updated = Data("a local edit made before deletion".utf8)
        try updated.write(to: url)
        let current = try await lab.store.scan(rebuild: true)
        _ = try await lab.store.setEventTime(
            path: item.path, expected: #require(current.fileTimes[item.path]), to: oldDate)
        let removal = try await lab.store.deleteOriginal(item.id)
        var comment = ProgressEntry()
        comment.note = "a later independent edit"
        _ = try await lab.store.record(lesson.id, expected: .init(), value: comment)
        let restored = try await lab.store.undo(#require(removal.point))
        #expect(restored.personal.detachedAttachmentTimes == nil)
        #expect(restored.personal.entry(lesson.id) == comment && restored.fileTimes[item.path]?.date == oldDate)
        #expect(try Data(contentsOf: url) == updated)
        let final = try await lab.reopen().synchronize()
        #expect(final.assets.map(\.id) == [item.id])
        #expect(await lab.hub.visible()["content/" + item.path] == updated)
    }
}

extension ArchiveIdentityTests {
    @Test func legacyBackupRemainsReadableButMalformedIdentityExtensionCannotBeIgnored() async throws {
        let (lab, lesson, item, _) = try await fixture(.init(gitThreshold: 1))
        let backup = lab.home.deletingLastPathComponent().appendingPathComponent("archive")
        try await lab.store.export(to: backup, includePersonal: true)
        let descriptor = backup.appendingPathComponent("backup.json")
        let fields = try VaultWire.fields(Data(contentsOf: descriptor))
        let fresh = try Lab(MemoryRemote())
        let prior = try await fresh.seed("本机原资料")
        let valid = ArchivedOriginal(item)
        for corruption in 0..<6 {
            var modified = fields
            var asset = item
            var list = [valid]
            switch corruption {
            case 0: list = []
            case 1: list = [valid, valid]
            case 2:
                asset.attachment.attachmentId = lesson.id
                list = [ArchivedOriginal(asset)]
            case 3:
                asset.attachment.byteLength += 1
                list = [ArchivedOriginal(asset)]
            case 4:
                asset.blob = .init(oid: String(repeating: "e", count: 40), size: item.blob.size)
                list = [ArchivedOriginal(asset)]
            default: break
            }
            let encoded = try VaultWire.encode(list)
            modified["originals"] = try JSONDecoder().decode(VaultValue.self, from: encoded)
            modified["originalsDigest"] = corruption == 5 ? nil : .text(Digest.of(encoded))
            try VaultWire.encode(modified).write(to: descriptor)
            await #expect(throws: (any Error).self) { try await fresh.store.previewRestore(from: backup) }
            #expect(try await fresh.current().id == prior.id)
        }
        var legacy = fields
        legacy["originals"] = nil
        legacy["originalsDigest"] = nil
        try VaultWire.encode(legacy).write(to: descriptor)
        let restored = try await fresh.store.restore(fresh.store.previewRestore(from: backup))
        #expect(restored.catalog.lessons.first?.id == lesson.id)
        #expect(try Data(contentsOf: fresh.root.appendingPathComponent(item.path)) == bytes)
        #expect(try await fresh.store.cloudSummary().binding == nil)
    }

    @Test func missingLocalFileIsNotAnOnlinePlaceholderOrReusableUUID() async throws {
        let lab = try Lab(MemoryRemote())
        let lesson = try await lab.seed()
        let input = lab.root.deletingLastPathComponent().appendingPathComponent("local.txt")
        try bytes.write(to: input)
        let added = try await lab.store.attach([input], lesson: lesson.id)
        let module = try #require(added.catalog.lessons.first?.modules.first { $0.header.kind == "attachment" })
        let archived = try await lab.store.trash([module.id])
        let token = try #require(archived.personal.trash.first?.id)
        let item = try #require(try await lab.store.cloudSummary().assets.first)
        try FileManager.default.removeItem(at: lab.root.appendingPathComponent(item.path))
        let view = try await lab.store.scan(rebuild: true)
        #expect(view.onlineAttachments.isEmpty && view.catalog.lessons.first?.attachments.isEmpty == true)
        let destination = lab.root.deletingLastPathComponent().appendingPathComponent("incomplete")
        await #expect(throws: SyncIssue.missing(item.path)) {
            try await lab.store.export(to: destination, includePersonal: true)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        _ = try await lab.store.attach([input], lesson: lesson.id)
        let replacement = try #require(try await lab.store.cloudSummary().assets.first)
        #expect(replacement.id != item.id && replacement.path == item.path)
        await #expect(throws: ContentError.self) { try await lab.store.recoverTrash(token) }
    }

    @Test func stalePreviewDoesNotUndoADevicePinOrTreatAnUnhydratedVersionAsResident() async throws {
        let (lab, _, item, _) = try await fixture()
        let archive = lab.home.deletingLastPathComponent().appendingPathComponent("source")
        try await lab.store.export(to: archive, includePersonal: true)
        let plan = try await lab.store.previewRestore(from: archive)
        try await lab.store.pinOriginal(item.id, pinned: true)
        await #expect(throws: ContentError.self) { try await lab.store.restore(plan) }
        #expect(try await lab.store.cloudSummary().assets.first?.pinned == true)
        let peer = try Lab(lab.hub)
        try await peer.connect()
        let destination = peer.home.deletingLastPathComponent().appendingPathComponent("incomplete")
        await #expect(throws: SyncIssue.waitingForDownload([item.path])) {
            try await peer.store.export(to: destination, includePersonal: true)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let fromDisk = try await peer.store.restore(peer.store.previewRestore(from: archive))
        #expect(fromDisk.onlineAttachments.isEmpty)
        #expect(try Data(contentsOf: peer.root.appendingPathComponent(item.path)) == bytes)
    }

    @Test func provisionalIDIsAdoptedOnlyDuringFirstMigration() throws {
        let f = VaultTestKit()
        let provisional = try f.make(asset: true)
        var accepted = provisional
        let winner = UUID()
        try f.addAsset("测试原件", to: &accepted, id: winner)
        var local = Personal()
        let key = CloudAsset.key(f.lesson, "附件/原件.txt")
        local.eventTimes = [key: oldDate]
        let lesson = String(f.lessonPath.dropFirst(8))
        let path = String(f.path.dropFirst(8))
        let metadata = TrashArchive(
            kind: .module, parent: f.lesson, subject: f.module, file: path,
            dependencies: [.init(id: f.asset, relativePath: "附件/原件.txt")])
        local.trash = [
            .init(
                id: UUID(), lesson: f.lesson, title: "讲义", date: newDate, directory: lesson,
                files: [path: Digest.of(Data(try f.text(f.path, provisional).utf8))], archive: metadata)
        ]
        let migrated = try f.format.applyPersonal(
            from: accepted, to: local, scope: .none, deviceID: f.device,
            previous: provisional, migratingAttachments: true)
        #expect(migrated.trash.first?.archive?.dependencies?.first?.id == winner)
        #expect(migrated.eventTimes?[key] == oldDate && migrated.detachedAttachmentTimes == nil)
        let later = try f.format.applyPersonal(
            from: accepted, to: local, scope: .none, deviceID: f.device,
            previous: provisional)
        #expect(later.trash.first?.archive?.dependencies?.first?.id == f.asset)
        #expect(later.eventTimes == nil && later.detachedAttachmentTimes == [f.asset: oldDate])
    }

    @Test func historyUsesTypedSourceEvenWithoutInlineLinks() throws {
        let f = VaultTestKit()
        var past = try f.make(asset: true)
        let content = try Markdown.make(
            header: .init(id: f.module, kind: "text", source: "附件/原件.txt"),
            blocks: [(f.first, "历史正文"), (f.second, "代码示例")])
        past.files[f.path] = try f.store.store(Data(content.utf8))
        var current = past
        let renamed = "附件/现在.txt"
        current.files[f.lessonPath + "/" + renamed] = current.files.removeValue(forKey: f.original)
        var registry = try #require(f.format.validate(past).registries[f.lesson])
        registry.attachments[0].relativePath = renamed
        current.files[f.registry] = try f.store.store(registry.encoded())
        current.files[f.path] = try f.document("新正文")
        let result = try f.format.restore(
            snapshot: current, historical: past, entityID: f.module, baseCommit: VaultTestKit.h1)
        let document = try Markdown.parse(f.text(f.path, result), at: f.path)
        #expect(document.header.source == renamed && document.blocks.first?.text == "历史正文")
        #expect(
            result.files[f.original] == nil && result.files[f.lessonPath + "/" + renamed] == past.files[f.original])
    }
}

extension ArchiveIdentityTests {
    @Test func privateArchiveAcceptsDeepContentAndRejectsUnexpectedNewFiles() async throws {
        let lab = try Lab(MemoryRemote())
        let lesson = try await lab.seed()
        let path = lesson.path + "/附件/a/b/c/d/e/f/g/deep.txt"
        #expect(path.split(separator: "/").count == 12)
        let file = try FileTree.target(path, root: lab.root, create: true)
        try bytes.write(to: file)
        try FileMoment(date: oldDate).install(on: file)
        let receipt = try await lab.store.trash([lesson.id])
        let item = try #require(receipt.personal.trash.first)
        let archived = lab.home.appendingPathComponent("trash/\(item.id)/" + path)
        try FileMoment(date: newDate).install(on: archived)
        let folder = lab.home.deletingLastPathComponent().appendingPathComponent("full")
        try await lab.store.export(to: folder, includePersonal: true)
        let other = try Lab(MemoryRemote())
        let outdated = try await other.store.previewRestore(from: folder)
        let extra = folder.appendingPathComponent("README.md")
        try bytes.write(to: extra)
        await #expect(throws: ContentError.self) { try await other.store.restore(outdated) }
        try FileManager.default.removeItem(at: extra)
        let valid = try await other.store.previewRestore(from: folder)
        try bytes.write(to: folder.appendingPathComponent(".DS_Store"))
        _ = try await other.store.restore(valid)
        let recovered = try await other.store.recoverTrash(item.id)
        #expect(try Data(contentsOf: other.root.appendingPathComponent(path)) == bytes)
        #expect(recovered.fileTimes[path]?.date == oldDate)
    }

    @Test func preConnectionManagerPreservesIDWithoutFixingInitialStoragePolicy() async throws {
        let lab = try Lab(MemoryRemote())
        let lesson = try await lab.seed()
        let input = lab.root.deletingLastPathComponent().appendingPathComponent("local.txt")
        try bytes.write(to: input)
        _ = try await lab.store.attach([input], lesson: lesson.id)
        let initial = try #require(try await lab.store.localOriginals().first)
        #expect(!initial.isLFS && initial.pendingStorageChoice == true)
        let action = try await lab.store.deleteOriginal(initial.id)
        #expect(action.onlineAttachments.isEmpty && action.personal.pendingTrashDownloads.isEmpty)
        let recovered = try await lab.store.undo(#require(action.point))
        #expect(recovered.catalog.lessons.first?.attachments == [initial.path])
        #expect(try await lab.store.localOriginals().map(\.id) == [initial.id])
        let archive = lab.home.deletingLastPathComponent().appendingPathComponent("local-backup")
        try await lab.store.export(to: archive, includePersonal: true)
        let second = try Lab(MemoryRemote())
        _ = try await second.store.restore(second.store.previewRestore(from: archive))
        let local = try #require(try await second.store.localOriginals().first)
        #expect(local.id == initial.id && local.pendingStorageChoice == true)
        await second.hub.setup(try emptyVault())
        try await second.connect(options: .init(gitThreshold: 1))
        let bound = try #require(try await second.store.cloudSummary().assets.first)
        #expect(bound.id == initial.id && bound.isLFS && bound.pendingStorageChoice != true)
    }
}

extension ArchiveIdentityTests {
    @Test func collidingArchivedOriginalIDIsRejectedBeforeAnyFolderIsRestored() async throws {
        let (lab, lesson, item, _) = try await fixture()
        let removed = try await lab.store.trash([lesson.id])
        var prior = removed.personal
        let token = try #require(prior.trash.first?.id)
        var forged = item
        forged.attachment.attachmentId = lesson.id
        prior.trash[0].archive?.originals = [ArchivedOriginal(forged)]
        let bytesBefore = try prior.encoded()
        try FileTree.write(bytesBefore, path: "personal.json", root: lab.home)
        await #expect(throws: ContentError.self) { try await lab.store.recoverTrash(token) }
        #expect(try FileTree.value("personal.json", root: lab.home) == bytesBefore)
        #expect(!FileManager.default.fileExists(atPath: lab.root.appendingPathComponent(item.path).path))
        let archived = lab.home.appendingPathComponent("trash/\(token)/" + item.path)
        #expect(try Data(contentsOf: archived) == bytes)
    }

    @Test func unfamiliarNestedRecoveryRestrictionsNeverDisappearOnSave() async throws {
        let (lab, lesson, _, _) = try await fixture()
        let doc = try #require(lesson.modules.first { $0.header.kind == "attachment" })
        let removed = try await lab.store.trash([doc.id])
        let original = try removed.personal.encoded()
        let text = String(decoding: original, as: UTF8.self)
        let altered = text.replacingOccurrences(
            of: "\"dependencies\":[{", with: "\"dependencies\":[{\"futureGuard\":true,")
        #expect(altered != text)
        let modified = Data(altered.utf8)
        try FileTree.write(modified, path: "personal.json", root: lab.home)
        await #expect(throws: ContentError.self) { try await lab.store.scan() }
        #expect(try FileTree.value("personal.json", root: lab.home) == modified)
    }
}

extension ArchiveIdentityTests {
    @Test(arguments: [false, true], [false, true])
    func timeRestorePermissionDoesNotPassToAnotherOriginal(_ legacy: Bool, _ replace: Bool) async throws {
        let (lab, lesson, old, input) = try await fixture()
        for date in [oldDate, nil, newDate] {
            let view = try await lab.store.scan()
            _ = try await lab.store.setEventTime(
                path: old.path, expected: #require(view.fileTimes[old.path]), to: date)
            if date != newDate { _ = try await lab.coordinator.synchronize() }
        }
        let mutation = try #require(try await lab.store.cloudSummary().pending.first)
        let change = try #require(mutation.entries.first)
        let hash = try #require(change.privateRevision)
        let files = CloudFiles(home: lab.home)
        var revision = try JSONDecoder().decode(LocalStudyRevision.self, from: files.privateRevision(hash))
        #expect(revision.timeOwners == [old.key: old.id])
        if legacy {
            // Model a pre-extension queue without forging a new permission.
            revision.timeOwners = nil
            let original = try CloudFiles.encode(revision)
            let digest = Digest.of(original)
            try files.storePrivateRevision(original, digest: digest)
            let prior = CloudMutation.Entry(
                path: change.path, entities: change.entities, before: change.before, after: change.after,
                size: Int64(original.count), object: change.object, privateRevision: digest)
            let queue = CloudMutation(
                id: mutation.id, key: mutation.key, revision: mutation.revision, baseCommit: mutation.baseCommit,
                kind: mutation.kind, date: mutation.date, entries: [prior], assetMoves: mutation.assetMoves,
                witnessedSnapshots: mutation.witnessedSnapshots)
            try files.put(queue, queue.path)
        }
        if replace {
            _ = try await lab.store.deleteOriginal(old.id)
            _ = try await lab.store.attach([input], lesson: lesson.id)
        }
        if legacy && replace {
            let prior = await lab.hub.current
            await #expect(throws: ContentError.self) { try await lab.reopen().synchronize() }
            #expect(await lab.hub.current == prior)
            #expect(try await lab.store.scan().personal.detachedAttachmentTimes?[old.id] == newDate)
            #expect(try await !lab.store.cloudSummary().pending.isEmpty)
            return
        }
        let summary = try await lab.reopen().synchronize()
        #expect(summary.phase == .synced)
        let remote = await lab.hub.visible()
        let prefix = "state/time-overrides/"
        #expect(remote[prefix + old.id.vaultString + ".json"] != nil)
        if replace {
            let occupant = try #require(summary.assets.first)
            #expect(occupant.id != old.id && occupant.path == old.path)
            #expect(remote[prefix + occupant.id.vaultString + ".json"] == nil)
        }
    }
}

extension ArchiveIdentityTests {
    @Test func anExternalEditBeforeRenamingIsTheVersionThatCanBeUndoneAfterSync() async throws {
        let (lab, _, old, _) = try await fixture()
        let replacement = Data("updated before rename".utf8)
        let original = lab.root.appendingPathComponent(old.path)
        try replacement.write(to: original)
        _ = try await lab.store.scan(rebuild: true)
        let renamed = try await lab.store.renameOriginal(old.id, to: "updated.txt")
        let accepted = try await lab.coordinator.synchronize()
        #expect(accepted.assets.first?.attachment.contentHash.hex == Digest.of(replacement))
        _ = try await lab.store.undo(#require(renamed.point))
        let restored = try await lab.reopen().synchronize()
        #expect(restored.assets.map(\.id) == [old.id] && restored.assets.first?.path == old.path)
        #expect(try Data(contentsOf: original) == replacement)
        #expect(await lab.hub.visible()["content/" + old.path] == replacement)
    }

    @Test func noExportCanPresentAPointerAsTheOriginal() async throws {
        let lab = try Lab(MemoryRemote())
        let lesson = try await lab.seed()
        let path = lesson.path + "/附件/sample.txt"
        let url = try FileTree.target(path, root: lab.root, create: true)
        let pointer = try LFSPointer(oid: Digest.of(bytes), size: Int64(bytes.count))
        try pointer.data.write(to: url)
        for includePersonal in [false, true] {
            let target = lab.home.deletingLastPathComponent().appendingPathComponent("incomplete")
            await #expect(throws: CloudTransportError.invalidPointer) {
                try await lab.store.export(to: target, includePersonal: includePersonal)
            }
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
        #expect(try Data(contentsOf: url) == pointer.data)
    }
}

extension ArchiveIdentityTests {
    @Test func archivedModuleDoesNotFollowAnOriginalIntoADifferentLesson() async throws {
        let (lab, lesson, item, input) = try await fixture(typed: true)
        let originalDoc = try #require(lesson.modules.first { $0.header.kind == "attachment" })
        let linked = try #require(lesson.modules.first { $0.header.kind != "attachment" })
        _ = try await lab.store.edit(
            module: linked.id, block: linked.blocks[0].id, expected: linked.blocks[0].text,
            text: "[课堂资料](附件/sample.txt)")
        let destination = UUID()
        _ = try await lab.store.create(.lesson(unit: lesson.unit.id), title: "其他课次", id: destination)
        _ = try await lab.coordinator.synchronize()
        let archived = try await lab.store.trash([linked.id])
        let token = try #require(archived.personal.trash.first?.id)
        _ = try await lab.coordinator.synchronize()
        let outbound = try await lab.store.planModuleTransfer(originalDoc.id, to: destination, duplicating: false)
        _ = try await lab.store.transferModule(outbound)
        _ = try await lab.store.attach([input], lesson: lesson.id)
        let moved = try await lab.coordinator.synchronize()
        #expect(moved.assets.first { $0.id == item.id }?.lessonID == destination)
        #expect(moved.assets.first { $0.path == item.path }?.id != item.id)
        await #expect(throws: ContentError.self) { try await lab.store.recoverTrash(token) }
        #expect(try await lab.store.scan().personal.trash.first?.id == token)
        let inbound = try await lab.store.planModuleTransfer(originalDoc.id, to: lesson.id, duplicating: false)
        _ = try await lab.store.transferModule(inbound)
        let stable = try #require(try await lab.coordinator.synchronize().assets.first { $0.id == item.id })
        #expect(stable.lessonID == lesson.id && stable.path != item.path)
        let restored = try await lab.store.recoverTrash(token)
        let module = try #require(restored.catalog.lessons.flatMap(\.modules).first { $0.id == linked.id })
        #expect(module.blocks.first?.attachments == [stable.path])
        let final = try await lab.reopen().synchronize()
        #expect(final.phase == .synced && final.assets.count == 2)
    }
}
