import Foundation
import StudyStore
import SwiftUI

struct EnglishWordDetail: View {
    let session: Session
    let navigation: EnglishNavigation
    let word: EnglishWord
    let projection: EnglishProjection
    let edit: () -> Void
    let archive: () -> Void
    let practiseAll: () -> Void
    @State private var showingReference = false
    @State private var showingHistory = false
    @State private var practiceHistory = [EnglishAttempt]()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                definitions
                family
                let neighbors = projection.network.neighbors(of: word.id)
                if !neighbors.isEmpty {
                    Divider()
                    EnglishConnections(word: word, neighbors: neighbors) { id in
                        if let item = projection.byID[id] { navigation.openWord(item) }
                    }
                }
                if !word.sources.isEmpty {
                    Divider()
                    Text("学习语境").font(.headline)
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(word.sources) { source in context(source) }
                    }
                }
                Divider()
                retention
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(20).frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if !word.archived {
                    Button("练习此词") { navigation.practise([word]) }
                        .accessibilityIdentifier("english.practiceOne")
                }
                Spacer()
                Button("查词与联想", systemImage: "book") { showingReference = true }
                    .labelStyle(.iconOnly).help("查询本机词典与相关词")
                    .popover(isPresented: $showingReference) {
                        EnglishLocalReference(session: session, word: word)
                    }
                Button("编辑…", action: edit).accessibilityIdentifier("english.edit")
                Menu {
                    if !word.archived { Button("练习当前列表", action: practiseAll) }
                    Button("制成私人复习卡") {
                        session.updateLearning(
                            "制作词汇卡",
                            {
                                try $0.addCard(
                                    prompt: word.term, answer: word.meaning + "\n" + word.example,
                                    sourceBlockID: word.sources.first?.blockID, relatedArea: .english,
                                    relatedID: word.id)
                            })
                    }.disabled(word.meaning.isEmpty)
                    Divider()
                    Button(word.archived ? "恢复到词库" : "归档词条", action: archive)
                } label: {
                    Label("词条操作", systemImage: "ellipsis.circle")
                }.menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(word.term).font(.largeTitle.weight(.semibold)).textSelection(.enabled)
                    .accessibilityIdentifier("english.term")
                speak(word.term)
            }
            HStack {
                if !word.phonetic.isEmpty { Text(word.phonetic).textSelection(.enabled) }
                Text(word.part.label)
                if word.archived { Label("已归档", systemImage: "archivebox") }
            }.foregroundStyle(.secondary)
        }
    }

    private var definitions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !word.meaning.isEmpty {
                Text(word.meaning).font(.title3).textSelection(.enabled)
            } else {
                Button("补充释义…", action: edit).buttonStyle(.link)
            }
            if !word.example.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(word.example).lineSpacing(4).textSelection(.enabled)
                    speak(word.example)
                }
            }
            if !word.collocations.isEmpty { field("搭配", word.collocations) }
            if !word.forms.isEmpty { field("词形", word.forms) }
        }
    }

    @ViewBuilder private var family: some View {
        let parts = [word.prefix, word.stem, word.suffix].filter { !$0.isEmpty }
        if !parts.isEmpty || !word.synonyms.isEmpty || !word.antonyms.isEmpty || !word.derivatives.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("构词与关联").font(.headline)
                if !parts.isEmpty {
                    Text(parts.joined(separator: " + ")).font(.title3.monospaced()).textSelection(.enabled)
                    if !word.prefix.isEmpty { field("前缀", [word.prefix]) }
                    if !word.stem.isEmpty { field("词根或词干", [word.stem]) }
                    if !word.suffix.isEmpty { field("后缀", [word.suffix]) }
                }
                if !word.derivatives.isEmpty { field("派生", word.derivatives) }
                if !word.synonyms.isEmpty { field("近义", word.synonyms) }
                if !word.antonyms.isEmpty { field("反义", word.antonyms) }
            }
        }
    }

    private var retention: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("学习情况").font(.headline)
            let state = projection.memory[word.id]
            field("阶段", [EnglishStage.stage(state, now: .now).rawValue])
            if let state {
                field("下次复习", [state.due.formatted(date: .abbreviated, time: .shortened)])
                field("复习间隔", ["\(state.intervalDays) 天"])
                Text("练习与反馈 \(state.attempts) 次，复习时遗忘 \(state.lapses) 次")
                    .foregroundStyle(.secondary)
            }
            if state != nil {
                DisclosureGroup("个人词库练习记录", isExpanded: $showingHistory) {
                    if practiceHistory.isEmpty {
                        Text("暂无个人练习。课程反馈请在复习中心查看。").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(practiceHistory.prefix(30)) { attempt in
                        HStack {
                            Text(attempt.mode.label)
                            Text(attempt.feedback.feedback).foregroundStyle(.secondary)
                            Spacer()
                            Text(attempt.date, format: .dateTime.month().day().hour().minute())
                            Text(attempt.duration.formatted(.number.precision(.fractionLength(1))) + " 秒")
                        }.font(.caption).monospacedDigit().padding(.vertical, 2)
                    }
                    if practiceHistory.count > 30 {
                        Text("显示最近 30 次，共 \(practiceHistory.count) 次。").font(.caption).foregroundStyle(.secondary)
                    }
                }.task(id: showingHistory ? projection.id : nil) {
                    guard showingHistory else { return }
                    let records = session.learning.english.attempts, id = word.id
                    let rows = await Task.detached(priority: .utility) {
                        records.filter { $0.wordID == id }.sorted { $0.date > $1.date }
                    }.value
                    if !Task.isCancelled { practiceHistory = rows }
                }
            }
            field("学习日期", [word.date.formatted(date: .abbreviated, time: .omitted)])
            if !word.topics.isEmpty { field("主题", word.topics) }
            if !word.textbook.isEmpty { field("教材", [word.textbook]) }
        }
    }

    private func field(_ label: String, _ items: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Text(items.joined(separator: " · ")).textSelection(.enabled)
        }
    }

    private func context(_ source: EnglishSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !source.quote.isEmpty && source.quote != word.example {
                Text(source.quote).textSelection(.enabled).lineSpacing(3)
            }
            if let lessonID = source.lessonID,
                let lesson = session.catalog?.lessons.first(where: { $0.id == lessonID })
            {
                Text(lesson.course.title + " › " + lesson.title).foregroundStyle(.secondary)
            } else if let id = source.courseID,
                let course = session.catalog?.courses.first(where: { $0.id == id })
            {
                Text(course.title).foregroundStyle(.secondary)
            }
            HStack {
                Text(source.date, style: .date).font(.caption).foregroundStyle(.secondary)
                if let id = source.blockID {
                    Button("原笔记") { session.openStudySource(id) }
                        .disabled(session.catalog?.roles[id] != "block")
                }
                if let id = source.documentID {
                    Button("课堂资料") { session.showStudy(.classroom, target: source.documentPassageID ?? id) }
                        .disabled(!session.learning.classroom.documents.contains { $0.id == id })
                }
                if let id = source.passageID {
                    Button("阅读文章") { navigation.reveal(source.paragraphID ?? id, in: session.learning.english) }
                        .disabled(!session.learning.english.passages.contains { $0.id == id })
                }
                if let id = source.cueID {
                    Button("精听原句") { navigation.reveal(id, in: session.learning.english) }
                        .disabled(!session.learning.english.tracks.contains { $0.cues.contains { $0.id == id } })
                }
            }.buttonStyle(.link)
        }
    }

    private func speak(_ text: String) -> some View {
        Button("朗读", systemImage: "speaker.wave.2") { navigation.voice.speak(text) }
            .buttonStyle(.borderless).labelStyle(.iconOnly).help("朗读")
            .disabled(!navigation.voice.available)
    }
}

private struct EnglishConnections: View {
    let word: EnglishWord
    let neighbors: [EnglishNeighbor]
    let open: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("词汇网络").font(.headline)
            Text("选择关联词继续浏览").font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(EnglishRelation.allCases, id: \.self) { relation in
                    let links = neighbors.filter { $0.relation == relation }
                    if !links.isEmpty {
                        HStack(alignment: .top, spacing: 12) {
                            Label(relation.rawValue, systemImage: "arrow.triangle.branch")
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)]) {
                                ForEach(links) { link in
                                    Button(link.term) { open(link.id) }
                                        .buttonStyle(.link)
                                        .accessibilityLabel(word.term + " 的" + relation.rawValue + "词 " + link.term)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
