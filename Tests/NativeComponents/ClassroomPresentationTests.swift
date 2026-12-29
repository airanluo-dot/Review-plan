import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func privateClassroomReadsPDFAndNavigatesSavedCitationsWithoutAnyProvider() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let session = host.session
        let path = try #require(ProcessInfo.processInfo.environment["REVIEWPLAN_SOURCE_ROOT"])
        let url = URL(fileURLWithPath: path)
            .appendingPathComponent("Examples/Starter/数学/复数/复数根/附件/讲义.pdf")
        let original = try LearningMediaImport.prepare(url)
        let capture = try await Task.detached { try NativeStudyImport.read(original) }.value
        #expect(capture.kind == .pdf)
        #expect(capture.passages.contains { $0.page == 2 && $0.text.localizedCaseInsensitiveContains("Check") })
        let base = try #require(session.snapshot)
        var records = base.learning
        let doc = ClassroomDocument(
            title: "复数讲义", kind: .pdf, passages: capture.passages, mediaID: original.media.id,
            sourceBlockID: lesson.blocks.first?.id, lessonID: lesson.id, courseID: lesson.course.id)
        records.classroom.documents = [doc]
        records.media = [original.media]
        let updated = try await host.library.saveLearning(records, from: base, title: "保存虚构讲义", adding: [original])
        session.acceptLearning(updated)
        session.showStudy(.classroom, target: doc.id)
        _ = try await host.render(
            ClassroomWorkspace(session: session), width: 795, height: 505, title: "classroom-document")
        #expect(session.classroom.selectedDocumentID == doc.id)
        #expect(session.classroom.useModel == false)
        session.classroom.analyze(.summary, selected: .document(doc.id), session: session)
        try await host.waitFor { session.classroom.activity == nil }
        guard case .review(let preview) = session.classroom.sheet else {
            Issue.record("Expected a local preview")
            return
        }
        #expect(preview.result.model == nil)
        #expect(session.learning.classroom.results.isEmpty)
        let reference = try #require(preview.result.suggestions.first?.citations.first)
        session.classroom.sheet = nil
        session.classroom.open(reference, in: session)
        #expect(session.classroom.selectedPassage != nil)
        #expect(try await host.library.cloudSummary().pending.isEmpty)
        let originalBlock = try #require(lesson.blocks.first)
        session.openStudySource(originalBlock.id)
        #expect(session.studyArea == nil && session.blockID == originalBlock.id)
    }

    @Test func externalConsentUsesActualRequestAndPreservesDraftUntilExplicitApproval() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        _ = try await host.seed()
        let session = host.session
        var config = StudyAIConfiguration()
        config.model = "Synthetic Model"
        config.address = "https://model.example/v1"
        let plan = try StudyAIRequest(
            configuration: config, task: .question, question: "What is a slope?",
            sources: [
                .init(source: .block(UUID()), title: "Unsent title", excerpt: "Rise divided by run.")
            ])
        session.classroom.sheet = .consent(plan, false)
        #expect(session.needsCloseProtection)
        #expect(!plan.preview.contains("Unsent title"))
        #expect(plan.preview.contains("Rise divided by run."))
        _ = try await host.render(
            ModelConsent(session: session, request: plan, truncated: false),
            width: 580, height: 450, dark: true, title: "classroom-consent-dark")
        session.classroom.cancelAll()
        #expect(!session.needsCloseProtection)
        #expect(session.learning.classroom.results.isEmpty)
        #expect(try await host.library.cloudSummary().pending.isEmpty)
    }

    @Test func insertingFormulaReplacesSelectedUTF16RangeAndUsesNativeUndo() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let selection = NativeEditorSelection()
        var source = "例一 😀 求根"
        let binding = Binding(get: { source }, set: { source = $0 })
        let view = try await host.render(
            NativeEditor(text: binding, label: "数学插入", composing: { _ in }, insertion: selection),
            width: 560, height: 250, title: "formula-utf16")
        let field = try #require(host.nativeViews(NSTextView.self, in: view).first)
        field.setSelectedRange((source as NSString).range(of: "😀"))
        #expect(selection.selectedText == "😀")
        selection.insert("$x^2$")
        #expect(source == "例一 $x^2$ 求根")
        field.undoManager?.undo()
        try await host.waitFor { source == "例一 😀 求根" }
    }
}
