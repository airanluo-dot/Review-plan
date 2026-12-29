import Foundation
import StudyCore
import Testing

@testable import StudyStore

private extension Library {
    func stopLargeCommit(after count: Int) { journal.failAfter = count }
}

private struct StreamSandbox {
    let base, root, home: URL
    let library: Library
    let lessonID = UUID()
    let unitB = UUID()
    let asset = "课程/单元/课次/附件/录音.wav"
    let moment = FileMoment(date: Date(timeIntervalSince1970: 1_600_000_000.125))

    init() throws {
        base = try RPFixture.folder()
        root = base.appendingPathComponent("vault")
        home = base.appendingPathComponent("private")
        try FileTree.ensure(root)
        try FileTree.ensure(home)
        library = Library(root: root, home: home)
    }

    func clear() { try? FileManager.default.removeItem(at: base) }
    func url(_ relative: String) -> URL { base.appendingPathComponent(relative) }

    func second() throws -> Library {
        try FileTree.ensure(url("second"))
        return Library(root: url("second"), home: url("second-private"))
    }

    func course() throws -> Files {
        let text = try Markdown.make(header: Header(title: "原件"), blocks: [(UUID(), "[收听](附件/录音.wav)")])
        return [
            "课程/review.json": try Header().encoded(), "课程/单元/review.json": try Header().encoded(),
            "课程/课次归档/review.json": try Header(id: unitB).encoded(),
            "课程/单元/课次/review.json": try Header(id: lessonID).encoded(),
            "课程/单元/课次/笔记.md": Data(text.utf8),
        ]
    }

    @discardableResult func source(length: Int = (5 << 20) + 44) throws -> URL {
        let folder = url("source")
        try FileTree.ensure(folder)
        try FileTree.writeNew(course(), to: folder)
        let file = try FileTree.target(asset, root: folder, create: true)
        try Self.wave(file, length: length)
        try moment.install(on: file)
        return file
    }

    /// 8-bit mono PCM silence. Only one 256 KiB block is allocated.
    static func wave(_ file: URL, length: Int = (5 << 20) + 44, fill: UInt8 = 128) throws {
        var header = Data("RIFF".utf8)
        func append(_ n: Int) {
            var number = UInt32(n).littleEndian
            withUnsafeBytes(of: &number) { header.append(contentsOf: $0) }
        }
        append(length - 8)
        header.append(Data("WAVEfmt ".utf8))
        append(16); append(0x0001_0001); append(16000); append(16000); append(0x0008_0001)
        header.append(Data("data".utf8))
        append(length - 44)
        try header.write(to: file, options: .atomic)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var remaining = length - header.count
        let chunk = Data(repeating: fill, count: 256 << 10)
        while remaining > 0 {
            let count = min(remaining, chunk.count)
            try handle.write(contentsOf: chunk.prefix(count))
            remaining -= count
        }
    }

    func expectFailure<T>(_ operation: () async throws -> T, source: SourceLocation = #_sourceLocation) async {
        do {
            _ = try await operation()
            Issue.record("Expected the stale or damaged material to be rejected", sourceLocation: source)
        } catch {}
    }
}

@Suite(.serialized) struct LargeFilesTests {
    @Test func singleOriginalAboveOldLimitRoundTripsWithoutInlineBytes() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let length = (129 << 20) + 44
        let selected = box.url("录音.wav")
        try StreamSandbox.wave(selected, length: length)
        try box.moment.install(on: selected)
        let sha = try GitBlobHash.sha256(file: selected)
        let plan = try await box.library.check(urls: [selected])
        #expect(plan.stagedStreams.count == 1)
        #expect(plan.staged.values.allSatisfy { $0.count < 16_384 })
        #expect(plan.initialLessons.first?.attachments == 1)
        let admitted = try await box.library.apply(plan)
        let original = try #require(admitted.catalog.lessons.first?.attachments.first)
        #expect(admitted.assetRevisions[original] == sha)
        #expect(try Stamp.inspect(box.root.appendingPathComponent(original)).moment == box.moment)
        #expect(try await box.library.check(urls: [selected]).isCurrent)
        try await box.library.export(to: box.url("share"), includePersonal: false)
        let share = try FileTree.list(box.url("share"), streaming: true)
        #expect(share.streams[original]?.sha256 == sha)
        #expect(try FileTree.catalog(box.url("share")).lessons.first?.attachments == [original])
        #expect(!share.files.keys.contains { $0.contains("private") })
        let backup = box.url("full.reviewbackup")
        try await box.library.export(to: backup, includePersonal: true)
        let fresh = try box.second()
        let recovery = try await fresh.previewRestore(from: backup)
        #expect(recovery.contentStreams[original]?.size == Int64(length))
        #expect(recovery.content[original] == nil)
        let restored = try await fresh.restore(recovery)
        #expect(restored.assetRevisions[original] == sha)
        #expect(try Stamp.inspect(fresh.root.appendingPathComponent(original)).moment == box.moment)
        let repeated = try await fresh.restore(fresh.previewRestore(from: backup))
        #expect(repeated.point == nil)
        #expect(try GitBlobHash.sha256(file: selected) == sha)
        print("large original: bytes=\(length) staged as disk reference, share/full restore SHA and mtime matched")
    }

    @Test func streamedReferencesTrackRenameMoveAndRestoreFromTrash() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let source = try box.source()
        let sha = try GitBlobHash.sha256(file: source)
        let first = try await box.library.apply(box.library.check(folder: box.url("source")))
        #expect(first.assetRevisions[box.asset] == sha)
        #expect(try await box.library.check(folder: box.url("source")).isCurrent)
        let renamed = try await box.library.rename([box.lessonID], to: "新课次")
        let name = "课程/单元/新课次/附件/录音.wav"
        #expect(renamed.assetRevisions[name] == sha)
        let moved = try await box.library.move([box.lessonID], to: box.unitB)
        let target = "课程/课次归档/新课次/附件/录音.wav"
        let lesson = try #require(moved.catalog.lessons.first)
        #expect(lesson.id == box.lessonID)
        #expect(lesson.blocks.first?.attachments == [target])
        #expect(moved.assetRevisions[target] == sha)
        #expect(try Stamp.inspect(box.root.appendingPathComponent(target)).moment == box.moment)
        let trashed = try await box.library.trash([box.lessonID])
        let trash = try #require(trashed.personal.trash.first)
        let backup = box.url("trash.reviewbackup")
        try await box.library.export(to: backup, includePersonal: true)
        let fresh = try box.second()
        let plan = try await fresh.previewRestore(from: backup)
        #expect(plan.trashStreams.count == 1)
        let installed = try await fresh.restore(plan)
        #expect(installed.personal.trash.count == 1 && installed.catalog.lessons.isEmpty)
        let repeated = try await fresh.restore(fresh.previewRestore(from: backup))
        #expect(repeated.point == nil)
        let recovered = try await fresh.recoverTrash(trash.id)
        #expect(recovered.assetRevisions[target] == sha)
        #expect(try Stamp.inspect(fresh.root.appendingPathComponent(target)).moment == box.moment)
        let undo = try await fresh.undo(try #require(recovered.point))
        #expect(undo.personal.trash.first?.id == trash.id)
        let redo = try await fresh.undo(try #require(undo.point))
        #expect(redo.assetRevisions[target] == sha)
    }

    @Test func selectedMarkdownOnlyResolvesSelectedStreamAndPreservesRawCopy() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let original = box.url("现场 1.wav")
        let notes = box.url("笔记.md")
        let raw = Data("[回放](现场%201.wav)".utf8)
        try raw.write(to: notes)
        try StreamSandbox.wave(original)
        await box.expectFailure { try await box.library.check(urls: [notes]) }
        let preview = try await box.library.check(urls: [notes, original])
        #expect(preview.initialLessons.count == 1)
        let result = try await box.library.apply(preview)
        let lesson = try #require(result.catalog.lessons.first)
        #expect(lesson.attachments.count == 2)
        let attachment = try #require(lesson.attachments.first { $0.hasSuffix(".wav") })
        #expect(result.assetRevisions[attachment] == (try GitBlobHash.sha256(file: original)))
        #expect(lesson.blocks.first?.attachments.contains(attachment) == true)
        #expect(try Data(contentsOf: box.root.appendingPathComponent(lesson.path + "/附件/笔记.md")) == raw)
        #expect(try await box.library.check(urls: [notes, original]).isCurrent)
    }

    @Test func importedSubtreeRetainsSourceIdentityAndRejectsStaleSource() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let source = try box.source()
        let selection = box.url("source/课程/单元/课次")
        let initial = try await box.library.check(urls: [selection])
        #expect(initial.initialLessons.first?.id == box.lessonID)
        try StreamSandbox.wave(source, fill: 129)
        await box.expectFailure { try await box.library.apply(initial) }
        #expect(try await box.library.scan().catalog.lessons.isEmpty)
        let recovered = try await box.library.apply(box.library.check(urls: [selection]))
        #expect(recovered.catalog.lessons.first?.id == box.lessonID)
        #expect(recovered.catalog.lessons.first?.isInbox == true)
        #expect(recovered.assetRevisions.values.first == (try GitBlobHash.sha256(file: source)))
    }

    @Test func binaryConflictKeepLocalPersistsAlternatePrivately() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let source = try box.source()
        _ = try await box.library.apply(box.library.check(folder: box.url("source")))
        let local = box.root.appendingPathComponent(box.asset)
        try StreamSandbox.wave(local, fill: 129)
        try StreamSandbox.wave(source, fill: 130)
        let original = try GitBlobHash.sha256(file: local)
        let proposed = try GitBlobHash.sha256(file: source)
        let plan = try await box.library.check(folder: box.url("source"))
        let conflict = try #require(plan.conflicts.first)
        #expect(conflict.label == box.asset)
        let applied = try await box.library.apply(plan, choices: [conflict.id: .local])
        let point = try #require(applied.point)
        let alternate = box.home.appendingPathComponent("history/\(point.id)/incoming/" + box.asset)
        #expect(try GitBlobHash.sha256(file: alternate) == proposed)
        #expect(applied.assetRevisions[box.asset] == original)
        #expect(try await box.library.check(folder: box.url("source")).isCurrent)
    }

    @Test func corruptOrReplacedBackupCannotAffectDestinationOrExistingTrash() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        _ = try box.source()
        _ = try await box.library.apply(box.library.check(folder: box.url("source")))
        let fresh = try box.second()
        _ = try await fresh.create(.course, title: "保留")
        let before = try await fresh.scan()
        let archive = box.url("archive")
        try await box.library.export(to: archive, includePersonal: true)
        let plan = try await fresh.previewRestore(from: archive)
        let file = archive.appendingPathComponent("content/" + box.asset)
        try StreamSandbox.wave(file, fill: 132)
        await box.expectFailure { try await fresh.restore(plan) }
        await box.expectFailure { try await fresh.previewRestore(from: archive) }
        #expect(try await fresh.scan().catalog.identities == before.catalog.identities)
        let trashed = try await box.library.trash([box.lessonID])
        let item = try #require(trashed.personal.trash.first)
        let archived = box.home.appendingPathComponent("trash/\(item.id)/" + box.asset)
        try StreamSandbox.wave(archived, fill: 132)
        let next = box.url("invalid-archive")
        await box.expectFailure { try await box.library.export(to: next, includePersonal: true) }
        #expect(!FileManager.default.fileExists(atPath: next.path))
        try Data("invalid".utf8).write(to: box.url("source").appendingPathComponent(box.asset), options: .atomic)
        #expect(throws: ContentError.self) { try FileTree.catalog(box.url("source")) }
    }

    @Test func interruptedStreamedJournalRollsBackAndAllowsRetry() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let source = try box.source()
        let plan = try await box.library.check(folder: box.url("source"))
        let index = plan.items.map(\.label).sorted().firstIndex(of: box.asset)
        await box.library.stopLargeCommit(after: try #require(index) + 1)
        do {
            _ = try await box.library.apply(plan)
            Issue.record("Fault injection did not run")
        } catch TestInterruption.crash {}
        let reopened = Library(root: box.root, home: box.home)
        let before = try await reopened.scan()
        #expect(before.catalog.lessons.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.root.appendingPathComponent(box.asset).path))
        let result = try await reopened.apply(plan)
        #expect(result.assetRevisions[box.asset] == (try GitBlobHash.sha256(file: source)))
    }

    @Test func onlineAttachmentBlocksCompleteExportsAndSurvivesUnrelatedImport() async throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let bytes = RPFixture.item
        let id = UUID()
        let attachment = VaultAttachment(
            attachmentId: id, relativePath: "附件/录音.wav", byteLength: Int64(bytes.count),
            mediaType: "audio/wav", sha256: Digest.of(bytes), storage: .git(GitBlobHash.oid(bytes)))
        let asset = CloudAsset(
            lessonID: box.lessonID, path: box.asset, attachment: attachment,
            blob: VaultBlob(oid: GitBlobHash.oid(bytes), size: Int64(bytes.count)), availability: .remoteOnly)
        try FileTree.writeNew(box.course(), to: box.root)
        try CloudFiles(home: box.home).put(CloudAssets(items: [id: asset]), CloudPaths.assets)
        let current = try await box.library.scan()
        #expect(current.onlineAttachments == [box.asset])
        let result = try await box.library.apply(box.library.check(files: ["另一份.txt": Data("学习".utf8)]))
        #expect(result.onlineAttachments == [box.asset])
        for personal in [false, true] {
            let output = box.url(personal ? "private-backup" : "share")
            do {
                try await box.library.export(to: output, includePersonal: personal)
                Issue.record("Incomplete export reported success")
            } catch SyncIssue.waitingForDownload(let paths) { #expect(paths == [box.asset]) }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }
}

extension LargeFilesTests {
    /// Local streaming only. Never use a repository, a token, or billable storage.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_LARGE_ORIGINALS"] == "1"))
    func originalStorageBoundariesWithDefaultLimits() throws {
        let box = try StreamSandbox()
        defer { box.clear() }
        let options = SyncOptions()
        let threshold = Int(options.gitThreshold), limit = Int(options.lfsObjectLimit)
        #expect(threshold == 16 << 20)
        #expect(limit == 2 << 30)
        #expect(options.transferLimit == 2 << 30)
        let url = box.url("synthetic.wav")
        for size in [threshold - 1, threshold, threshold + 1, limit - 1, limit + 1] {
            try StreamSandbox.wave(url, length: size)
            let original = try DiskFile(url)
            try original.validateAttachment(path: box.asset)
            let item = try CloudAsset.localVersion(
                lesson: box.lessonID, path: box.asset, data: nil, stream: original,
                options: options, moment: nil)
            #expect(item.size == Int64(size))
            #expect(item.isLFS == (size > threshold))
            #expect((item.error != nil) == (size > limit))
            #expect(item.attachment.contentHash.hex == original.sha256)
            let estimate = OriginalUploadEstimate([item, item])
            if item.isLFS {
                #expect(estimate.lfsBytes == Int64(size))
                #expect(estimate.gitBytes < 1024)
            } else {
                #expect(estimate.lfsBytes == 0)
                #expect(estimate.gitBytes == Int64(size))
            }
            print("LOCAL_ORIGINAL bytes=\(size) lfs=\(item.isLFS) overLimit=\(item.error != nil)")
        }
    }
}
