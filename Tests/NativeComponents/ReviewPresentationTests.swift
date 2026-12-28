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
        let second = try await host.companionWindow()
        #expect(second.personal.reviews(for: block) == [review])
        print("NATIVE_REVIEW retained=1 rapid=2 schedule=v1 companion=true")
    }
}
