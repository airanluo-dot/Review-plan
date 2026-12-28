#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

@Suite struct DownloadLocationTests {
    @Test func bookmarkPersistenceOwnerIsolationAndRemovalDoNotDeleteFiles() async throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("独立下载")
        try FileTree.ensure(destination)
        let chosen = try DownloadDirectory(destination)
        let output = destination.appendingPathComponent("原文件.txt")
        try Data("已有资料".utf8).write(to: output)
        let owner = DownloadOwner(
            profile: "isolated", libraryID: "library", userID: 71, bindingID: UUID(), base: root)
        let first = DownloadLocations()
        #expect(try await first.resolve(for: owner) == nil)
        try await first.save(chosen, for: owner)
        let reopened = DownloadLocations()
        let restored = try #require(try await reopened.resolve(for: owner))
        #expect(restored.matches(chosen.folder))
        let otherOwners = [
            DownloadOwner(
                profile: "isolated", libraryID: "second", userID: 71, bindingID: owner.bindingID, base: root),
            DownloadOwner(
                profile: "isolated", libraryID: "library", userID: 72, bindingID: owner.bindingID, base: root),
            DownloadOwner(profile: "isolated", libraryID: "library", userID: 71, bindingID: UUID(), base: root),
            DownloadOwner(
                profile: "other", libraryID: "library", userID: 71, bindingID: owner.bindingID, base: root),
        ]
        for other in otherOwners { #expect(try await reopened.resolve(for: other) == nil) }
        let defaultPath = owner.directory.appendingPathComponent("destination.plist")
        let foreign = try #require(otherOwners.first)
        try FileTree.ensure(foreign.directory)
        try FileManager.default.copyItem(
            at: defaultPath, to: foreign.directory.appendingPathComponent("destination.plist"))
        await #expect(throws: DownloadJobError.chooseAgain) { try await reopened.resolve(for: foreign) }
        #expect(try await DownloadHistory().page(owner: owner).damaged == 0)
        try await reopened.forget(for: owner)
        #expect(try await first.resolve(for: owner) == nil)
        #expect(try Data(contentsOf: output) == Data("已有资料".utf8))
        print("DOWNLOAD_FOLDER bookmarks=1 ownerBoundaries=4 copiedRecordRejected=true originalKept=true")
    }

    @Test func replacementAndNewProtectionInvalidateAnOldSelection() async throws {
        let home = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("资料")
        try FileTree.ensure(folder)
        let owner = DownloadOwner(profile: "test", libraryID: "lib", userID: nil, bindingID: nil, base: home)
        let chosen = try DownloadDirectory(folder)
        let controls = DownloadLocations()
        try await controls.save(chosen, for: owner)
        let excluded = DownloadLocationPolicy { candidate in
            try DownloadLocationPolicy.check(candidate, outside: [folder])
        }
        await #expect(throws: DownloadJobError.protectedFolder) {
            try await controls.resolve(for: owner, policy: excluded)
        }
        await #expect(throws: DownloadJobError.protectedFolder) {
            try await controls.save(chosen, for: owner, policy: excluded)
        }
        let previous = home.appendingPathComponent("原目录")
        try FileManager.default.moveItem(at: folder, to: previous)
        try FileTree.ensure(folder)
        #expect(throws: DownloadJobError.chooseAgain) { try chosen.recheck() }
        if let renewed = try? await controls.resolve(for: owner) {
            #expect(renewed.matches(chosen.folder))
            #expect(!renewed.matches(try PublicFolder(folder)))
        }
        let safe = try PublicDownloadLink("https://files.example.com/notes.txt")
        await #expect(throws: DownloadJobError.chooseAgain) {
            try await PublicDownloads(history: DownloadHistory()).enqueue(
                safe, destination: folder, filename: nil, owner: owner, selection: chosen)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func accountAndLegacyLibrarySupportDirectoriesCannotReceiveManualDownloads() throws {
        let support = URL.applicationSupportDirectory
        for name in [
            "Review plan", "ReviewPlan", "reviewplan/Cloud", "ReviewPlan/GitHubCooldowns", "Review plan/Downloads",
        ] {
            #expect(throws: DownloadJobError.protectedFolder) {
                try DownloadLocationPolicy.checkApplicationData(support.appendingPathComponent(name))
            }
        }
        try DownloadLocationPolicy.checkApplicationData(support.appendingPathComponent("ReviewPlan-notes"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEW_PLAN_KEYCHAIN_TESTS"] == "1"))
    func isolatedNativeKeychainRoundTripReplacesAndPurgesOnlyOwnExplicitAddress() throws {
        let store = DownloadLinkKeychain(), id = UUID(), root = try RPFixture.folder()
        let key = UUID().uuidString
        let owner = DownloadOwner(profile: key, libraryID: "link-fixture", userID: 71, bindingID: nil, base: root)
        let other = DownloadOwner(profile: key, libraryID: "link-fixture", userID: 72, bindingID: nil, base: root)
        defer {
            try? store.replace(id, owner: owner, with: nil)
            try? FileManager.default.removeItem(at: root)
        }
        let first = try PublicDownloadLink("https://files.example.com/demo.txt?lease=fixture-a")
        let next = try PublicDownloadLink("https://files.example.com/demo.txt?lease=fixture-b")
        #expect(try store.read(id, owner: owner) == nil)
        try store.replace(id, owner: owner, with: first)
        #expect(try store.read(id, owner: owner)?.url == first.url)
        #expect(try store.read(id, owner: other) == nil)
        try store.replace(id, owner: owner, with: next)
        #expect(try DownloadLinkKeychain().read(id, owner: owner)?.url == next.url)
        try store.replace(id, owner: owner, with: nil)
        #expect(try store.read(id, owner: owner) == nil)
        print("DOWNLOAD_KEYCHAIN isolatedItem=true differentAccountRejected=true rotate=true removed=true")
    }
}
#endif
