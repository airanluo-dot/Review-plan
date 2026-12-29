import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct EnglishWriting: View {
    let session: Session
    @Bindable var navigation: EnglishNavigation
    @State private var editing: EssayEdit?
    @State private var deleting: EnglishEssay?

    private var essays: [EnglishEssay] { session.learning.english.essays }
    private var current: EnglishEssay? { essays.first(where: { $0.id == navigation.essayID }) }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(essays.reversed(), selection: $navigation.essayID) { essay in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(essay.title).fontWeight(.medium).lineLimit(2)
                        Text("\(essay.revisions.count) 个版本").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4).tag(essay.id)
                    .contextMenu {
                        Button("继续写作…") { editing = .init(original: essay, basis: essay.revisions.last) }
                        Button("删除作文…", role: .destructive) { deleting = essay }
                    }
                }.listStyle(.inset)
                Divider()
                Button("新建作文…", systemImage: "plus") { editing = .init(original: nil, basis: nil) }
                    .buttonStyle(.borderless).padding(10).accessibilityIdentifier("english.essay.new")
            }.frame(minWidth: 175, idealWidth: 215, maxWidth: 310)
            Group {
                if let essay = current {
                    EssayHistory(
                        session: session, essay: essay, edit: { editing = $0 }, delete: { deleting = essay }
                    )
                    .id(essay.id)
                } else {
                    ContentUnavailableView {
                        Label("从第一稿开始", systemImage: "square.and.pencil")
                    } description: {
                        Text("每次保存都会新增版本，可对照先前的段落和修改说明。")
                    } actions: {
                        Button("新建作文…") { editing = .init(original: nil, basis: nil) }
                    }
                }
            }.frame(minWidth: 345, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: essays.map(\.id), initial: true) { _, ids in
            if current == nil { navigation.essayID = ids.last }
        }
        .sheet(item: $editing) { editor in
            EnglishEssayEditor(session: session, draft: editor) { navigation.essayID = $0 }
        }
        .confirmationDialog(
            "删除这篇作文及所有版本？",
            isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { essay in
            Button("删除作文", role: .destructive) {
                session.updateLearning(
                    "删除作文",
                    {
                        guard $0.english.essays.contains(essay) else { throw EnglishRecord.stale }
                        $0.english.essays.removeAll { $0.id == essay.id }
                    })
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct EssayEdit: Identifiable {
    let id = UUID()
    let original: EnglishEssay?
    let basis: EnglishRevision?
}

private struct EssayHistory: View {
    let session: Session
    let essay: EnglishEssay
    let edit: (EssayEdit) -> Void
    let delete: () -> Void
    @State private var selection: UUID?
    @State private var comparison: UUID?
    @State private var diff = [EnglishRevision.Change]()

    private var current: EnglishRevision? {
        essay.revisions.first(where: { $0.id == selection }) ?? essay.revisions.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(essay.title).font(.title2.bold()).lineLimit(2)
                Spacer()
                Button("继续写作…") { edit(.init(original: essay, basis: essay.revisions.last)) }
                    .accessibilityIdentifier("english.essay.edit")
                Menu {
                    if let block = essay.sourceBlockID {
                        Button("回到原题") { session.openStudySource(block) }
                    }
                    Button("基于所选版本修改…") { edit(.init(original: essay, basis: current)) }
                    Button("删除作文…", role: .destructive, action: delete)
                } label: {
                    Label("作文操作", systemImage: "ellipsis.circle")
                }.menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
            }
            if !essay.prompt.isEmpty {
                DisclosureGroup("写作要求") { Text(essay.prompt).textSelection(.enabled).lineLimit(12) }
            }
            Picker("查看", selection: $selection) {
                ForEach(essay.revisions.indices.reversed(), id: \.self) { i in
                    Text(label(i)).tag(Optional(essay.revisions[i].id))
                }
            }
            if essay.revisions.count > 1 {
                Picker("对照", selection: $comparison) {
                    Text("只看正文").tag(UUID?.none)
                    ForEach(essay.revisions.indices.reversed(), id: \.self) { i in
                        if essay.revisions[i].id != current?.id {
                            Text(label(i)).tag(Optional(essay.revisions[i].id))
                        }
                    }
                }
            }
            if let current {
                HStack {
                    Text("\(current.words) 词").monospacedDigit()
                    if essay.wordGoal > 0 { Text("目标 \(essay.wordGoal) 词") }
                    Spacer()
                    if comparison != nil { Text("− 原段落   + 新段落") }
                }.font(.caption).foregroundStyle(.secondary)
                if !current.note.isEmpty {
                    Text("修改说明  " + current.note).font(.callout).textSelection(.enabled).lineLimit(5)
                }
                Divider()
                ScrollView {
                    if comparison != nil {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(diff.indices, id: \.self) { i in change(diff[i]) }
                        }.textSelection(.enabled)
                    } else {
                        Text(current.body).lineSpacing(6).font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }.id(current.id)
            }
        }
        .padding(18)
        .onChange(of: essay.revisions.last?.id, initial: true) { _, id in
            selection = id
            comparison = nil
        }
        .onChange(of: selection) { _, current in if current == comparison { comparison = nil } }
        .task(id: [selection, comparison]) {
            diff = []
            guard let current, let prior = essay.revisions.first(where: { $0.id == comparison }) else { return }
            let result = await Task.detached { current.changes(since: prior) }.value
            if !Task.isCancelled { diff = result }
        }
    }

    private func label(_ index: Int) -> String {
        let revision = essay.revisions[index]
        return "第 \(index + 1) 稿 · " + revision.date.formatted(date: .abbreviated, time: .shortened)
    }

    private func change(_ item: EnglishRevision.Change) -> some View {
        let prefix = item.kind == .unchanged ? "  " : item.kind == .added ? "+ " : "− "
        let tint: Color = item.kind == .added ? .green : item.kind == .removed ? .red : .clear
        return Text(prefix + item.text).lineSpacing(4)
            .padding(4).frame(maxWidth: .infinity, alignment: .leading).background(tint.opacity(0.12))
    }
}

private struct EnglishEssayEditor: View {
    let session: Session
    let draft: EssayEdit
    let saved: (UUID) -> Void
    @State private var title: String
    @State private var prompt: String
    @State private var goal: Int
    @State private var text: String
    @State private var note = ""
    @State private var block: UUID?
    @State private var words = 0
    @Environment(\.dismiss) private var dismiss

    init(session: Session, draft: EssayEdit, saved: @escaping (UUID) -> Void) {
        self.session = session
        self.draft = draft
        self.saved = saved
        _title = State(initialValue: draft.original?.title ?? "")
        _prompt = State(initialValue: draft.original?.prompt ?? "")
        _goal = State(initialValue: draft.original?.wordGoal ?? 250)
        _text = State(initialValue: draft.basis?.body ?? "")
        _block = State(initialValue: draft.original?.sourceBlockID)
    }

    private var changed: Bool {
        title != (draft.original?.title ?? "") || prompt != (draft.original?.prompt ?? "")
            || text != (draft.basis?.body ?? "") || goal != (draft.original?.wordGoal ?? 250)
            || !note.isEmpty || block != draft.original?.sourceBlockID
    }

    var body: some View {
        EnglishForm(
            session: session, title: draft.original == nil ? "新建作文" : "修改作文",
            submit: "保存为第 \((draft.original?.revisions.count ?? 0) + 1) 稿", dirty: changed,
            enabled: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            width: 585, height: 485, save: save
        ) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("标题", text: $title).font(.title3).accessibilityIdentifier("english.essay.title")
                HStack {
                    TextField("写作要求（可选）", text: $prompt, axis: .vertical).lineLimit(1...4)
                    if draft.original == nil, let source = session.block {
                        Button("使用当前题目") {
                            prompt = source.text
                            block = source.id
                        }
                    }
                }
                EnglishEditor(text: $text, label: "作文正文")
                    .accessibilityLabel("作文正文").accessibilityIdentifier("english.essay.body")
                HStack {
                    Text("\(words) 词").monospacedDigit()
                    if goal > 0 { ProgressView(value: Double(min(words, goal)), total: Double(goal)) }
                    Spacer()
                    TextField("目标词数", value: $goal, format: .number).frame(width: 90)
                    Text("目标词数").foregroundStyle(.secondary)
                }
                TextField("修改说明（可选）", text: $note, axis: .vertical).lineLimit(1...3)
            }.padding(16)
        }.task(id: text) {
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            let copy = text
            let count = await Task.detached { EnglishRevision.wordCount(in: copy) }.value
            if !Task.isCancelled { words = count }
        }
    }

    private func save() {
        var next = draft.original ?? .init(title: title, sourceBlockID: block)
        next.title = title
        next.prompt = prompt
        next.wordGoal = goal
        next.revisions.append(EnglishRevision(body: text, note: note))
        session.updateLearning(
            "保存作文版本",
            {
                try $0.english.store(next, replacing: draft.original, in: \.essays)
            },
            onSaved: {
                saved(next.id)
                dismiss()
            })
    }
}
