import AppKit
import PDFKit
import StudyCanvas
import StudyCore
import StudyMath
import StudyStore
import SwiftUI
import UniformTypeIdentifiers

struct MathOutputMenu: View {
    let session: Session
    let title: String
    let sourceBlock: UUID?
    let relatedID: UUID?
    let markdown: () throws -> String
    var question: String = ""
    var solution: String?
    @State private var card: StudyCard?

    var body: some View {
        Menu {
            Button("复制 Markdown") {
                withContent { text in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            Button("制作复习卡片…") {
                withContent { text in
                    card = StudyCard(
                        prompt: question, answer: solution ?? text, sourceBlockID: sourceBlock,
                        relatedArea: relatedID == nil ? nil : .math, relatedID: relatedID)
                }
            }
            if let lesson = session.lesson {
                Divider()
                if let block = session.block {
                    Button("追加到「\(session.module?.title ?? lesson.title)」当前块的个人备注") {
                        withContent { text in
                            session.update(block.id) { progress in
                                if !progress.note.isEmpty { progress.note += "\n\n" }
                                progress.note += text
                            }
                            session.openStudySource(block.id)
                        }
                    }
                }
                Button("放入「\(lesson.title)」的私人画布") {
                    withContent { text in
                        guard let board = session.boardDraft(for: lesson), !board.unreadable else {
                            throw ContentError("数学", "当前画布无法读取，请先在画布中检查原记录。")
                        }
                        var layout = board.layout
                        guard layout.addCalculation(text, beside: session.block?.id) != nil else {
                            throw ContentError("数学", "无法在当前视口放置推演，请先调整画布。")
                        }
                        board.change(layout)
                        session.showReading(.board)
                        session.boardSelection = nil
                    }
                }
            }
            Divider()
            Button("导出 PDF…") { withContent { session.exportMathematics(title: title, body: $0) } }
        } label: {
            Label("发送与导出", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("复制、制作复习卡片、加入个人备注或画布、导出 PDF")
        .accessibilityIdentifier("math.output")
        .sheet(item: $card) { initial in
            MathCardCreation(session: session, initial: initial)
        }
    }

    private func withContent(_ body: (String) throws -> Void) {
        do {
            let text = try markdown()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ContentError("数学", "请先输入内容。")
            }
            try body(text)
        } catch { session.error = error.localizedDescription }
    }
}

extension Session {
    func exportMathematics(title: String, body: String) {
        guard let library, ready else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = String(title.prefix(60)).replacingOccurrences(of: "/", with: "-") + ".pdf"
        save.title = "导出数学笔记"
        save.message = "PDF 会包含本次选择的私人学习内容，请在资料库外保存并核对分享范围。"
        guard save.runModal() == .OK, let destination = save.url else { return }
        perform("导出数学 PDF") {
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            let path = ContentPath.key(destination.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
            for folder in [library.root, library.home] {
                let root = ContentPath.key(folder.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
                guard !path.hasPrefix(root) else { throw ContentError("", "请在资料库以外保存 PDF。") }
            }
            let section = ReadingPDF.Section(title: "数学", blocks: [body])
            let data = try ReadingPDF.render(title: title, sections: [section], originals: [])
            guard let document = PDFDocument(data: data), document.pageCount > 0 else {
                throw ContentError("数学", "PDF 未通过校验，未写入文件。")
            }
            try Task.checkCancellation()
            try data.write(to: destination, options: .atomic)
            self.notice = "已导出 \(document.pageCount) 页数学 PDF。"
        }
    }
}

private struct MathCardCreation: View {
    let session: Session
    let initial: StudyCard
    @State private var value: StudyCard
    @Environment(\.dismiss) private var dismiss

    init(session: Session, initial: StudyCard) {
        self.session = session
        self.initial = initial
        _value = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("制作复习卡片").font(.title2.weight(.semibold))
            MathWritingField(label: "问题", text: $value.prompt, owner: session.mathematics)
            MathWritingField(label: "答案与解析", text: $value.answer, owner: session.mathematics)
            if let error = session.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text("加入当前资料库的「今日复习」").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("加入复习") {
                    session.updateLearning(
                        "加入数学复习卡片",
                        { records in
                            try records.addCard(
                                prompt: value.prompt, answer: value.answer, sourceBlockID: value.sourceBlockID,
                                relatedArea: value.relatedArea, relatedID: value.relatedID)
                        }, onSaved: { dismiss() })
                }.keyboardShortcut(.defaultAction).disabled(
                    session.mathematics.composing || value.prompt.isEmpty || value.answer.isEmpty)
            }
        }
        .padding(20).frame(width: 520, height: 450)
        .disabled(session.busy != nil)
        .mathDraft(value, initial: initial, state: session.mathematics)
    }
}

struct MathWritingField: View {
    let label: String
    @Binding var text: String
    let owner: MathematicsState
    @State private var insertion = NativeEditorSelection()
    @State private var composing = false
    @State private var preview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.headline)
                Spacer()
                if !preview { FormulaInsertButton(insert: { insertion.insert($0) }).disabled(composing) }
                Button(preview ? "编辑" : "预览") { preview.toggle() }.disabled(composing)
            }
            if preview {
                ScrollView { MathText(text, size: 15) }.frame(minHeight: 68)
            } else {
                NativeEditor(
                    text: $text, label: label,
                    composing: { value in
                        composing = value
                        owner.composing = value
                    }, insertion: insertion
                )
                .frame(minHeight: 68)
            }
        }
    }
}

extension View {
    @MainActor func mathDraft<T: Encodable & Equatable>(_ draft: T, initial: T, state: MathematicsState)
        -> some View
    {
        self.interactiveDismissDisabled(draft != initial || state.composing)
            .onChange(of: draft) { _, value in
                state.modalDraft = value == initial ? nil : try? JSONEncoder().encode(value)
            }
            .onDisappear {
                state.modalDraft = nil; state.composing = false
            }
    }
}
