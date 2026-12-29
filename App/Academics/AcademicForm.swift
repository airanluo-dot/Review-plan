import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct AcademicForm<Fields: View>: View {
    let context: AcademicContext
    let title: String
    var confirm = "保存"
    var remove: (() throws -> Void)?
    let save: () throws -> Void
    @ViewBuilder var fields: () -> Fields
    @State private var confirmRemoval = false
    @State private var input = StudyFormFocus()
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(18)
            Divider()
            Form { fields() }.formStyle(.grouped)
            Divider()
            if let message = problem ?? context.session.error {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 18).padding(.top, 10)
                    .accessibilityIdentifier("academics.problem")
            }
            HStack {
                if remove != nil {
                    Button("删除…", role: .destructive) { confirmRemoval = true }
                        .accessibilityIdentifier("academics.remove")
                }
                Spacer()
                if context.session.busy != nil { ProgressView().controlSize(.small) }
                Button("取消") {
                    context.session.error = nil
                    context.nav.sheet = nil
                }
                .keyboardShortcut(.cancelAction)
                Button(confirm) { run(save) }.keyboardShortcut(.defaultAction).disabled(input.composing)
                    .accessibilityIdentifier("academics.save")
            }
            .padding(16)
        }
        .frame(minWidth: 440, idealWidth: 490, maxWidth: 720, minHeight: 310, idealHeight: 500, maxHeight: 680)
        .protectStudyForm(input, in: context.session, dirty: true)
        .interactiveDismissDisabled()
        .alert("删除这条学业记录？", isPresented: $confirmRemoval) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { if let remove { run(remove) } }
        } message: {
            Text("不会删除关联的课件。若有其他学业记录仍在使用它，请先调整关联。")
        }
    }

    private func run(_ action: () throws -> Void) {
        guard input.finishEditing() else { return }
        problem = nil
        context.session.error = nil
        do { try action() } catch { problem = error.localizedDescription }
    }
}

struct AcademicSourceChoice: View {
    let context: AcademicContext
    @Binding var selection: UUID?
    @State private var query = ""
    @State private var results: [SearchHit] = []
    @State private var searching = false

    var body: some View {
        Section("关联原文") {
            if let id = selection {
                HStack {
                    Label(context.session.catalog?.identities[id] ?? "原内容暂不可用", systemImage: "link")
                        .font(.callout).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button("解除关联") { selection = nil }
                }
            }
            if let source = context.source, source != selection {
                Button("使用当前阅读的内容块") { selection = source }
            }
            TextField("搜索原文", text: $query, prompt: Text("输入正文中的关键词"))
                .accessibilityIdentifier("academics.source.search")
            if searching {
                ProgressView().controlSize(.small)
            } else if !query.isEmpty && results.isEmpty {
                Text("没有匹配的内容块").foregroundStyle(.secondary)
            }
            ForEach(results) { hit in
                Button {
                    selection = hit.blockID
                    query = ""
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hit.context + " › " + hit.title).font(.caption).foregroundStyle(.secondary).lineLimit(
                            1)
                        Text(hit.excerpt).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: query) {
            results = []
            searching = false
            guard !query.isEmpty, let index = context.session.snapshot?.index else { return }
            searching = true
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let term = query
            let worker = Task.detached(priority: .userInitiated) {
                Array(index.search(term, limit: 80).filter { $0.blockID != nil }.prefix(8))
            }
            let hits = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, query == term else { return }
            results = hits
            searching = false
        }
    }
}

/// Separate the displayed draft from the parsed value. A mistyped mark must
/// never leave the previous valid number bound to a seemingly valid form.
struct AcademicNumber: View {
    let label: String
    @Binding var value: Double
    var compact = false
    @State private var text: String

    init(_ label: String, value: Binding<Double>, compact: Bool = false) {
        self.label = label
        _value = value
        self.compact = compact
        _text = State(initialValue: Self.display(value.wrappedValue))
    }

    static func display(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        var text = String(value)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
    }

    static func parse(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }

    var body: some View {
        Group {
            if compact { input.labelsHidden().textFieldStyle(.roundedBorder) } else { input }
        }
        .onChange(of: value) { _, updated in
            if updated.isFinite, Self.parse(text) != updated { text = Self.display(updated) }
        }
    }

    private var input: some View {
        TextField(
            label,
            text: Binding(
                get: { text },
                set: { raw in
                    text = raw
                    value = Self.parse(raw) ?? .nan
                })
        )
        .foregroundStyle(value.isFinite ? Color.primary : Color.red)
        .accessibilityHint(value.isFinite ? "" : "请输入有效数字")
    }
}

struct AcademicCourseChoice: View {
    let context: AcademicContext
    @Binding var selected: UUID?
    var all = "全部课程"

    var body: some View {
        let labels = context.courseLabels
        Picker("课程", selection: $selected) {
            Text(all).tag(nil as UUID?)
            ForEach(context.record.courses) { course in
                Text(labels[course.id] ?? course.title).tag(Optional(course.id))
            }
        }
    }
}

struct AcademicTaskChoice: View {
    let context: AcademicContext
    let courseID: UUID?
    @Binding var selected: UUID?

    var body: some View {
        Picker("关联评分项目", selection: $selected) {
            Text("不关联").tag(nil as UUID?)
            ForEach(context.record.assessments.filter { $0.courseID == courseID }) { item in
                Text(item.title).tag(Optional(item.id))
            }
        }
        .disabled(courseID == nil)
    }
}

struct AcademicCardEditor: View {
    let context: AcademicContext
    let target: UUID
    @State var prompt: String
    let source: UUID?
    @State private var answer = ""

    var body: some View {
        AcademicForm(context: context, title: "加入复习", confirm: "添加卡片", save: save) {
            Section("问题") { TextEditor(text: $prompt).frame(minHeight: 60) }
            Section("答案与解法") { TextEditor(text: $answer).frame(minHeight: 100) }
            Text("卡片与当前学业项目关联，保存在本库的私人学习记录中。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func save() throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ContentError("复习卡片", "请填写问题和答案。") }
        guard context.record.recordIDs.contains(target) else { throw context.stale }
        context.session.updateLearning(
            "添加学业复习卡片",
            {
                try $0.addCard(
                    prompt: prompt, answer: answer, sourceBlockID: source,
                    relatedArea: .academics, relatedID: target)
            }, onSaved: { context.nav.sheet = nil })
    }
}
