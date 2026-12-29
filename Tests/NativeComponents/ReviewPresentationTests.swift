import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func explicitReviewShowsScheduleAndDeduplicatesRapidCommands() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let block = try #require(lesson.blocks.first?.id)
        let session = host.session
        let view = ReviewPopover(session: session, block: block, close: {})
        _ = try await host.render(view, width: 350, height: 166, title: "review-new")
        let start = try await host.text("review-new")
        #expect(start.contains("记住了") && start.contains("轻松") && start.contains("私有仓库"))
        let review = VaultReviewEvent(subjectID: block, role: "block", date: .now, result: .good)
        var results = [String?]()
        session.recordReview(review) { results.append($0) }
        session.recordReview(.init(subjectID: block, role: "block", date: .now, result: .hard)) {
            results.append($0)
        }
        try await host.waitFor { session.operation == nil }
        #expect(results.count == 1 && results.first! == nil)
        #expect(session.notice?.contains("建议下次复习") == true)
        #expect(try await host.library.cloudSummary().pending.count == 1)
        #expect(session.personal.reviewEvents == [review.id: review])
        #expect(session.personal.entry(block) == ProgressEntry())
        let service = CloudFixture.service(host.library)
        #expect(try await service.synchronize().phase == .synced)
        try await host.refresh()
        _ = try await host.render(view, width: 350, height: 254, dark: true, title: "review-saved")
        let committed = try await host.text("review-saved")
        #expect(committed.contains("建议下次复习") && committed.contains("已复习1次"))
        #expect(committed.contains("云端已确认"))
        let second = try await host.companionWindow()
        #expect(second.personal.reviews(for: block) == [review])
        print("NATIVE_REVIEW retained=1 rapid=2 schedule=v1 companion=true")
    }

    @Test func reviewPopoverSeparatesLocalQueueFromLibraryRestrictions() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let block = try #require(lesson.blocks.first?.id)
        let service = CloudFixture.service(host.library)
        let view = ReviewPopover(session: host.session, block: block, close: {})
        func verify(_ name: String, _ status: String) async throws {
            let event = VaultReviewEvent(subjectID: block, role: "block", date: .now, result: .hard)
            try await host.library.recordReview(event)
            try await host.refresh()
            #expect(host.model.summary?.reviewDelivery(for: event) == .queued)
            let title = "review-" + name
            _ = try await host.render(view, width: 360, height: 395, title: title)
            let label = try await host.text(title)
            #expect(label.contains("本机") && label.contains("排队") && label.contains(status))
            #expect(!label.contains("云端已确认"))
        }
        await CloudFixture.remote.tweak(canWrite: false)
        try await service.synchronize()
        try await verify("readonly", "只读")
        await CloudFixture.remote.tweak(canWrite: true)
        try await service.synchronize()
        host.model.online = false
        try await verify("offline", "离线")
        host.model.online = true
        host.model.needsLogin = true
        try await verify("authorization", "授权")
        host.model.needsLogin = false
        host.model.problem = "模拟失败"
        try await verify("failure", "失败")
        host.model.problem = nil
        try await host.library.pauseCloud(true)
        try await verify("paused", "暂停")
        try await host.library.pauseCloud(true, disconnect: true)
        try await verify("disconnected", "断开")
        #expect(host.session.personal.reviews(for: block).count == 6)
    }
}
