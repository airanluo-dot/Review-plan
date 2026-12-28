import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct CloudDuplicateVaultTests {
    @Test func savedPrivateBindingDetectsACopyWithoutAccessingTheFormerRoot() async throws {
        let original = MemoryRemote(), fork = MemoryRemote()
        let files = try emptyVault()
        await original.setup(files)
        await fork.setup(files)
        await fork.tweak(id: 725, name: "copied")
        let former = try Lab(original), next = try Lab(fork)
        try await former.connect()
        _ = try await next.seed()
        let prior = try #require(try await former.store.cloudSummary().binding)
        let previous = await original.authorizations
        try FileManager.default.moveItem(
            at: former.root,
            to: former.home.deletingLastPathComponent()
                .appendingPathComponent("unmounted"))
        let identity = try #require(CloudVaultReference.saved(in: former.home))
        let review = try await next.coordinator.preview(
            fork.repository, branch: "main", options: .init(),
            knownVaults: [identity, CloudVaultReference(prior)])
        #expect(review.duplicateRepositories == [prior.repository.fullName])
        await #expect(throws: SyncIssue.reviewRequired) { try await next.coordinator.connect(review) }
        #expect(try await next.store.cloudSummary().binding == nil)
        #expect(await fork.accepted == 0)
        try await next.coordinator.connect(review, confirmDuplicate: true)
        let updated = try await next.coordinator.synchronize()
        #expect(updated.binding?.key.vaultID == prior.key.vaultID)
        #expect(updated.binding?.key.repositoryID == 725)
        #expect(updated.binding?.id != prior.id)
        #expect(await original.authorizations == previous)
        #expect(await original.accepted == 0)
        #expect(await fork.accepted == 1)
    }

    @Test func discoveryWarnsForAuthorizedForkAndHidesDifferentAccountName() async throws {
        let original = MemoryRemote(), fork = MemoryRemote()
        let files = try emptyVault()
        await original.setup(files)
        await fork.setup(files)
        await fork.tweak(id: 887, name: "assignment")
        let a = try Lab(original), b = try Lab(fork)
        let listing = try await a.coordinator.discover()
        let aliases = listing.repositories.compactMap { CloudVaultReference($0) }
        let same = try await a.coordinator.preview(
            original.repository, branch: "main", options: .init(),
            knownVaults: aliases)
        #expect(same.duplicateRepositories.isEmpty)
        let other = try await b.coordinator.preview(
            fork.repository, branch: "main", options: .init(),
            knownVaults: aliases)
        #expect(other.duplicateRepositories == [MemoryRemote.repo.fullName])
        let stranger = GitHubVaultRepository(
            id: 705, nodeID: "FixtureZ", installationID: 73, userID: 840,
            owner: "assigned-elsewhere", name: "unknown", defaultBranch: "main", visibility: "private",
            canWrite: true, hashAlgorithm: "sha1")
        let privateReference = try CloudBinding(
            repository: stranger, manifest: same.binding.manifest, branch: "main",
            options: .init(), context: "other")
        let hidden = try await b.coordinator.preview(
            fork.repository, branch: "main", options: .init(),
            knownVaults: [CloudVaultReference(privateReference)])
        #expect(hidden.duplicateRepositories == ["另一账号的本机资料库"])
        await #expect(throws: SyncIssue.reviewRequired) { try await b.coordinator.connect(hidden) }
        #expect(await fork.accepted == 0)
    }
}

extension CloudDuplicateVaultTests {
    @Test func authenticatedEmptyAndUninstalledStatesAreNotAnEmptyVault() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        func installation(_ access: String, suspended: Bool = false) -> CloudInstallation {
            .init(id: 7, account: "student", selection: "selected", suspended: suspended, contents: access)
        }
        let pairs: [([CloudInstallation], CloudDirectory.Access)] = [
            ([], .notInstalled),
            ([installation("read", suspended: true)], .suspended),
            ([installation("none")], .missingContentsPermission),
            ([installation("read", suspended: true), installation("write")], .noAuthorizedRepositories),
        ]
        for (installations, expected) in pairs {
            await hub.offer(.init(installations: installations, repositories: []))
            let directory = try await lab.coordinator.discover()
            #expect(directory.access == expected)
            #expect(directory.repositories.isEmpty)
        }
        await hub.setup(["README.md": Data("not a vault".utf8)])
        await hub.offer(.init(installations: [installation("read")], repositories: [MemoryRemote.repo]))
        let missing = try await lab.coordinator.discover()
        #expect(missing.access == .noMatchingVault)
        #expect(missing.repositories.first?.explanation != nil)
        await hub.setup(try emptyVault())
        let legal = try await lab.coordinator.discover()
        #expect(legal.access == .available)
        #expect(legal.repositories.first?.manifest != nil)
        #expect(await hub.accepted == 0)
    }
}
