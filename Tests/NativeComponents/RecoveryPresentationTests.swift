import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func recoveryImpactRenderedWithDestinationAndCountsButNoMemoText() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed(automatic: false)
        let module = try #require(lesson.modules.first)
        let block = try #require(module.blocks.first)
        let changed = try await host.library.edit(
            module: module.id, block: block.id, expected: block.text, text: "第二版")
        let point = try #require(changed.point)
        let history = try await host.library.history()
        _ = try await host.render(
            RecoveryHistory(session: host.session, points: history),
            width: 610, height: 490, title: "history-list")
        let list = try await host.text("history-list")
        #expect(list.contains("查看影响") && list.contains("恢复点"))
        let plan = try await host.library.previewUndo(point)
        _ = try await host.render(
            RecoveryImpact(plan: plan).padding(22), width: 610, height: 445,
            dark: true, title: "history-effect")
        let effect = try await host.text("history-effect")
        #expect(effect.contains("替换1项") && effect.contains("student/review") && effect.contains("main"))
        #expect(!effect.contains("再次核对") && effect.contains("手动同步"))
        var entry = ProgressEntry()
        entry.note = "NEVER PRINT THIS MEMO"
        _ = try await host.library.record(block.id, expected: .init(), value: entry)
        let memoPoint = try #require(try await host.library.history().first)
        let memo = try await host.library.previewUndo(memoPoint)
        _ = try await host.render(
            RecoveryImpact(plan: memo).padding(22),
            width: 610, height: 445, title: "history-private")
        let privateEffect = try await host.text("history-private")
        #expect(privateEffect.contains("学习进度") && privateEffect.contains("私人学习记录"))
        #expect(!privateEffect.contains("NEVER") && !privateEffect.contains("MEMO"))
        #expect(try await host.library.scan().personal.entry(block.id) == entry)
        print("NATIVE_UNDO rehearsal=true private-redacted=true common-plan=true")
    }
}
