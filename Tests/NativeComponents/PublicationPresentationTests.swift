import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func queueDistinguishesDefinitiveRefusalFromUnknownResponse() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let document = try #require(try await host.seed().modules.first)
        let block = try #require(document.blocks.first)
        _ = try await host.library.edit(
            module: document.id, block: block.id, expected: block.text,
            text: "synthetic body must stay out of the queue")
        let engine = CloudFixture.service(host.library), hub = CloudFixture.remote
        await hub.before { throw CloudTransportError.rulesRejected }
        await #expect(throws: CloudTransportError.rulesRejected) { try await engine.synchronize() }
        try await host.refresh()
        let first = try #require(host.model.summary?.publication)
        _ = try await host.render(
            CloudPublicationView(model: host.model, review: first).padding(16),
            width: 566, height: 255, title: "publication-prepared")
        let prepared = try await host.text("publication-prepared")
        #expect(prepared.contains("尚未发布") && prepared.contains("暂停并保留修改"))
        #expect(!prepared.contains("syntheticbody"))
        await hub.after { throw CloudTransportError.network }
        await #expect(throws: CloudTransportError.network) { try await engine.synchronize() }
        try await host.refresh()
        let checking = try #require(host.model.summary?.publication)
        _ = try await host.render(
            CloudPublicationView(model: host.model, review: checking).padding(16),
            width: 566, height: 255, dark: true, title: "publication-unconfirmed")
        let waiting = try await host.text("publication-unconfirmed")
        #expect(waiting.contains("核对") && waiting.contains("请求已发出"))
        #expect(!waiting.contains("暂停并保留修改") && !waiting.contains("syntheticbody"))
        #expect(try await engine.synchronize().phase == .synced)
        print("NATIVE_PUBLICATION beforeSubmit=defer afterSubmit=verify confidentialBodyVisible=false")
    }
}

extension NativeSyncTests {
    @Test func previewExplainsThePrivacyOfQueuedChangesBeforeNarrowingScope() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        var entry = ProgressEntry()
        entry.note = "only visible inside the note editor"
        _ = try await host.library.record(lesson.id, expected: .init(), value: entry)
        let service = CloudFixture.service(host.library)
        let policy = SyncOptions(personal: .init(progress: false))
        let review = try await service.preview(
            MemoryRemote.repo, branch: "main", options: policy, resetBaseline: true)
        #expect(review.excludedPendingCount == 1 && !review.needsNewBaseline)
        let panel = CloudFirstReview(
            value: review, libraryName: "测试课程", publicAccepted: .constant(false),
            duplicateAccepted: .constant(false), busy: false, back: {}, confirm: { _ in })
        _ = try await host.render(panel, width: 710, height: 545, title: "scope-exclusions")
        let text = try await host.text("scope-exclusions")
        #expect(text.contains("待传修改") && text.contains("只留在本机"))
        #expect(!text.contains("onlyvisible"))
        #expect(try await host.library.cloudSummary().pending.count == 1)
        #expect(try await host.library.scan().personal.entry(lesson.id) == entry)
    }
}
