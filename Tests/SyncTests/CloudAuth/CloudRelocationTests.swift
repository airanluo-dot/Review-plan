import Foundation
import StudyCore
import Testing

@testable import StudyStore

private struct MoveFixture {
    let sandbox: URL
    let source: URL
    let home: URL
    let target: URL
    let library: Library
    let document = "课程/单元/课次/正文.md"
    let original = "课程/单元/课次/附件/原件.txt"
    let request = Data("synthetic destination scope".utf8)
    let descriptor = Data("synthetic verified scope".utf8)
    let module = UUID()
    let block = UUID()

    init(large: Bool = false) throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-Move-\(UUID())")
        source = sandbox.appendingPathComponent("source")
        home = sandbox.appendingPathComponent("private")
        target = sandbox.appendingPathComponent("target")
        library = Library(root: source, home: home)
        try FileTree.ensure(source)
        try FileTree.ensure(home)
        for path in ["课程", "课程/单元", "课程/单元/课次"] {
            try FileTree.write(Header().encoded(), path: path + "/review.json", root: source)
        }
        let text = """
            <!-- module {"version":1,"id":"\(module)","title":"正文","kind":"text"} -->
            <!-- block {"id":"\(block)"} -->
            [测试原件](附件/原件.txt)
            """
        try FileTree.write(Data(text.utf8), path: document, root: source)
        try FileTree.write(
            Data(repeating: 65, count: large ? DiskFile.threshold + 1024 : 100), path: original, root: source)
        try FileTree.write(Data("loose".utf8), path: "待整理.txt", root: source)
        try Data("ignored".utf8).write(to: source.appendingPathComponent(".not-course"))
    }

    func dispose() { try? FileManager.default.removeItem(at: sandbox) }

    func interrupt(_ stage: RelocationInterruption) async throws {
        let descriptor = self.descriptor
        await #expect(throws: TestInterruption.self) {
            _ = try await library.relocate(
                to: target, request: request, descriptor: { _ in descriptor }, availableBytes: nil,
                interrupt: { if $0 == stage { throw TestInterruption.crash } })
        }
    }
}

@Suite struct CloudRelocationTests {
    @Test func verifiedMovePreservesPrivateStateQueueStableIDsLooseFilesHashesAndNanosecondTimestamps() async throws
    {
        let f = try MoveFixture(large: true)
        defer { f.dispose() }
        let fields = CloudFiles(home: f.home)
        let repository = GitHubVaultRepository(
            id: 71, nodeID: "fixture", installationID: 23, userID: 740, owner: "fixture",
            name: "study", defaultBranch: "main", visibility: "private", canWrite: true, hashAlgorithm: "sha1")
        let binding = try CloudBinding(
            repository: repository, manifest: VaultManifest(displayName: "测试库"),
            branch: "main", options: .init(), context: "test-context")
        try fields.put(binding, CloudPaths.binding)
        let initial = try await f.library.scan()
        let expected = try #require(initial.catalog.lessons.first?.blocks.first?.text)
        _ = try await f.library.edit(
            module: f.module, block: f.block, expected: expected, text: "离线编辑\n" + expected)
        var note = ProgressEntry()
        note.note = "仅私人状态"
        _ = try await f.library.record(f.block, expected: .init(), value: note)
        let before = try await f.library.scan()
        let latest = try #require(try fields.binding())
        let queue = try fields.mutations(latest)
        #expect(queue.count == 2)
        let previous = try DiskFile(f.source.appendingPathComponent(f.original))
        let active = try await f.library.relocate(to: f.target, request: f.request) { _ in f.descriptor }
        #expect(active == f.descriptor)
        #expect(try CloudRelocation.committed(in: f.home) == f.descriptor)
        #expect(try fields.binding() == latest)
        #expect(try fields.mutations(latest) == queue)
        #expect(try fields.mutations(latest).allSatisfy { $0.key == binding.key })
        let next = Library(root: f.target, home: f.home)
        let after = try await next.scan()
        #expect(before.catalog.identities == after.catalog.identities)
        #expect(before.personal == after.personal)
        #expect(after.loose == ["待整理.txt"])
        #expect(after.personal.entry(f.block) == note)
        #expect(try FileTree.read(f.source) == FileTree.read(f.target))
        #expect(FileManager.default.fileExists(atPath: f.source.appendingPathComponent(".not-course").path))
        #expect(!FileManager.default.fileExists(atPath: f.target.appendingPathComponent(".not-course").path))
        let arrived = try DiskFile(f.target.appendingPathComponent(f.original))
        #expect(arrived.size > DiskFile.threshold && arrived.sha256 == previous.sha256)
        #expect(arrived.stamp.moment == previous.stamp.moment)
        #expect(arrived.stamp.inode != previous.stamp.inode)
        await #expect(throws: SyncIssue.incompleteMigration) { try await f.library.scan() }
        await #expect(throws: SyncIssue.incompleteMigration) {
            try await f.library.record(f.block, expected: note, value: .init())
        }
        #expect(try await next.pendingRelocation() == nil)
        _ = try await next.record(f.block, expected: note, value: .init())
        #expect(try fields.mutations(#require(try fields.binding())).count == 3)
        let archive = f.sandbox.appendingPathComponent("explicit.reviewbackup")
        try await next.export(to: archive, includePersonal: true)
        let privateArchive = archive.appendingPathComponent("private")
        #expect(!FileManager.default.fileExists(atPath: privateArchive.appendingPathComponent("Cloud").path))
        let records = try #require(
            FileManager.default.enumerator(
                at: privateArchive, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL])
        for item in records where try item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let raw = try FileTree.readFile(item)
            #expect(raw.range(of: f.descriptor) == nil && raw.range(of: f.request) == nil)
        }
    }

    @Test func eachCrashBoundaryKeepsExactlyOneAuthorityAndResumesOnlyTheRecognizedCopy() async throws {
        for stage in [
            RelocationInterruption.prepared, .stagingCreated, .copied(1), .verified, .installed, .committed,
        ] {
            let f = try MoveFixture()
            defer { f.dispose() }
            try await f.interrupt(stage)
            let old = Library(root: f.source, home: f.home)
            if stage != .committed {
                #expect(try CloudRelocation.committed(in: f.home) == nil)
                #expect(try await old.scan().catalog.lessons.count == 1)
                let interrupted = try #require(try await old.pendingRelocation())
                #expect(interrupted.folder == f.target.lastPathComponent)
                #expect(interrupted.request == f.request)
                #expect(FileManager.default.fileExists(atPath: f.target.path) == (stage == .installed))
                await #expect(throws: (any Error).self) {
                    try await old.relocate(to: f.target, request: f.request, resuming: UUID()) { _ in f.descriptor }
                }
                _ = try await old.relocate(
                    to: f.target, request: f.request, resuming: interrupted.id, descriptor: { _ in f.descriptor })
            }
            let next = Library(root: f.target, home: f.home)
            #expect(try await next.pendingRelocation() == nil)
            #expect(try await next.scan().catalog.lessons.count == 1)
            #expect(try CloudRelocation.committed(in: f.home) == f.descriptor)
            #expect(try FileTree.read(f.source) == FileTree.read(f.target))
            await #expect(throws: SyncIssue.incompleteMigration) { try await old.scan() }
        }
    }

    @Test func existingTargetCapacityOverlapSymlinkAndActiveSyncStopBeforeInstallation() async throws {
        let f = try MoveFixture()
        defer { f.dispose() }
        let old = try FileTree.read(f.source)
        await #expect(throws: ContentError.self) {
            try await f.library.relocate(
                to: f.target, request: f.request, descriptor: { _ in f.descriptor },
                availableBytes: 0, interrupt: { _ in })
        }
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
        #expect(try await f.library.pendingRelocation() == nil)
        try FileTree.ensure(f.target)
        let sentinel = Data("unrelated".utf8)
        try FileTree.write(sentinel, path: "说明.txt", root: f.target)
        for target in [
            f.target, f.source.appendingPathComponent("nested"), f.home.appendingPathComponent("nested"),
        ] {
            await #expect(throws: ContentError.self) {
                try await f.library.relocate(to: target, request: f.request) { _ in f.descriptor }
            }
        }
        #expect(try FileTree.read(f.target) == ["说明.txt": sentinel])
        let link = f.sandbox.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.target)
        await #expect(throws: (any Error).self) {
            try await f.library.relocate(to: link, request: f.request) { _ in f.descriptor }
        }
        let held = try CloudLease(f.home)
        defer { withExtendedLifetime(held) {} }
        await #expect(throws: SyncIssue.busy) {
            try await f.library.relocate(to: f.sandbox.appendingPathComponent("second"), request: f.request) { _ in
                f.descriptor
            }
        }
        #expect(try FileTree.read(f.source) == old)
        #expect(try CloudRelocation.committed(in: f.home) == nil)
    }

    @Test func changedExternalVersionOrReplacedCopyIsNeverOverwrittenOrActivated() async throws {
        for alter in ["source", "copy", "replace", "remove"] {
            let f = try MoveFixture()
            defer { f.dispose() }
            try await f.interrupt(.installed)
            let move = try #require(try await f.library.pendingRelocation())
            switch alter {
            case "source": try FileTree.write(Data("new version".utf8), path: "待整理.txt", root: f.source)
            case "copy": try FileTree.write(Data("tampered".utf8), path: f.original, root: f.target)
            case "replace":
                try FileManager.default.moveItem(at: f.target, to: f.sandbox.appendingPathComponent("prior"))
                try FileTree.ensure(f.target)
            default: try FileManager.default.removeItem(at: f.target)
            }
            await #expect(throws: (any Error).self) {
                try await f.library.relocate(to: f.target, request: move.request, resuming: move.id) { _ in
                    f.descriptor
                }
            }
            #expect(try CloudRelocation.committed(in: f.home) == nil)
            #expect(try await f.library.scan().catalog.lessons.count == 1)
            try await f.library.abandonRelocation(move.id)
            #expect(try await f.library.pendingRelocation() == nil)
            if alter == "copy" { #expect(try FileTree.value(f.original, root: f.target) == Data("tampered".utf8)) }
            if alter == "source" {
                #expect(try FileTree.value("待整理.txt", root: f.source) == Data("new version".utf8))
            }
        }
    }

    @Test func destinationBookmarkFailureAndLateEditorRaceKeepOriginalActive() async throws {
        for fault in ["bookmark", "late", "cancel"] {
            let f = try MoveFixture()
            defer { f.dispose() }
            await #expect(throws: (any Error).self) {
                try await f.library.relocate(
                    to: f.target, request: f.request,
                    descriptor: { _ in
                        if fault == "bookmark" { throw SyncIssue.incompleteMigration }
                        return f.descriptor
                    }, availableBytes: nil,
                    interrupt: { stage in
                        if fault == "late" && stage == .verified {
                            try FileTree.write(Data("new".utf8), path: "extra.txt", root: f.source)
                        }
                        if fault == "cancel" && stage == .copied(2) { throw CancellationError() }
                    })
            }
            #expect(try await f.library.scan().catalog.lessons.count == 1)
            #expect(try CloudRelocation.committed(in: f.home) == nil)
            #expect(try await f.library.pendingRelocation() != nil)
        }
    }

    @Test func registeredRootCannotBeSwappedBeforeFirstMigration() async throws {
        let f = try MoveFixture()
        defer { f.dispose() }
        let active = try await f.library.scan()
        let signature = try CloudRelocation.directoryID(f.source)
        try CloudRelocation.register(f.descriptor, root: f.source, home: f.home, expected: signature)
        let retained = f.sandbox.appendingPathComponent("retained")
        try FileManager.default.moveItem(at: f.source, to: retained)
        try FileTree.ensure(f.source)
        let replacement = try CloudRelocation.directoryID(f.source)
        #expect(replacement != signature)
        #expect(throws: SyncIssue.incompleteMigration) {
            try CloudRelocation.register(f.request, root: f.source, home: f.home, expected: replacement)
        }
        await #expect(throws: SyncIssue.incompleteMigration) { try await f.library.scan() }
        let original = Library(root: retained, home: f.home)
        #expect(try await original.scan().catalog.identities == active.catalog.identities)
        #expect(try CloudRelocation.committed(in: f.home) == f.descriptor)
    }

    @Test func rootReplacementAndRevokedAccessNeverYieldAnEmptyLibrary() async throws {
        let f = try MoveFixture()
        defer { f.dispose() }
        _ = try await f.library.relocate(to: f.target, request: f.request) { _ in f.descriptor }
        let current = Library(root: f.target, home: f.home)
        let moved = f.sandbox.appendingPathComponent("renamed")
        try FileManager.default.moveItem(at: f.target, to: moved)
        await #expect(throws: (any Error).self) { try await current.scan() }
        let reopened = Library(root: moved, home: f.home)
        #expect(try await reopened.scan().catalog.lessons.count == 1)
        try FileTree.ensure(f.target)
        await #expect(throws: SyncIssue.incompleteMigration) { try await current.scan() }
        #expect(try FileTree.read(f.target).isEmpty)
    }
}
