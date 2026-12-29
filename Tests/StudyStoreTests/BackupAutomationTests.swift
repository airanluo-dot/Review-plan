import Foundation
import StudyCanvas
import StudyCore
import XCTest

@testable import StudyStore

final class BackupAutomationTests: LibraryCase {
    private let phrase = "便携 备份\u{1F4DA} e\u{301} / 1234"
    private let origin = Date(timeIntervalSince1970: 1_798_400_000)

    func testEncryptedBackupStreamsOriginalsAndVerifiesWithoutBindingOrSourceSecrets() async throws {
        let initial = try await seed()
        let lesson = try XCTUnwrap(initial.catalog.lessons.first)
        var record = ProgressEntry()
        record.note = "虚构的私有备注，不能在加密包内搜索到"
        _ = try await library.record(lesson.id, expected: .init(), value: record)
        let original = sandbox.appendingPathComponent("合成讲义.txt")
        let bytes = Data(repeating: 65, count: DiskFile.threshold + 378_192)
        try bytes.write(to: original)
        let snapshot = try await library.attach([original], lesson: lesson.id)
        let secret = Data("synthetic-local-setting-never-portable".utf8)
        try secret.write(to: home.appendingPathComponent("device-only"))
        let archive = sandbox.appendingPathComponent("加密.reviewbackup")
        try await library.exportBackup(to: archive, protection: .password(phrase))
        let ciphertext = try Data(contentsOf: archive)
        for value in ["合成讲义", record.note, "backup.json", "personal.json", phrase] {
            XCTAssertNil(ciphertext.range(of: Data(value.utf8)))
        }
        let result = try await BackupVerification.check(
            archive, password: phrase.precomposedStringWithCanonicalMapping)
        XCTAssertEqual(result.lessons, snapshot.catalog.lessons.count)
        XCTAssertEqual(result.records, snapshot.personal.entries.count)
        XCTAssertEqual(result.originals, snapshot.catalog.lessons.flatMap(\.attachments).count)
        let other = sandbox.appendingPathComponent("recovery")
        try FileTree.ensure(other)
        let fresh = Library(root: other, home: sandbox.appendingPathComponent("new-device"))
        let preview = try await fresh.previewRestore(from: archive, password: phrase)
        let unpacked = try FileTree.list(preview.archive, includeAll: true, streaming: true)
        XCTAssertFalse(unpacked.files.values.contains { $0.range(of: secret) != nil })
        XCTAssertNil(unpacked.files["backup-history.json"])
        let recovered = try await fresh.restore(preview)
        XCTAssertEqual(recovered.personal, snapshot.personal)
        XCTAssertEqual(recovered.catalog.identities, snapshot.catalog.identities)
        XCTAssertEqual(try FileTree.read(other), try FileTree.read(root))
        let status = try await fresh.cloudSummary()
        XCTAssertNil(status.binding)
        XCTAssertTrue(status.pending.isEmpty)
    }

    func testWrongPasswordTamperingTruncationAndReplacedSourceRejectRestore() async throws {
        _ = try await seed()
        let archive = sandbox.appendingPathComponent("试验.reviewbackup")
        try await library.exportBackup(to: archive, protection: .password(phrase))
        let original = try Data(contentsOf: archive)
        let before = try FileTree.read(root)
        await expectFailure { _ = try await self.library.previewRestore(from: archive, password: "wrong") }
        let plan = try await library.previewRestore(from: archive, password: phrase)
        var tampered = original
        tampered[original.count / 2] ^= 1
        var invalidParameter = original
        let iterations = try XCTUnwrap(original.range(of: Data("600000".utf8)))
        invalidParameter.replaceSubrange(iterations, with: "900000".utf8)
        for data in [tampered, Data(original.dropLast(21)), original + Data([0]), invalidParameter] {
            try data.write(to: archive, options: .atomic)
            await expectFailure { _ = try await BackupVerification.check(archive, password: self.phrase) }
        }
        try original.write(to: archive, options: .atomic)
        await expectFailure { _ = try await self.library.restore(plan) }
        XCTAssertEqual(before, try FileTree.read(root))
    }

    func testAutomaticMissedRunSkipsUnchangedAndOnlyPrunesAfterSuccessfulReplacement() async throws {
        let snapshot = try await seed()
        let id = try XCTUnwrap(snapshot.catalog.lessons.first?.id)
        let folder = sandbox.appendingPathComponent("protected")
        try FileTree.ensure(folder)
        let scope = UUID()
        var note = ProgressEntry()
        func backups() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        }
        let manual = folder.appendingPathComponent("manual.reviewbackup")
        try await library.export(to: manual, includePersonal: true)
        _ = try await BackupVerification.check(manual)
        for index in 0..<7 {
            var value = note
            value.note = "合成内容 \(index)"
            _ = try await library.record(id, expected: note, value: value)
            note = value
            let result = try await library.automaticBackup(
                in: folder, retaining: 7, protection: .unencrypted, protectionID: scope,
                now: origin.addingTimeInterval(Double(index * 86400)))
            XCTAssertFalse(result.unchanged)
            XCTAssertEqual(result.retainedModifiedCopies, 0)
        }
        let valid = try backups()
        XCTAssertEqual(valid.count, 8)
        let reopened = Library(root: root, home: home)
        let late = origin.addingTimeInterval(10 * 86400)
        let skipped = try await reopened.automaticBackup(
            in: folder, retaining: 7, protection: .unencrypted, protectionID: scope, now: late)
        XCTAssertEqual(skipped.checked, late)
        XCTAssertEqual(skipped.succeeded, origin.addingTimeInterval(6 * 86400))
        XCTAssertTrue(skipped.unchanged)
        XCTAssertTrue(BackupFrequency.daily.next(after: skipped.checked) > late)
        XCTAssertEqual(try backups(), valid)
        let prior = note
        note.note = "触发第八次备份"
        _ = try await reopened.record(id, expected: prior, value: note)
        #if DEBUG
        do {
            _ = try await EncryptedBackup.$availableBytes.withValue(0) {
                try await reopened.automaticBackup(
                    in: folder, retaining: 7, protection: .password(phrase), protectionID: UUID(), now: late)
            }
            XCTFail("An encrypted archive must stop on disk exhaustion")
        } catch CloudTransportError.disk {}
        XCTAssertEqual(try backups(), valid)
        #endif
        await expectFailure {
            _ = try await reopened.automaticBackup(
                in: folder, retaining: 7, protection: .password(""), protectionID: UUID(), now: late)
        }
        XCTAssertEqual(try backups(), valid)
        let next = try await reopened.automaticBackup(
            in: folder, retaining: 7, protection: .unencrypted, protectionID: scope, now: late)
        XCTAssertEqual(next.succeeded, late)
        XCTAssertFalse(next.unchanged)
        let replaced = try backups()
        XCTAssertEqual(replaced.count, 8)
        XCTAssertEqual(valid.subtracting(replaced).count, 1)
        XCTAssertTrue(replaced.contains(manual.lastPathComponent))
    }

    func testInterruptedRestoreRollsBackWithoutAnyDecryptedPreview() async throws {
        _ = try await seed()
        let archive = sandbox.appendingPathComponent("encrypted.reviewbackup")
        try await library.exportBackup(to: archive, protection: .password(phrase))
        let target = sandbox.appendingPathComponent("fresh")
        try FileTree.ensure(target)
        let privateFolder = sandbox.appendingPathComponent("new-private")
        let fresh = Library(root: target, home: privateFolder)
        _ = try await fresh.create(.course, title: "恢复前课程", id: UUID())
        let before = try FileTree.read(target)
        let old = try await fresh.scan()
        var preview: RestorePlan? = try await fresh.previewRestore(from: archive, password: phrase)
        let staging = try XCTUnwrap(preview?.archive)
        await fresh.interrupt(after: 1)
        do {
            _ = try await fresh.restore(XCTUnwrap(preview))
            XCTFail("Expected an interrupted restore")
        } catch TestInterruption.crash {}
        preview = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        let recovered = try await Library(root: target, home: privateFolder).scan()
        XCTAssertEqual(try FileTree.read(target), before)
        XCTAssertEqual(recovered.personal, old.personal)
        XCTAssertEqual(recovered.catalog.identities, old.catalog.identities)
    }

    func testOnlyAbandonedVerifiedScratchDirectoriesAreRemoved() throws {
        let parent = sandbox.appendingPathComponent("temporary")
        let live = try BackupScratch(in: parent)
        let stale = parent.appendingPathComponent(UUID().uuidString)
        let unrelated = parent.appendingPathComponent(UUID().uuidString)
        try FileTree.ensure(stale)
        try FileTree.ensure(unrelated)
        try Data(CloudRelocation.directoryID(stale).utf8).write(to: stale.appendingPathComponent("lease"))
        try Data("not-owned".utf8).write(to: unrelated.appendingPathComponent("lease"))
        BackupScratch.removeAbandoned(in: parent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.data.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testModifiedAutomaticFolderIsNotDeletedAndMissingArchiveIsRebuilt() async throws {
        _ = try await seed()
        let folder = sandbox.appendingPathComponent("protected")
        try FileTree.ensure(folder)
        let scope = UUID()
        func run() async throws -> BackupStatus {
            try await library.automaticBackup(
                in: folder, retaining: 1, protection: .unencrypted, protectionID: scope)
        }
        _ = try await run()
        let owned = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let manual = owned.appendingPathComponent("user.txt")
        try Data("单独保存".utf8).write(to: manual)
        let replaced = try await run()
        XCTAssertFalse(replaced.unchanged)
        XCTAssertEqual(replaced.retainedModifiedCopies, 1)
        XCTAssertEqual(try Data(contentsOf: manual), Data("单独保存".utf8))
        let other = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0 != owned }
        try FileManager.default.removeItem(at: XCTUnwrap(other))
        let rebuilt = try await run()
        XCTAssertFalse(rebuilt.unchanged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manual.path))
    }

    func testRepositoryAndSyncRootsCannotReceivePrivateBackups() async throws {
        _ = try await seed()
        for marker in [".git", "reviewplan-vault.json", "review.json"] {
            let directory = sandbox.appendingPathComponent(UUID().uuidString)
            let child = directory.appendingPathComponent("Backups")
            try FileTree.ensure(child)
            try Data("synthetic".utf8).write(to: directory.appendingPathComponent(marker))
            XCTAssertThrowsError(try BackupLocation.check(child))
            await expectFailure {
                try await self.library.exportBackup(
                    to: child.appendingPathComponent("blocked.reviewbackup"), protection: .unencrypted)
            }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: child.path).isEmpty)
        }
    }
}
