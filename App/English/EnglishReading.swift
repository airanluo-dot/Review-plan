import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct EnglishReading: View {
    let session: Session
    @Bindable var navigation: EnglishNavigation
    @State private var adding = false
    @State private var deleting: EnglishPassage?

    private var passages: [EnglishPassage] { session.learning.english.passages }
    private var current: EnglishPassage? { passages.first { $0.id == navigation.passageID } }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(passages.reversed(), selection: $navigation.passageID) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).fontWeight(.medium).lineLimit(2)
                        Text("\(item.paragraphs.count) 段 · \(item.questions.count) 道题")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4).tag(item.id)
                        .contextMenu {
                            Button("删除文章…", role: .destructive) { deleting = item }
                        }
                }.listStyle(.inset)
                Divider()
                Button("添加文章…", systemImage: "plus") { adding = true }
                    .buttonStyle(.borderless).padding(10).accessibilityIdentifier("english.reading.add")
            }.frame(minWidth: 165, idealWidth: 205, maxWidth: 300)
            Group {
                if let current {
                    EnglishArticle(session: session, navigation: navigation, article: current) {
                        deleting = current
                    }.id(current.id)
                } else {
                    ContentUnavailableView {
                        Label("阅读文章", systemImage: "book")
                    } description: {
                        Text("从课堂资料或当前内容块添加文章，也可粘贴原文。按段标记生词并练习阅读理解。")
                    } actions: {
                        Button("添加文章…") { adding = true }.buttonStyle(.glassProminent)
                    }
                }
            }.frame(minWidth: 355, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: passages.map(\.id), initial: true) { _, ids in
            if current == nil { navigation.passageID = ids.last }
        }
        .sheet(isPresented: $adding) {
            EnglishArticleEditor(session: session) { navigation.passageID = $0 }
        }
        .confirmationDialog(
            "删除这篇文章、段落笔记和阅读理解记录？词库会保留。",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { article in
            Button("删除文章", role: .destructive) {
                session.updateLearning(
                    "删除阅读文章",
                    { records in
                        guard records.english.passages.contains(article) else { throw EnglishRecord.stale }
                        records.english.passages.removeAll { $0.id == article.id }
                    })
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct EnglishArticleEditor: View {
    let session: Session
    let saved: (UUID) -> Void
    private enum Origin: Hashable { case paste, current, document(UUID) }
    @State private var source = Origin.paste
    @State private var pendingSource: Origin?
    @State private var initialTitle = ""
    @State private var initialText = ""
    @State private var title = ""
    @State private var text = ""
    @State private var blockID: UUID?
    @State private var documentID: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        EnglishForm(
            session: session, title: "添加阅读文章", dirty: !text.isEmpty || !title.isEmpty,
            enabled: !text.isEmpty && !title.isEmpty, width: 555, height: 455, save: save
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("来源", selection: Binding(get: { source }, set: propose)) {
                    Text("粘贴原文").tag(Origin.paste)
                    if session.block != nil { Text("当前内容块").tag(Origin.current) }
                    ForEach(session.learning.classroom.documents.filter { !$0.passages.isEmpty }) {
                        Text($0.title).tag(Origin.document($0.id))
                    }
                }
                .confirmationDialog(
                    "切换来源会替换尚未保存的标题和正文。",
                    isPresented: Binding(
                        get: { pendingSource != nil }, set: { if !$0 { pendingSource = nil } }),
                    presenting: pendingSource
                ) { next in
                    Button("替换内容", role: .destructive) { load(next) }
                    Button("继续编辑", role: .cancel) {}
                }
                TextField("文章标题", text: $title).accessibilityIdentifier("english.reading.title")
                EnglishEditor(text: $text, label: "文章内容")
                    .accessibilityIdentifier("english.reading.body")
                Text("每个非空行保存为一段，原文保留在原处。请检查分段，之后可在每一段下写笔记。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
    }

    private func propose(_ value: Origin) {
        guard value != source else { return }
        if initialTitle != title || initialText != text { pendingSource = value } else { load(value) }
    }

    private func load(_ origin: Origin) {
        source = origin
        blockID = nil
        documentID = nil
        switch origin {
        case .paste:
            title = ""
            text = ""
        case .current:
            title = session.module?.title ?? ""
            text = session.block?.text ?? ""
            blockID = session.block?.id
        case .document(let id):
            guard let entry = session.learning.classroom.documents.first(where: { $0.id == id }) else { return }
            title = entry.title
            text = entry.text
            blockID = entry.sourceBlockID
            documentID = entry.id
        }
        initialTitle = title
        initialText = text
    }

    private func save() {
        let article = EnglishPassage(
            title: title, text: text, sourceBlockID: blockID, documentID: documentID)
        session.updateLearning(
            "添加阅读文章",
            { records in
                records.english.passages.append(article)
            },
            onSaved: {
                saved(article.id)
                dismiss()
            })
    }
}

private struct EnglishArticle: View {
    let session: Session
    let navigation: EnglishNavigation
    let article: EnglishPassage
    let delete: () -> Void
    @State private var questions = false
    @State private var editing: EnglishParagraph?
    @State private var marking: EnglishParagraph?
    @State private var composing: EnglishParagraph?
    @State private var generating = false
    @State private var issue: String?
    @State private var byID = [UUID: EnglishWord]()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("阅读方式", selection: $questions) {
                    Text("正文").tag(false)
                    Text("阅读理解").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Menu {
                    Button("出定位题", action: generate).disabled(generating)
                    Button("停止朗读") { navigation.voice.stop() }
                    if let source = article.sourceBlockID {
                        Button("原笔记") { session.openStudySource(source) }
                    }
                    if let doc = article.documentID {
                        Button("原文档") { session.showStudy(.classroom, target: doc) }
                    }
                    Divider()
                    Button("删除文章…", role: .destructive, action: delete)
                } label: {
                    Label("文章操作", systemImage: "ellipsis.circle")
                }.fixedSize()
            }.padding(14)
            Divider()
            if generating { ProgressView("正在定位原文细节…").padding(12) }
            if let issue {
                Text(issue).foregroundStyle(.secondary).padding(.horizontal, 14)
            }
            if questions {
                EnglishComprehension(
                    session: session, passage: article, generate: generate,
                    compose: { composing = article.paragraphs.first },
                    evidence: { id in
                        navigation.paragraphID = id; questions = false
                    })
            } else {
                reading
            }
        }
        .task(id: session.learningRevision) {
            let words = session.learning.english.words
            let lookup = await Task.detached {
                Dictionary(words.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }.value
            if !Task.isCancelled { byID = lookup }
        }
        .sheet(item: $editing) { item in
            EnglishParagraphNote(session: session, article: article, paragraph: item)
        }
        .sheet(item: $marking) { item in
            EnglishExtractionSheet(session: session, initial: .paragraph(article.id, item.id)) { _ in }
        }
        .sheet(item: $composing) { item in
            EnglishQuestionEditor(session: session, article: article, anchor: item) { questions = true }
        }
    }

    private var reading: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Text(article.title).font(.title2.bold()).textSelection(.enabled)
                    ForEach(article.paragraphs.indices, id: \.self) { i in
                        let paragraph = article.paragraphs[i]
                        paragraphView(paragraph, number: i + 1).id(paragraph.id)
                    }
                }.frame(maxWidth: 780, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .onChange(of: navigation.paragraphID, initial: true) { _, id in
                if let id, article.paragraphs.contains(where: { $0.id == id }) {
                    reader.scrollTo(id, anchor: .top)
                    navigation.paragraphID = nil
                }
            }
        }
    }

    private func paragraphView(_ item: EnglishParagraph, number: Int) -> some View {
        let words = item.wordIDs.compactMap { byID[$0] }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("第 \(number) 段").foregroundStyle(.secondary).font(.caption)
                Spacer()
                Button("朗读", systemImage: "speaker.wave.2") { navigation.voice.speak(item.text) }
                    .labelStyle(.iconOnly).disabled(!navigation.voice.available)
                Button("标记生词") { marking = item }
                Button(item.note.isEmpty ? "写笔记" : "编辑笔记") { editing = item }
                Button("出题") { composing = item }
            }
            .buttonStyle(.borderless)
            EnglishMarkedText(text: item.text, words: words)
            if !words.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), alignment: .leading)]) {
                    ForEach(words) { word in
                        Button(word.term) { navigation.openWord(word) }
                            .buttonStyle(.link).help(word.meaning)
                            .contextMenu {
                                Button("从本段取消标记") {
                                    session.updateLearning(
                                        "取消生词标记",
                                        { records in
                                            guard
                                                let i = records.english.passages.firstIndex(where: {
                                                    $0.id == article.id
                                                }),
                                                let j = records.english.passages[i].paragraphs.firstIndex(of: item)
                                            else { throw EnglishRecord.stale }
                                            records.english.passages[i].paragraphs[j].wordIDs.removeAll {
                                                $0 == word.id
                                            }
                                        })
                                }
                            }
                    }
                }
            }
            if !item.note.isEmpty {
                Label(item.note, systemImage: "note.text").foregroundStyle(.secondary).textSelection(.enabled)
            }
            Divider()
        }
    }

    private func generate() {
        guard !generating, let store = session.library, let base = session.snapshot,
            session.operation == nil
        else { return }
        generating = true
        issue = nil
        let original = article
        session.perform("生成阅读定位题") {
            defer { generating = false }
            let job = Task.detached(priority: .userInitiated) { try original.detailQuestions() }
            let generated = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: {
                job.cancel()
            }
            try Task.checkCancellation()
            guard !generated.isEmpty else {
                issue = "没有新的独有细节可出题。可从段落手动出题。"
                return
            }
            var records = base.learning
            guard let index = records.english.passages.firstIndex(of: original) else {
                throw EnglishRecord.stale
            }
            records.english.passages[index].questions += generated
            let next = try await store.saveLearning(records, from: base, title: "生成阅读定位题")
            session.acceptLearning(next)
            questions = true
        }
    }
}

private struct EnglishMarkedText: View {
    let text: String
    let words: [EnglishWord]
    @State private var decorated: AttributedString?

    private var forms: [String] { words.flatMap { [$0.term] + $0.forms } }

    var body: some View {
        Text(decorated ?? AttributedString(text))
            .font(.title3).lineSpacing(6).textSelection(.enabled)
            .task(id: forms) {
                decorated = nil
                let source = text, terms = forms
                guard !terms.isEmpty else { return }
                let ranges = await Task.detached {
                    terms.flatMap { EnglishDrill.ranges(of: $0, in: source) }
                }.value
                guard !Task.isCancelled else { return }
                var value = AttributedString(source)
                for range in ranges {
                    guard let start = AttributedString.Index(range.lowerBound, within: value),
                        let end = AttributedString.Index(range.upperBound, within: value)
                    else { continue }
                    value[start..<end].backgroundColor = Color.accentColor.opacity(0.16)
                    value[start..<end].inlinePresentationIntent = .stronglyEmphasized
                }
                decorated = value
            }
    }
}

private struct EnglishParagraphNote: View {
    let session: Session
    let article: EnglishPassage
    let paragraph: EnglishParagraph
    @State private var note: String
    @Environment(\.dismiss) private var dismiss

    init(session: Session, article: EnglishPassage, paragraph: EnglishParagraph) {
        self.session = session
        self.article = article
        self.paragraph = paragraph
        _note = State(initialValue: paragraph.note)
    }

    var body: some View {
        EnglishForm(session: session, title: "段落笔记", dirty: note != paragraph.note, save: save) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView { Text(paragraph.text).textSelection(.enabled).lineSpacing(4) }.frame(maxHeight: 120)
                EnglishEditor(text: $note, label: "笔记内容")
            }.padding(16)
        }
    }

    private func save() {
        session.updateLearning(
            "保存段落笔记",
            { records in
                guard let i = records.english.passages.firstIndex(where: { $0.id == article.id }),
                    let j = records.english.passages[i].paragraphs.firstIndex(of: paragraph)
                else { throw EnglishRecord.stale }
                records.english.passages[i].paragraphs[j].note = note
            }, onSaved: { dismiss() })
    }
}
