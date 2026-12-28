import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct VaultOriginalTests {
    @Test func versionPreviewUsesVerifiedOriginalsRetainsEvidenceAndRejectsStaleOrCorruptInput() async throws {
        let fixture = VaultTestKit()
        let base = try fixture.make(asset: true)
        var local = base, remote = base
        try fixture.addAsset("本机未上传的原件", to: &local, lfs: true)
        try fixture.addAsset("云端另一份原件", to: &remote)
        let result = try fixture.merged(base, local, remote)
        let issue = try #require(result.conflicts.first)
        let root = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/format-original-\(UUID())")
        let content = root.appendingPathComponent("Content"), home = root.appendingPathComponent("Private")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileTree.ensure(content)
        try FileTree.ensure(home)
        let library = Library(root: content, home: home)
        let repo = GitHubVaultRepository(
            id: 101, nodeID: "fixture-repo", installationID: 4, userID: 5, owner: "fixture",
            name: "vault", defaultBranch: "main", visibility: "private", canWrite: true, hashAlgorithm: "sha1")
        var binding = try CloudBinding(
            repository: repo, manifest: fixture.manifest, branch: "main", options: .init(), context: "fixture")
        binding.confirmedCommit = VaultTestKit.h2
        let objects = DiskVaultObjects(home: home, namespace: binding.id)
        let control = CloudFiles(home: home)
        try control.put(binding, CloudPaths.binding)
        func install(_ conflicts: [VaultConflict]) throws {
            let checkpoint = try CloudCheckpoint(
                key: binding.key, commit: VaultTestKit.h2, tree: VaultTestKit.h3, etag: nil,
                confirmed: objects.save(remote), base: objects.save(base), working: objects.save(local),
                conflicts: conflicts, migrationCompleted: true)
            try control.put(checkpoint, CloudPaths.checkpoint)
        }
        try install([issue])
        let references = try #require(issue.originals)
        #expect(references.count == 3)
        let localVersion = try #require(references["local"])
        let lfsFile = try objects.original(localVersion.asset.contentHash.hex, create: true)
        for side in ["base", "local"] {
            let ref = try #require(references[side])
            _ = try objects.store(fixture.store.read(ref.blob))
        }
        let source = Data("本机未上传的原件".utf8)
        try source.write(to: lfsFile)
        func preview(_ side: VaultVersionSide, expected: Data) async throws -> URL {
            let item = try #require(try await library.localConflictOriginal(issue, side: side))
            #expect(try Data(contentsOf: item.url) == expected)
            #expect(item.url.path.hasPrefix(home.path + "/Cloud/Previews/"))
            #expect(item.url.pathExtension == "txt")
            return item.url
        }
        let url = try await preview(.local, expected: source)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: lfsFile) == source)
        let notHere = try await library.localConflictOriginal(issue, side: .remote)
        #expect(notHere == nil)
        _ = try await preview(.base, expected: Data("测试原件".utf8))
        try install([])
        await #expect(throws: SyncIssue.stalePreview) {
            try await library.localConflictOriginal(issue, side: .local)
        }
        try control.put([issue], CloudPaths.preserved)
        _ = try await preview(.local, expected: source)
        try Data("损坏".utf8).write(to: lfsFile)
        await #expect(throws: CloudTransportError.invalidObject) {
            try await library.localConflictOriginal(issue, side: .local)
        }
    }

    @Test func cachedDocumentFactsNeverTrustAnUnverifiedReplacementOfTheSameSize() throws {
        let fixture = VaultTestKit(), snapshot = try fixture.make()
        let home = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/format-stamp-\(UUID())")
        try FileTree.ensure(home)
        defer { try? FileManager.default.removeItem(at: home) }
        let disk = DiskVaultObjects(home: home, namespace: UUID())
        for ref in snapshot.files.values { _ = try disk.store(fixture.store.read(ref)) }
        let format = VaultFormat(objects: disk)
        let before = try format.validate(snapshot)
        #expect(try format.validate(snapshot).entities == before.entities)
        let version = try #require(snapshot.files[fixture.path])
        let file = try disk.url(version)
        var data = try Data(contentsOf: file)
        data[data.endIndex - 1] = 42
        try data.write(to: file, options: .atomic)
        #expect(throws: CloudTransportError.invalidObject) { try format.validate(snapshot) }
    }
}

extension VaultOriginalTests {
    @Test func groupedConflictRetainsEveryDifferentFileAcrossPersistAndResolve() async throws {
        let fixture = VaultTestKit()
        let extra = fixture.lessonPath + "/另一份文档.md"
        var base = try fixture.make(asset: true)
        base.files[extra] = try fixture.otherDocument("先前另一份文档")
        var local = base, remote = base
        local.files[fixture.path] = try fixture.document("本机原文", asset: true)
        remote.files[fixture.path] = try fixture.document("云端原文", asset: true)
        local.files[extra] = try fixture.otherDocument("本机另一份文档")
        remote.files[extra] = try fixture.otherDocument("云端另一份文档")
        try fixture.addAsset("本机原件", to: &local)
        try fixture.addAsset("云端原件", to: &remote)
        let result = try fixture.merged(base, local, remote)
        let issue = try #require(result.conflicts.first)
        let versions = [issue.primaryFile] + (issue.relatedFiles ?? [])
        #expect(Set(versions.map(\.path)) == [extra, fixture.path, fixture.original])
        let root = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/format-related-\(UUID())")
        let content = root.appendingPathComponent("Content"), home = root.appendingPathComponent("Private")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileTree.ensure(content)
        try FileTree.ensure(home)
        let library = Library(root: content, home: home)
        let repo = GitHubVaultRepository(
            id: 2, nodeID: "fixture", installationID: 7, userID: 15, owner: "fixture",
            name: "vault", defaultBranch: "main", visibility: "private", canWrite: true, hashAlgorithm: "sha1")
        var binding = try CloudBinding(
            repository: repo, manifest: fixture.manifest, branch: "main", options: .init(), context: "fixture")
        binding.confirmedCommit = VaultTestKit.h2
        let objects = DiskVaultObjects(home: home, namespace: binding.id)
        let control = CloudFiles(home: home)
        try control.put(binding, CloudPaths.binding)
        let checkpoint = try CloudCheckpoint(
            key: binding.key, commit: VaultTestKit.h2, tree: VaultTestKit.h3,
            etag: nil, confirmed: objects.save(remote), base: objects.save(base), working: objects.save(local),
            conflicts: [], migrationCompleted: true)
        try control.put(checkpoint, CloudPaths.checkpoint)
        try control.put([issue], CloudPaths.preserved)
        for side in [local, base, remote] {
            for ref in side.files.values { _ = try objects.store(fixture.store.read(ref)) }
        }
        let preserved = try #require(try await library.retainedConflicts().first)
        #expect(preserved == issue)
        for file in versions {
            let comparison = try await library.compareConflict(preserved, fileID: file.id)
            #expect(comparison.local.contains("本机") && comparison.remote.contains("云端"))
            #expect(!comparison.base.isEmpty)
            if file.path == fixture.original {
                let item = try #require(
                    try await library.localConflictOriginal(preserved, side: .local, fileID: file.id))
                #expect(try Data(contentsOf: item.url) == Data("本机原件".utf8))
            }
        }
        await #expect(throws: SyncIssue.stalePreview) {
            try await library.compareConflict(preserved, fileID: "not-a-member")
        }
    }
}
