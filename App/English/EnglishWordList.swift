import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct EnglishWordFilter: Equatable, Sendable {
    enum Sort: String, CaseIterable, Sendable { case latest = "最近添加", alphabet = "字母顺序", due = "复习日期" }

    var query = ""
    var course: UUID?
    var lesson: UUID?
    var textbook = ""
    var topic = ""
    var day: Date?
    var stage: EnglishStage?
    var sort = Sort.latest
    var archived = false

    var active: Bool {
        course != nil || lesson != nil || !textbook.isEmpty || !topic.isEmpty || day != nil || stage != nil
            || archived
    }

    func matching(_ words: [EnglishWord], projection: EnglishProjection, catalog: Catalog?) throws -> [EnglishWord]
    {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results = [EnglishWord]()
        let now = Date.now, calendar = Calendar.current
        var courseByLesson = [UUID: UUID]()
        if course != nil {
            for item in catalog?.lessons ?? [] { courseByLesson[item.id] = item.course.id }
        }
        for word in words {
            try Task.checkCancellation()
            guard word.archived == archived else { continue }
            if let day,
                !calendar.isDate(day, inSameDayAs: word.date),
                !word.sources.contains(where: { calendar.isDate(day, inSameDayAs: $0.date) })
            {
                continue
            }
            if let stage, EnglishStage.stage(projection.memory[word.id], now: now) != stage { continue }
            if course != nil || lesson != nil {
                guard
                    word.sources.contains(where: { source in
                        let current = source.lessonID.flatMap { courseByLesson[$0] } ?? source.courseID
                        return (course == nil || course == current) && (lesson == nil || lesson == source.lessonID)
                    })
                else { continue }
            }
            if !textbook.isEmpty, !word.textbook.localizedCaseInsensitiveContains(textbook) { continue }
            if !topic.isEmpty, !word.topics.contains(where: { $0.localizedCaseInsensitiveContains(topic) }) {
                continue
            }
            if !text.isEmpty, !word.term.localizedCaseInsensitiveContains(text),
                !word.searchDetail.localizedCaseInsensitiveContains(text),
                !word.sources.contains(where: { $0.quote.localizedCaseInsensitiveContains(text) })
            {
                continue
            }
            results.append(word)
        }
        results.sort {
            switch sort {
            case .latest:
                if $0.date != $1.date { return $0.date > $1.date }
            case .due:
                let a = projection.memory[$0.id]?.due ?? .distantFuture
                let b = projection.memory[$1.id]?.due ?? .distantFuture
                if a != b { return a < b }
            case .alphabet: break
            }
            return $0.term.localizedCaseInsensitiveCompare($1.term) == .orderedAscending
        }
        return results
    }
}

struct EnglishWordList: View {
    let session: Session
    @Bindable var navigation: EnglishNavigation
    let projection: EnglishProjection

    private struct Lookup: Equatable {
        let filter: EnglishWordFilter
        let generation: UUID
    }

    @State private var words = [EnglishWord]()
    @State private var selected: EnglishWord?
    @State private var creating = false
    @State private var extracting = false
    @State private var showingFilters = false
    @State private var loading = false

    var body: some View {
        let lookup = Lookup(filter: navigation.filter, generation: projection.id)
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("查找词条或语境", text: $navigation.filter.query)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("english.search")
                    Button {
                        showingFilters.toggle()
                    } label: {
                        Image(
                            systemName: navigation.filter.active
                                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .help("按课程、课次、教材、主题、日期或掌握情况筛选")
                    .accessibilityLabel("筛选词条")
                    .popover(isPresented: $showingFilters) {
                        EnglishFilters(filter: $navigation.filter, catalog: session.catalog)
                    }
                }.padding(10)
                List(words, selection: $navigation.wordID) { word in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(word.term).lineLimit(1).font(.body.weight(.medium))
                            Spacer()
                            if let next = projection.memory[word.id]?.due, next <= .now {
                                Image(systemName: "clock").accessibilityLabel("已到复习时间")
                            }
                        }
                        Text(word.meaning.isEmpty ? word.part.label : word.meaning)
                            .lineLimit(1).foregroundStyle(.secondary).font(.caption)
                    }.padding(.vertical, 3)
                        .accessibilityElement(children: .combine)
                        .tag(word.id)
                        .contextMenu {
                            Button("编辑词条…") { selected = word }
                            Button("朗读") { navigation.voice.speak(word.term) }
                                .disabled(!navigation.voice.available)
                            if !word.archived { Button("练习这个词") { navigation.practise([word]) } }
                            Button(word.archived ? "恢复到词库" : "归档词条") { archive(word) }
                        }
                }
                .listStyle(.inset)
                Divider()
                HStack {
                    Button("新建词条", systemImage: "plus") { creating = true }
                        .labelStyle(.iconOnly).help("新建词条").accessibilityIdentifier("english.new")
                    Button("提取词汇…", systemImage: "text.badge.plus") { extracting = true }
                        .accessibilityIdentifier("english.extract")
                    Spacer()
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("\(words.count) 条").monospacedDigit().font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(10).buttonStyle(.borderless)
            }
            .frame(minWidth: 205, idealWidth: 246, maxWidth: 355)
            detail.frame(minWidth: 315, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: lookup) { await load(lookup) }
        .sheet(item: $selected) { word in
            EnglishWordEditor(session: session, original: word) { navigation.openWord($0) }
        }
        .sheet(isPresented: $creating) {
            EnglishWordEditor(session: session, original: nil) { navigation.openWord($0) }
        }
        .sheet(isPresented: $extracting) {
            EnglishExtractionSheet(session: session) { imported in
                if let first = imported.first {
                    navigation.filter = EnglishWordFilter()
                    navigation.wordID = first
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = navigation.wordID, let word = projection.byID[id] {
            EnglishWordDetail(
                session: session, navigation: navigation, word: word, projection: projection,
                edit: { selected = word }, archive: { archive(word) },
                practiseAll: { navigation.practise(words) }
            ).id(id)
        } else if words.isEmpty && !loading {
            if navigation.filter.active || !navigation.filter.query.isEmpty {
                ContentUnavailableView {
                    Label("没有符合条件的词条", systemImage: "magnifyingglass")
                } description: {
                    Text("请尝试其他关键词，或清除筛选条件。")
                } actions: {
                    Button("清除筛选") { navigation.filter = EnglishWordFilter() }
                }
            } else {
                ContentUnavailableView {
                    Label("建立个人词库", systemImage: "character.book.closed")
                } description: {
                    Text("从词汇模块、课堂笔记、转录或已识别文字的文档中提取单词和短语。原文保持不变。")
                } actions: {
                    Button("提取词汇…") { extracting = true }.buttonStyle(.glassProminent)
                    Button("手动添加…") { creating = true }
                    Button("导入图片或文档…") { session.showStudy(.classroom) }
                }
            }
        } else if loading {
            ProgressView("正在筛选…")
        } else {
            ContentUnavailableView("请选择词条", systemImage: "text.book.closed")
        }
    }

    private func load(_ request: Lookup) async {
        loading = true
        if !request.filter.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
        let source = session.learning.english.words
        let catalog = session.catalog, current = projection
        let task = Task.detached(priority: .userInitiated) {
            try request.filter.matching(source, projection: current, catalog: catalog)
        }
        let value = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled else { return }
        loading = false
        switch value {
        case .success(let items):
            words = items
            if !items.contains(where: { $0.id == navigation.wordID }) { navigation.wordID = items.first?.id }
        case .failure(let issue): session.error = issue.localizedDescription
        }
    }

    private func archive(_ word: EnglishWord) {
        var copy = word
        copy.archived.toggle()
        session.updateLearning(
            copy.archived ? "归档词条" : "恢复词条",
            {
                try $0.english.store(copy, replacing: word, in: \.words)
            })
    }
}

private struct EnglishFilters: View {
    @Binding var filter: EnglishWordFilter
    let catalog: Catalog?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("筛选词条").font(.headline)
            Form {
                EnglishPlacement(course: $filter.course, lesson: $filter.lesson, catalog: catalog)
                TextField("教材", text: $filter.textbook)
                TextField("主题", text: $filter.topic)
                Picker("掌握情况", selection: $filter.stage) {
                    Text("全部").tag(EnglishStage?.none)
                    ForEach(EnglishStage.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                Toggle(
                    "限定学习日期",
                    isOn: Binding(
                        get: { filter.day != nil }, set: { filter.day = $0 ? .now : nil }))
                if filter.day != nil {
                    DatePicker(
                        "日期",
                        selection: Binding(
                            get: { filter.day ?? .now }, set: { filter.day = $0 }), displayedComponents: .date)
                }
                Picker("排序", selection: $filter.sort) {
                    ForEach(EnglishWordFilter.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("仅查看已归档词条", isOn: $filter.archived)
            }
            HStack {
                Button("重置") { filter = EnglishWordFilter() }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 320)
    }
}

struct EnglishPlacement: View {
    @Binding var course: UUID?
    @Binding var lesson: UUID?
    let catalog: Catalog?
    var empty = "全部"

    var body: some View {
        if let catalog, !catalog.courses.isEmpty {
            Picker("课程", selection: $course) {
                Text(empty).tag(UUID?.none)
                ForEach(catalog.courses) { Text($0.title).tag(Optional($0.id)) }
            }
            .onChange(of: course) { _, _ in lesson = nil }
            Picker("课次", selection: $lesson) {
                Text(empty).tag(UUID?.none)
                ForEach(catalog.lessons.filter { course == nil || $0.course.id == course }) {
                    Text($0.unit.title + " › " + $0.title).tag(Optional($0.id))
                }
            }
        }
    }
}
