import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func unfinishedRepositoryReceiptsCanBeInspectedWithoutConnectingOrPublishing() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let parent = host.root.appendingPathComponent("origin")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let author = Library(root: parent, home: host.root.appendingPathComponent("authorState"))
        let repo = CloudFixture.remote
        await repo.tweak()
        await repo.connectivity(true)
        await repo.hidden(false)
        await repo.setup([VaultManifest.path: try VaultManifest(displayName: "缓存测试").encoded()])
        let cid = UUID(), uid = UUID()
        _ = try await author.create(.course, title: "合成资料", id: cid)
        _ = try await author.create(.unit(course: cid), title: "测试", id: uid)
        _ = try await author.create(.lesson(unit: uid), title: "讲义", id: UUID())
        let a = CloudFixture.service(author)
        try await a.connect(a.preview(MemoryRemote.repo, branch: "main", options: .init()))
        _ = try await a.synchronize()
        let engine = CloudFixture.service(host.library)
        _ = try await engine.preview(MemoryRemote.repo, branch: "main", options: .init())
        let inventory = try await engine.previewCache()
        #expect(inventory.files >= 4 && inventory.bytes > 0)
        _ = try await host.render(
            Form { PreviewCacheSection(model: host.model, storage: inventory) }.formStyle(.grouped),
            width: 580, height: 224, title: "unconnected-cache")
        let text = try await host.text("unconnected-cache")
        #expect(text.contains("预览缓存") && text.contains("已下载") && !text.contains("重新下载") && text.contains("清理"))
        #expect(try await engine.clearPreviewCache(inventory) == inventory.bytes)
        #expect(try await engine.previewCache().bytes == 0)
        #expect(try await host.library.cloudSummary().binding == nil)
        #expect(try await host.library.scan().catalog.lessons.isEmpty)
    }
}
