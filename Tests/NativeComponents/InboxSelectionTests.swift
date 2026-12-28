import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func aHiddenLessonAndUnitCannotRemainSelectedForImport() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let visible = InboxTargetMatches(catalog: host.session.catalog, query: " 基础语法 ")
        #expect(
            visible.visibleLesson(lesson.id) == lesson.id && visible.visibleUnit(lesson.unit.id) == lesson.unit.id)
        let filtered = InboxTargetMatches(catalog: host.session.catalog, query: "999928")
        #expect(filtered.lessons.isEmpty && filtered.units.isEmpty)
        #expect(filtered.visibleLesson(lesson.id) == nil && filtered.visibleUnit(lesson.unit.id) == nil)
        let destination = VaultDestination.newCourse(course: "数学", unit: "第二章", lesson: "导数")
        let chooser = InboxDestinationChooser(session: host.session, destination: .constant(destination))
        _ = try await host.render(chooser, width: 500, height: 308, dark: true, title: "new-course-target")
        let text = try await host.text("new-course-target")
        #expect(text.contains("选择导入位置") && text.contains("新建课程") && text.contains("选用此位置"))
        #expect(text.contains("数学") && text.contains("第二章") && text.contains("导数"))
        #expect(try await host.library.cloudSummary().pending.isEmpty)
    }
}
