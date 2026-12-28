import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func downloadFormOffersDefaultFolderAndSeparatesOptionalKeychainChoice() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let owner = DownloadOwner.local(profile: LibraryLocation.profile)
        let policy = DownloadLocationPolicy.reviewPlan(nil, owner: owner)
        let folder = host.root.appendingPathComponent("讲义下载")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        guard LibraryLocation.profile.hasPrefix("Tests-") else { throw SyncIssue.protected }
        let defaultLocation = try DownloadDirectory(folder)
        try await DownloadLocations.shared.save(defaultLocation, for: owner, policy: policy)
        do {
            let form = Form { DownloadLocationControls(model: nil, owner: owner) }.formStyle(.grouped)
            _ = try await host.render(form, width: 615, height: 210, title: "folder-display")
            let labels = try await host.text("folder-display")
            #expect(labels.contains("默认下载文件夹") && labels.contains("在访达中打开") && labels.contains("每次选择"))
            let panel = DownloadLinkSheet(request: .init(owner: owner), model: nil)
            _ = try await host.render(panel, width: 496, height: 354, dark: true, title: "new-link")
            let entry = try await host.text("new-link")
            #expect(entry.contains("选择文件夹") && entry.contains("钥匙串") && entry.contains("开始下载"))
            #expect(!entry.contains("本次运行") && entry.contains("讲义下载"))
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        } catch {
            try? await DownloadLocations.shared.forget(for: owner)
            throw error
        }
        try await DownloadLocations.shared.forget(for: owner)
        #expect(try await DownloadLocations.shared.resolve(for: owner) == nil)
    }
}
