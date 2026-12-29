import Foundation
import StudyCore
import StudyStore
import SwiftUI

enum EnglishInput: Hashable, Sendable, Identifiable {
    var id: Self { self }
    case vocabulary
    case block(UUID)
    case lesson(UUID)
    case document(UUID)
    case audio(UUID)
    case paragraph(UUID, UUID)
    case pasted

    func extract(
        catalog: Catalog?, classroom: ClassroomRecord, english: EnglishRecord, text: String,
        includeCommon: Bool
    ) throws -> [EnglishCandidate] {
        let missing = ContentError("英语", "所选来源已变化，请重新选择。")
        var rows = [EnglishCandidate]()
        var byKey = [String: Int]()
        func add(_ candidates: [EnglishCandidate]) {
            for candidate in candidates {
                if let index = byKey[candidate.word.key] {
                    rows[index].frequency += candidate.frequency
                    for form in candidate.word.forms where !rows[index].word.forms.contains(form) {
                        rows[index].word.forms.append(form)
                    }
                    if rows[index].word.sources.count < 8 {
                        rows[index].word.sources.append(contentsOf: candidate.word.sources)
                    }
                } else if rows.count < 5_000 {
                    byKey[candidate.word.key] = rows.count
                    rows.append(candidate)
                }
            }
        }
        func scan(_ value: String, _ source: EnglishSource) throws {
            let items = try EnglishExtractor.extract(from: value, source: source, includeCommon: includeCommon,
                limit: 1_000)
            add(items)
        }
        switch self {
        case .vocabulary:
            guard let catalog else { throw missing }
            return try EnglishExtractor.vocabulary(in: catalog)
        case .block(let id):
            guard let lesson = catalog?.lessons.first(where: { $0.module(for: id) != nil }),
                let module = lesson.module(for: id), let block = module.blocks.first(where: { $0.id == id })
            else { throw missing }
            let source = EnglishSource(courseID: lesson.course.id, lessonID: lesson.id, blockID: id)
            if module.header.kind == "vocabulary", !module.header.isReadOnly,
                let word = EnglishExtractor.vocabularyBlock(block.text, source: source)
            { return [EnglishCandidate(word: word)] }
            try scan(block.text, source)
        case .lesson(let id):
            guard let lesson = catalog?.lessons.first(where: { $0.id == id }) else { throw missing }
            for module in lesson.modules where !module.header.isReadOnly {
                for block in module.blocks {
                    try Task.checkCancellation()
                    let source = EnglishSource(courseID: lesson.course.id, lessonID: lesson.id, blockID: block.id)
                    if module.header.kind == "vocabulary",
                        let word = EnglishExtractor.vocabularyBlock(block.text, source: source)
                    {
                        add([EnglishCandidate(word: word)])
                    } else {
                        try scan(block.text, source)
                    }
                }
            }
        case .document(let id):
            guard let item = classroom.documents.first(where: { $0.id == id }) else { throw missing }
            let source = EnglishSource(
                courseID: item.courseID, lessonID: item.lessonID, blockID: item.sourceBlockID,
                documentID: item.id, date: item.created)
            try scan(item.text, source)
        case .audio(let id):
            guard let item = english.tracks.first(where: { $0.id == id }) else { throw missing }
            for cue in item.cues where !cue.text.isEmpty {
                try scan(cue.text, .init(cueID: cue.id, date: item.date))
            }
        case .paragraph(let id, let paragraphID):
            guard let item = english.passages.first(where: { $0.id == id }),
                let paragraph = item.paragraphs.first(where: { $0.id == paragraphID })
            else { throw missing }
            try scan(paragraph.text, .init(blockID: item.sourceBlockID,
                documentID: item.documentID, passageID: id, paragraphID: paragraphID, date: item.date))
        case .pasted:
            try scan(text, .init())
        }
        return rows.sorted {
            if $0.frequency == $1.frequency { return $0.word.term < $1.word.term }
            return $0.frequency > $1.frequency
        }
    }
}

struct EnglishExtractionSheet: View {
    let session: Session
    let saved: ([UUID]) -> Void
    let initial: EnglishInput
    @State private var source: EnglishInput
    @State private var text = ""
    @State private var includeCommon = false
    @State private var rows = [EnglishCandidate]()
    @State private var selected = Set<UUID>()
    @State private var query = ""
    @State private var onlyPhrases = false
    @State private var working = false
    @State private var issue: String?
    @State private var request: UUID?
    @State private var known = Set<String>()
    @State private var textbook = ""
    @State private var topics = ""
    @Environment(\.dismiss) private var dismiss

    init(session: Session, initial: EnglishInput = .vocabulary, saved: @escaping ([UUID]) -> Void) {
        self.session = session
        self.initial = initial
        self.saved = saved
        _source = State(initialValue: initial)
    }

    private var visible: [Int] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.indices.filter { i in
            (!onlyPhrases || rows[i].isPhrase)
                && (needle.isEmpty || rows[i].word.term.localizedCaseInsensitiveContains(needle))
        }
    }

    var body: some View {
        EnglishForm(
            session: session, title: "提取单词与短语", submit: "加入词库（\(selected.count)）",
            dirty: !selected.isEmpty || !text.isEmpty, enabled: !working && !selected.isEmpty,
            width: 595, height: 475, save: save
        ) {
            VStack(alignment: .leading, spacing: 12) {
                sourcePicker
                if source == .pasted {
                    TextEditor(text: $text).frame(minHeight: 60, idealHeight: 80, maxHeight: 125)
                        .accessibilityLabel("粘贴英文原文")
                        .onChange(of: text) { _, _ in clear() }
                }
                HStack {
                    Toggle("包括常用虚词", isOn: $includeCommon)
                        .disabled(source == .vocabulary)
                        .onChange(of: includeCommon) { _, _ in clear() }
                    Spacer()
                    if working {
                        ProgressView().controlSize(.small)
                        Button("停止提取") { clear() }
                    } else {
                        Button("提取并预览") { request = UUID() }
                            .disabled(source == .pasted && text.isEmpty)
                            .accessibilityIdentifier("english.extract.preview")
                    }
                }
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if rows.isEmpty {
                    Spacer()
                    if !working {
                        Text("先在「课堂资料」中导入图片、讲义或转录。提取和词形分析在 Mac 上完成，词性与释义请结合原句核对。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                } else {
                    resultList
                }
            }.padding(16)
        }
        .onChange(of: source) { _, _ in clear() }
        .task(id: request) {
            guard let current = request else { return }
            await extract(current)
        }
        .onAppear {
            if source != .pasted { request = UUID() }
        }
    }

    @ViewBuilder private var sourcePicker: some View {
        if case .paragraph = source {
            Label("当前阅读段落", systemImage: "text.alignleft")
        } else {
            Picker("来源", selection: $source) {
                Text("所有课程中的词汇模块").tag(EnglishInput.vocabulary)
                if case .block(let id) = initial {
                    Text("当前内容块").tag(EnglishInput.block(id))
                } else if let block = session.block {
                    Text("当前内容块").tag(EnglishInput.block(block.id))
                }
                Text("粘贴英文原文").tag(EnglishInput.pasted)
                if !session.learning.classroom.documents.isEmpty {
                    Section("课堂资料") {
                        ForEach(session.learning.classroom.documents) { item in
                            Text(item.title).tag(EnglishInput.document(item.id))
                        }
                    }
                }
                if !session.learning.english.tracks.isEmpty {
                    Section("精听文本") {
                        ForEach(session.learning.english.tracks) { item in
                            Text(item.title).tag(EnglishInput.audio(item.id))
                        }
                    }
                }
                if let catalog = session.catalog {
                    Section("课次") {
                        ForEach(catalog.lessons) { item in
                            Text(item.course.title + " › " + item.title).tag(EnglishInput.lesson(item.id))
                        }
                    }
                }
            }
        }
    }

    private var resultList: some View {
        let indexes = visible
        return VStack(spacing: 9) {
            HStack {
                TextField("筛选候选词", text: $query).textFieldStyle(.roundedBorder)
                Toggle("只看短语", isOn: $onlyPhrases)
                Button("选中可见项") { selected.formUnion(indexes.map { rows[$0].id }) }
                Button("清空选择") { selected.removeAll() }
            }
            List(indexes, id: \.self) { index in
                let item = rows[index]
                HStack(spacing: 12) {
                    Toggle(item.word.term, isOn: Binding(
                        get: { selected.contains(item.id) },
                        set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                    )).labelsHidden().accessibilityLabel("加入 " + item.word.term)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.word.term).fontWeight(.medium).lineLimit(1)
                            if known.contains(item.word.key) {
                                Text("合并语境").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.word.part.label + " · \(item.frequency) 次").font(.caption)
                                .foregroundStyle(.secondary).fixedSize()
                        }
                        if !item.word.example.isEmpty {
                            Text(item.word.example).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                .help(item.word.example)
                        }
                        if selected.contains(item.id) {
                            TextField("可选释义", text: $rows[index].word.meaning).textFieldStyle(.roundedBorder)
                        }
                    }
                }.padding(.vertical, 3)
            }
            .listStyle(.inset)
            HStack {
                TextField("教材（可选）", text: $textbook)
                TextField("主题，用逗号分隔", text: $topics)
            }
            Text("显示 \(indexes.count) / \(rows.count) 个候选。重复词条保留原释义和练习历史。")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func clear() {
        request = nil
        selected.removeAll()
        rows.removeAll()
        working = false
        issue = nil
    }

    private func extract(_ current: UUID) async {
        let choice = source, text = text, common = includeCommon
        let catalog = session.catalog, learning = session.learning
        working = true
        issue = nil
        let job = Task.detached(priority: .userInitiated) {
            let rows = try choice.extract(catalog: catalog, classroom: learning.classroom,
                english: learning.english, text: text, includeCommon: common)
            return (rows, Set(learning.english.words.map(\.key)))
        }
        let answer = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
        guard !Task.isCancelled, request == current else { return }
        working = false
        selected.removeAll()
        switch answer {
        case .success(let value):
            rows = value.0
            known = value.1
            if rows.isEmpty { issue = "此来源没有可提取的英文内容。请检查原文或改选其他来源。" }
        case .failure(let error): issue = error.localizedDescription
        }
    }

    private func save() {
        let batch = rows.filter { selected.contains($0.id) }.map { item in
            var word = item.word
            word.textbook = textbook
            word.topics = EnglishText.items(topics)
            return word
        }
        var ids = [UUID]()
        session.updateLearning("提取英语词汇", { records in
            ids = try records.english.importWords(batch)
            if case .paragraph(let passageID, let paragraphID) = source {
                guard let i = records.english.passages.firstIndex(where: { $0.id == passageID }),
                    let j = records.english.passages[i].paragraphs.firstIndex(where: { $0.id == paragraphID })
                else { throw EnglishRecord.stale }
                let prior = Set(records.english.passages[i].paragraphs[j].wordIDs)
                records.english.passages[i].paragraphs[j].wordIDs.append(contentsOf: ids.filter { !prior.contains($0) })
            }
        }, onSaved: {
            saved(ids)
            dismiss()
        })
    }
}
