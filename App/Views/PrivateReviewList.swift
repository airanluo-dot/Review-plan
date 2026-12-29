import StudyMath
import StudyStore
import SwiftUI

struct PrivateReviewList: View {
    let session: Session
    @State private var selection: UUID?
    private struct CardDraft: Identifiable {
        var id: UUID { value.id }
        let original: StudyCard?
        let value: StudyCard
    }
    @State private var editor: CardDraft?
    @State private var confirmDelete = false
    @State private var revealed = false
    @State private var onlyDue = true
    @State private var query = ""
    @State private var cards = [StudyCard]()
    @State private var memory = [UUID: ReviewMemory]()
    @State private var failure: String?

    private var current: StudyCard? { cards.first { $0.id == selection } }
    private struct Request: Equatable {
        let revision: UUID?
        let onlyDue: Bool
        let query: String
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索私人卡片", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Toggle("仅到期", isOn: $onlyDue)
                Spacer()
                Button("新建卡片", systemImage: "plus") {
                    editor = .init(original: nil, value: .init(prompt: "", answer: ""))
                }.accessibilityIdentifier("studyCard.new")
            }.padding(.horizontal, 16).padding(.vertical, 8)
            if let issue = session.snapshot?.learningIssue ?? failure ?? session.error {
                Text(issue).foregroundStyle(.red).textSelection(.enabled).padding(.horizontal, 16)
            }
            Divider()
            if cards.isEmpty {
                ContentUnavailableView {
                    Label(onlyDue ? "没有待复习的私人卡片" : "没有匹配的卡片", systemImage: "rectangle.stack")
                } description: {
                    Text("可手动添加，也可以从数学题、词汇或课堂整理结果创建。卡片随完整私人备份保存。")
                } actions: {
                    if onlyDue { Button("显示全部") { onlyDue = false } }
                }
            } else {
                HSplitView {
                    List(cards, selection: $selection) { card in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.prompt).lineLimit(2)
                            if card.suspended {
                                Label("已暂停", systemImage: "pause").font(.caption)
                            } else if let schedule = memory[card.id] {
                                Text(schedule.due, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("新卡片").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4).tag(card.id)
                    }
                    .listStyle(.inset).frame(minWidth: 145, idealWidth: 182, maxWidth: 300)
                    if let current {
                        review(current).id(current.id)
                    } else {
                        ContentUnavailableView("选择一张复习卡", systemImage: "rectangle.stack")
                    }
                }
            }
        }
        .onAppear {
            if let id = session.privateCardTarget {
                onlyDue = false
                selection = id
                session.privateCardTarget = nil
            }
        }
        .onChange(of: selection) { _, _ in revealed = false }
        .task(id: Request(revision: session.learningRevision, onlyDue: onlyDue, query: query)) {
            await refresh()
        }
        .sheet(item: $editor) { card in
            StudyCardEditor(
                session: session, original: card.original, value: card.value
            ) {
                editor = nil
                onlyDue = false
                query = ""
                selection = card.id
            }
        }
        .confirmationDialog("删除这张私人卡片及其反馈记录？", isPresented: $confirmDelete, presenting: current) { card in
            Button("删除卡片", role: .destructive) {
                session.updateLearning("删除私人卡片") { value in
                    guard let i = value.cards.firstIndex(of: card) else { throw SyncIssue.stalePreview }
                    value.cards.remove(at: i)
                }
            }
        }
    }

    private func review(_ card: StudyCard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let stats = memory[card.id] {
                    Text("已复习 \(stats.attempts) 次 · 间隔 \(stats.intervalDays) 天")
                        .foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Menu("卡片操作", systemImage: "ellipsis.circle") {
                    Button("编辑卡片…") { editor = .init(original: card, value: card) }
                    Button(card.suspended ? "恢复复习" : "暂停复习") {
                        session.updateLearning(card.suspended ? "恢复卡片" : "暂停卡片") { value in
                            guard let i = value.cards.firstIndex(of: card) else { throw SyncIssue.stalePreview }
                            value.cards[i].suspended.toggle()
                        }
                    }
                    if let id = card.sourceBlockID {
                        Button("回到原文") { session.openStudySource(id) }
                            .disabled(session.catalog?.roles[id] != "block")
                    }
                    if let area = card.relatedArea, let id = card.relatedID {
                        Button("打开关联内容") {
                            session.panel = nil
                            session.showStudy(area, target: id)
                        }
                    }
                    Divider()
                    Button("删除卡片…", role: .destructive) { confirmDelete = true }
                }.menuStyle(.borderlessButton).fixedSize()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    MathText(card.prompt, size: session.zoom)
                    if revealed {
                        Divider()
                        MathText(card.answer, size: session.zoom)
                        if !card.reviews.isEmpty {
                            DisclosureGroup("反馈历史") {
                                ForEach(card.reviews.reversed()) { event in
                                    LabeledContent(event.result.feedback) {
                                        Text(event.date, style: .date)
                                        Text(event.date, style: .time)
                                    }
                                }
                            }.font(.callout)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !revealed {
                Button("显示答案") { revealed = true }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("studyCard.reveal")
            } else if !card.suspended {
                ViewThatFits(in: .horizontal) {
                    HStack { feedback(card) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))]) { feedback(card) }
                }
            }
        }
        .padding(16).frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func feedback(_ card: StudyCard) -> some View {
        ForEach(VaultReviewEvent.Result.allCases, id: \.rawValue) { result in
            Button(result.feedback) {
                session.updateLearning(
                    "记录私人卡片反馈",
                    { value in
                        guard let i = value.cards.firstIndex(of: card) else { throw SyncIssue.stalePreview }
                        try value.cards[i].review(result)
                    },
                    onSaved: {
                        revealed = false
                        if let index = cards.firstIndex(of: card), cards.indices.contains(index + 1) {
                            selection = cards[index + 1].id
                        }
                    })
            }.accessibilityIdentifier("studyCard.grade." + result.rawValue)
        }
    }

    private func refresh() async {
        let record = session.learning
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let due = onlyDue
        let end = Calendar.current.dateInterval(of: .day, for: .now)?.end ?? Date()
        let work = Task.detached(priority: .userInitiated) {
            let memory = try record.cardMemory()
            func next(_ card: StudyCard) -> Date { memory[card.id]?.due ?? card.created }
            let cards = record.cards.filter { card in
                (!due || (!card.suspended && next(card) < end))
                    && (filter.isEmpty || card.prompt.localizedStandardContains(filter)
                        || card.answer.localizedStandardContains(filter))
            }.sorted { next($0) < next($1) }
            return (memory, cards)
        }
        do {
            let result = try await withTaskCancellationHandler(
                operation: { try await work.value }, onCancel: { work.cancel() })
            try Task.checkCancellation()
            memory = result.0
            cards = result.1
            if !cards.contains(where: { $0.id == selection }) { selection = cards.first?.id }
            failure = nil
        } catch is CancellationError {} catch { failure = error.localizedDescription }
    }
}

private struct StudyCardEditor: View {
    let session: Session
    let original: StudyCard?
    @State var value: StudyCard
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = NativeEditorSelection()
    @State private var answer = NativeEditorSelection()
    @State private var input = StudyFormFocus()
    @State private var linkBlock = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("问题").font(.headline)
                Spacer()
                FormulaInsertButton(insert: { prompt.insert($0) })
            }
            NativeEditor(text: $value.prompt, label: "问题", composing: { input.composing = $0 }, insertion: prompt)
                .frame(minHeight: 80)
            HStack {
                Text("答案与解析").font(.headline)
                Spacer()
                FormulaInsertButton(insert: { answer.insert($0) })
            }
            NativeEditor(
                text: $value.answer, label: "答案与解析", composing: { input.composing = $0 }, insertion: answer,
                focusesInitially: false
            )
            .frame(minHeight: 100)
            if original == nil, let block = session.block {
                Toggle("关联当前内容「" + String(block.summary.prefix(42)) + "」", isOn: $linkBlock)
                    .font(.callout)
            }
            if let message = session.error { Text(message).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text("保存在当前资料库的私人空间").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard input.finishEditing() else { return }
                    session.updateLearning(
                        "保存私人卡片",
                        { records in
                            if let original {
                                guard let i = records.cards.firstIndex(of: original) else {
                                    throw SyncIssue.stalePreview
                                }
                                records.cards[i] = value
                            } else {
                                records.cards.append(
                                    .init(
                                        id: value.id, prompt: value.prompt, answer: value.answer,
                                        created: value.created,
                                        sourceBlockID: linkBlock ? session.block?.id : nil))
                            }
                        }, onSaved: saved)
                }.keyboardShortcut(.defaultAction)
                    .disabled(input.composing || value.prompt.isEmpty || value.answer.isEmpty)
            }
        }.frame(minWidth: 415, idealWidth: 500, minHeight: 315, idealHeight: 390)
            .protectStudyForm(input, in: session, dirty: original != value)
            .padding(20).disabled(session.busy != nil).interactiveDismissDisabled()
    }
}
