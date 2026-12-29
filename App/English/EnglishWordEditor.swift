import Foundation
import StudyCore
import StudyStore
import SwiftUI

private struct EnglishWordForm: Equatable {
    var word: EnglishWord
    var forms: String
    var derivatives: String
    var synonyms: String
    var antonyms: String
    var collocations: String
    var topics: String
    var course: UUID?
    var lesson: UUID?
    var quote = ""

    init(_ word: EnglishWord) {
        self.word = word
        forms = word.forms.joined(separator: ", ")
        derivatives = word.derivatives.joined(separator: ", ")
        synonyms = word.synonyms.joined(separator: ", ")
        antonyms = word.antonyms.joined(separator: ", ")
        collocations = word.collocations.joined(separator: ", ")
        topics = word.topics.joined(separator: ", ")
    }

    func assembled() -> EnglishWord {
        var copy = word
        copy.term = copy.term.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.meaning = copy.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.forms = EnglishText.items(forms)
        copy.derivatives = EnglishText.items(derivatives)
        copy.synonyms = EnglishText.items(synonyms)
        copy.antonyms = EnglishText.items(antonyms)
        copy.collocations = EnglishText.items(collocations)
        copy.topics = EnglishText.items(topics)
        return copy
    }
}

struct EnglishWordEditor: View {
    let session: Session
    let original: EnglishWord?
    let saved: (EnglishWord) -> Void
    private let initial: EnglishWordForm
    @State private var form: EnglishWordForm
    @State private var tab = 0
    @State private var relatedQuery = ""
    @State private var lookupStatus: String?
    @Environment(\.dismiss) private var dismiss

    init(session: Session, original: EnglishWord?, saved: @escaping (EnglishWord) -> Void) {
        self.session = session
        self.original = original
        self.saved = saved
        var value = EnglishWordForm(original ?? .init(term: ""))
        if original == nil {
            value.course = session.lesson?.course.id
            value.lesson = session.lesson?.id
        }
        initial = value
        _form = State(initialValue: value)
    }

    var body: some View {
        EnglishForm(
            session: session, title: original == nil ? "新建词条" : "编辑词条",
            dirty: form != initial, enabled: !form.word.key.isEmpty,
            width: 545, height: 480, save: save
        ) {
            VStack(spacing: 0) {
                Picker("词条信息", selection: $tab) {
                    Text("基本信息").tag(0)
                    Text("构词与关联").tag(1)
                    Text("学习语境").tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().padding(.top, 12)
                Form {
                    switch tab {
                    case 0: basic
                    case 1: relationships
                    default: contexts
                    }
                }.formStyle(.grouped)
            }
        }
    }

    @ViewBuilder private var basic: some View {
        Section {
            TextField("单词或短语", text: $form.word.term).accessibilityIdentifier("english.editor.term")
            HStack {
                Picker("词性", selection: $form.word.part) {
                    ForEach(EnglishPart.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Spacer()
                Button("查本地词表", action: enrich).disabled(form.word.key.isEmpty)
                    .help("为收录的常用词补全空白字段，请核对语境")
            }
            if let lookupStatus { Text(lookupStatus).font(.caption).foregroundStyle(.secondary) }
            TextField("音标", text: $form.word.phonetic)
            TextField("释义", text: $form.word.meaning, axis: .vertical).lineLimit(2...6)
                .accessibilityIdentifier("english.editor.meaning")
            TextField("例句", text: $form.word.example, axis: .vertical).lineLimit(2...6)
            TextField("搭配", text: $form.collocations)
            TextField("其他词形", text: $form.forms)
        } footer: {
            Text("多项用逗号分隔。内置词表仅覆盖部分常用词，请按实际语境订正。")
        }
        Section {
            DatePicker("学习日期", selection: $form.word.date, displayedComponents: .date)
            TextField("教材", text: $form.word.textbook)
            TextField("知识主题", text: $form.topics)
        }
    }

    @ViewBuilder private var relationships: some View {
        Section("构词") {
            TextField("前缀", text: $form.word.prefix)
            TextField("词根或词干", text: $form.word.stem)
            TextField("后缀", text: $form.word.suffix)
        }
        Section("词义关系 · 多项用逗号分隔") {
            TextField("派生词", text: $form.derivatives)
            TextField("同义词或近义词", text: $form.synonyms)
            TextField("反义词", text: $form.antonyms)
        }
        Section("手动关联词库中的其他词条") {
            ForEach(form.word.related, id: \.self) { id in
                HStack {
                    Text(session.learning.english.words.first(where: { $0.id == id })?.term ?? "原词条暂不可用")
                    Spacer()
                    Button("解除关联") { form.word.related.removeAll { $0 == id } }
                }
            }
            TextField("搜索词条", text: $relatedQuery)
            if !relatedQuery.isEmpty {
                ForEach(relationSuggestions) { item in
                    Button("关联「\(item.term)」") {
                        form.word.related.append(item.id)
                        relatedQuery = ""
                    }
                }
            }
        }
    }

    private var relationSuggestions: [EnglishWord] {
        Array(
            session.learning.english.words.lazy.filter {
                !$0.archived && $0.id != form.word.id && !form.word.related.contains($0.id)
                    && $0.term.localizedCaseInsensitiveContains(relatedQuery)
            }.prefix(15))
    }

    @ViewBuilder private var contexts: some View {
        Section("新增来源") {
            EnglishPlacement(course: $form.course, lesson: $form.lesson, catalog: session.catalog, empty: "不指定")
            TextField("原文或场景", text: $form.quote, axis: .vertical).lineLimit(2...8)
        }
        if !form.word.sources.isEmpty {
            Section("已存语境") {
                ForEach(form.word.sources) { source in
                    let fields = sourceBinding(source)
                    VStack(alignment: .leading, spacing: 6) {
                        if let id = source.lessonID,
                            let lesson = session.catalog?.lessons.first(where: { $0.id == id })
                        {
                            Text(lesson.course.title + " › " + lesson.title).font(.caption)
                        }
                        TextField("语境", text: fields.quote, axis: .vertical).lineLimit(1...5)
                        HStack {
                            DatePicker("记录于", selection: fields.date, displayedComponents: .date)
                            Spacer()
                            Button("移除来源", role: .destructive) {
                                if source.blockID == form.word.reviewBlockID { form.word.reviewBlockID = nil }
                                let removing = source.id
                                form.word.sources.removeAll { $0.id == removing }
                            }
                        }
                    }
                }
            }
        }
        if form.word.reviewBlockID != nil {
            Section {
                Button("停止关联课程反馈") { form.word.reviewBlockID = nil }
            } footer: {
                Text("此词沿用原词汇内容块的反馈计算建议时间。停止关联会保留原复习事件和本机练习。")
            }
        }
    }

    private func sourceBinding(_ source: EnglishSource) -> Binding<EnglishSource> {
        Binding(
            get: { form.word.sources.first { $0.id == source.id } ?? source },
            set: { value in
                guard let i = form.word.sources.firstIndex(where: { $0.id == source.id }) else { return }
                form.word.sources[i] = value
            })
    }

    private func enrich() {
        let original = form.assembled()
        let enhanced = EnglishWordForm(EnglishLexicon.enrich(original))
        lookupStatus = enhanced.word == original ? "内置词表没有可补充的字段。保存后也可点书本图标查阅 Mac 词典。" : "已补全部分空白字段，请核对词义和搭配。"
        form.word = enhanced.word
        form.synonyms = enhanced.synonyms
        form.antonyms = enhanced.antonyms
        form.derivatives = enhanced.derivatives
        form.collocations = enhanced.collocations
    }

    private func save() {
        var next = form.assembled()
        if form.course != nil || form.lesson != nil || !form.quote.isEmpty {
            let course = form.lesson.flatMap { id in session.catalog?.lessons.first { $0.id == id }?.course.id }
            next.sources.append(
                .init(
                    courseID: course ?? form.course, lessonID: form.lesson, date: next.date, quote: form.quote))
        }
        session.updateLearning(
            original == nil ? "添加英语词条" : "编辑英语词条",
            {
                try $0.english.store(next, replacing: original, in: \.words)
            },
            onSaved: {
                saved(next)
                dismiss()
            })
    }
}
