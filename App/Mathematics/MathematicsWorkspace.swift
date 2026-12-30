import StudyCore
import StudyMath
import StudyStore
import SwiftUI

struct MathematicsWorkspace: View {
    let session: Session
    @State private var sheet: Sheet?
    @State private var resetRequested = false

    private enum Sheet: Identifiable {
        case notebook, save, collect(StudyBlock)
        var id: String {
            switch self {
            case .notebook: "math-notebook"
            case .save: "math-save"
            case .collect(let item): item.id.uuidString
            }
        }
    }

    var body: some View {
        @Bindable var model = session.mathematics
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("数学视图", selection: $model.page) {
                    ForEach(MathematicsPage.allCases, id: \.self) { page in
                        Text(page.rawValue).tag(page).accessibilityIdentifier("math.page." + page.rawValue)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityIdentifier("math.pages")
                Spacer(minLength: 4)
                if model.page == .formula || model.page == .graph { tools(model) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            switch model.page {
            case .formula: FormulaLaboratory(session: session, model: model)
            case .graph: FunctionLaboratory(session: session, model: model)
            case .bank: MathBank(session: session, model: model)
            case .mistakes: MathCorrections(session: session, model: model)
            case .practice: MathPracticeCenter(session: session, model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Keep individual control identities; a bare container identifier
        // propagates into native buttons and supersedes their own identifiers.
        .task(id: session.studyTarget) {
            guard let target = session.studyTarget else { return }
            await reveal(target)
        }
        .confirmationDialog("放弃当前未保存的改动？", isPresented: $resetRequested, titleVisibility: .visible) {
            Button("放弃改动并新建", role: .destructive) { reset(model) }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $sheet) { page in
            switch page {
            case .notebook: MathNotebook(session: session)
            case .save: SaveMathSheet(session: session, page: model.page)
            case .collect(let block): MathSourcePicker(session: session, block: block)
            }
        }
    }

    @ViewBuilder private func tools(_ model: MathematicsState) -> some View {
        let graph = model.page == .graph
        let active = graph ? model.savedGraph : model.savedFormula
        let changed = graph ? model.graphChanged : model.formulaChanged
        let block = graph ? model.graphBlock : model.formulaBlock
        Button {
            sheet = .notebook
        } label: {
            Label("打开数学笔记", systemImage: "books.vertical").labelStyle(.iconOnly)
        }
        .help("打开已保存的公式与函数图").accessibilityIdentifier("math.notebook")
        Button {
            sheet = .save
        } label: {
            Label(
                changed ? "保存更改…" : "保存…",
                systemImage: changed ? "square.and.arrow.down.fill" : "square.and.arrow.down"
            )
            .labelStyle(.iconOnly)
        }
        .keyboardShortcut("s")
        .help("保存在当前资料库的私人空间 ⌘S").accessibilityIdentifier("math.save")
        .disabled(model.composing || (!graph && model.formula.isEmpty))
        MathOutputMenu(
            session: session, title: active?.title ?? (graph ? "函数图" : "公式"),
            sourceBlock: block, relatedID: active?.id,
            markdown: {
                if graph { return "$$\(try model.graph.source(includingHidden: false))$$" }
                _ = try MathSyntax.parse(model.formula)
                return "$$\(model.formula)$$"
            }
        )
        .disabled(model.composing || (!graph && model.formula.isEmpty))
        Menu {
            Button(graph ? "新建函数图" : "新建公式") {
                if changed { resetRequested = true } else { reset(model) }
            }.disabled(model.composing)
            if let active {
                Button("恢复到上次保存的版本") {
                    do { try model.reveal(active) } catch { session.error = error.localizedDescription }
                }.disabled(!changed)
            }
            Divider()
            if let source = session.block {
                Button("从当前内容块提取…") { sheet = .collect(source) }
                Button("关联当前内容块") {
                    if graph { model.graphBlock = source.id } else { model.formulaBlock = source.id }
                }
            }
            if let block {
                Button("回到关联原文") { session.openStudySource(block) }
                Button("取消原文关联") {
                    if graph { model.graphBlock = nil } else { model.formulaBlock = nil }
                }
            }
        } label: {
            Label("笔记与原文", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize().help("新建、提取或关联原文")
        .accessibilityIdentifier("math.source")
    }

    private func reset(_ model: MathematicsState) {
        if model.page == .graph { model.resetGraph(.init(curves: [GraphCurve("x")])) } else { model.resetFormula() }
    }

    private func reveal(_ id: UUID) async {
        let math = session.mathematics
        if let attempt = math.attempt, attempt.saved.id != id {
            guard await math.flush(session), !Task.isCancelled else { return }
            math.attempt = nil
        }
        let record = session.learning.math
        if let saved = record.sheets.first(where: { $0.id == id }) {
            guard await math.flush(session), !Task.isCancelled else { return }
            let current = session.learning.math.sheets.first { $0.id == saved.id } ?? saved
            do { try math.reveal(current) } catch { session.error = error.localizedDescription }
        } else if record.problems.contains(where: { $0.id == id }) {
            math.page = .bank
            math.selectedProblem = id
        } else if record.mistakes.contains(where: { $0.id == id }) {
            math.page = .mistakes
            math.selectedMistake = id
        } else if record.papers.contains(where: { $0.id == id }) {
            math.page = .practice
            math.selectedPaper = id
        } else if let catalog = session.catalog, let path = catalog.identities[id],
            let lesson = catalog.lessons.first(where: { path.hasPrefix($0.path + "/") }),
            let block = lesson.module(for: id)?.blocks.first(where: { $0.id == id })
        {
            sheet = .collect(block)
        } else {
            session.notice = "未找到这条数学记录，请刷新后重试。"
        }
        if session.studyTarget == id { session.studyTarget = nil }
    }
}

private struct SaveMathSheet: View {
    let session: Session
    let page: MathematicsPage
    @State private var title: String
    @State private var copy = false
    @Environment(\.dismiss) private var dismiss

    init(session: Session, page: MathematicsPage) {
        self.session = session
        self.page = page
        let model = session.mathematics
        let current = page == .graph ? model.savedGraph : model.savedFormula
        _title = State(initialValue: current?.title ?? (page == .graph ? "函数图" : "数学公式"))
    }

    var body: some View {
        let model = session.mathematics
        let prior = page == .graph ? model.savedGraph : model.savedFormula
        VStack(alignment: .leading, spacing: 12) {
            Text("保存数学笔记").font(.title2.weight(.semibold))
            TextField("标题", text: $title)
            if prior != nil { Toggle("另存一份副本，保留原笔记", isOn: $copy) }
            if let error = session.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            Text(page == .graph ? "保留参数、视口与隐藏曲线。未写完的函数将存为草稿。" : "公式源码保存在当前资料库的私人空间。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    model.save(page, title: title, asCopy: copy, session: session) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 420).disabled(session.busy != nil)
    }
}

private struct MathNotebook: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var pending: MathSheet?
    @State private var issue: String?

    var body: some View {
        let notes = session.learning.math.sheets.reversed().filter {
            query.isEmpty || $0.title.localizedStandardContains(query) || $0.source.localizedStandardContains(query)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("数学笔记").font(.title2.weight(.semibold))
            TextField("查找标题或公式源码", text: $query)
            if notes.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "还没有数学笔记" : "无匹配笔记", systemImage: "books.vertical",
                    description: Text("在公式或函数图中点保存，即可在这里重新打开。"))
            } else {
                List(notes) { item in
                    HStack {
                        Button {
                            Task {
                                guard await session.mathematics.flush(session) else {
                                    issue = session.notice ?? "请先保存正在编辑的数学草稿。"
                                    return
                                }
                                let latest = session.learning.math.sheets.first { $0.id == item.id } ?? item
                                do { try session.mathematics.reveal(latest); dismiss() } catch {
                                    session.error = error.localizedDescription
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(
                                    item.title,
                                    systemImage: (item.unfinishedGraph != nil || item.source.hasPrefix("\\plot{"))
                                        ? "chart.xyaxis.line" : "function"
                                )
                                .font(.headline)
                                Text((item.unfinishedGraph == nil ? "" : "待补全 · ") + item.source).lineLimit(1).font(
                                    .callout.monospaced()
                                ).foregroundStyle(
                                    .secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Text(item.modified, style: .date).foregroundStyle(.secondary)
                        Button(role: .destructive) {
                            pending = item
                        } label: {
                            Image(systemName: "trash")
                        }.buttonStyle(.borderless).help("删除数学笔记")
                    }
                }
            }
            if let message = issue ?? session.error { Text(message).foregroundStyle(.red) }
            HStack {
                Spacer(); Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 550, height: 435)
        .confirmationDialog(
            "删除这份私人笔记？",
            isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
        ) { item in
            Button("删除笔记", role: .destructive) {
                session.updateLearning(
                    "删除数学笔记",
                    { value in
                        guard let i = value.math.sheets.firstIndex(of: item) else { throw MathRecord.stale }
                        value.math.sheets.remove(at: i)
                    }, onSaved: { session.mathematics.resetAfterDeletion(item) })
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct MathSourcePicker: View {
    let session: Session
    let block: StudyBlock
    @Environment(\.dismiss) private var dismiss
    @State private var expressions: [String]?
    @State private var problem: MathProblem?
    @State private var noteSelected = false
    @State private var extractionSource = ""
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("从当前内容块学习").font(.title2.weight(.semibold))
                Spacer()
                if !session.personal.entry(block.id).note.isEmpty {
                    Picker("来源", selection: $noteSelected) {
                        Text("课程原文").tag(false)
                        Text("个人备注").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            if let expressions {
                if expressions.isEmpty {
                    Text("原文没有可直接载入的公式，可把题目加入题库或选中算式复制。").foregroundStyle(.secondary)
                    ScrollView { MathText(extractionSource, size: 15) }
                } else {
                    List(expressions.indices, id: \.self) { index in
                        HStack {
                            let source = expressions[index]
                            MathText("$$\(source)$$", size: 16)
                            Button("打开") { open(source) }
                        }
                    }
                    if expressions.count == 100 {
                        Text("这里显示前 100 个公式。后续公式可从正文复制源码。").foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView("提取公式和函数图…").frame(maxHeight: .infinity)
            }
            if let issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button(noteSelected ? "将备注加入私人题库…" : "将原文加入题库…") {
                    problem = MathProblem(
                        prompt: extractionSource, answer: "", explanation: "", sourceBlockID: block.id)
                }.disabled(expressions == nil || extractionSource.isEmpty)
                Button("关联空白公式") { open("") }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 560, height: 448)
        .task(id: noteSelected) {
            expressions = nil
            let note = noteSelected ? session.personal.entry(block.id).note : nil
            let source = block
            let task = Task.detached(priority: .userInitiated) {
                let text = note ?? source.text
                return (text, MathSyntax.expressions(in: text))
            }
            let result = await withTaskCancellationHandler(
                operation: { await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled else { return }
            extractionSource = result.0
            expressions = result.1
        }
        .sheet(item: $problem) { draft in
            MathProblemEditor(session: session, value: draft, original: nil) { id in
                session.mathematics.selectedProblem = id
                session.mathematics.page = .bank
                dismiss()
            }
        }
    }

    private func open(_ source: String) {
        Task {
            let math = session.mathematics
            guard await math.flush(session) else {
                issue = session.notice ?? "请先保存正在编辑的数学草稿。"
                return
            }
            if let plot = try? FunctionPlot(source: source) {
                math.resetGraph(plot, block: block.id)
            } else {
                math.resetFormula(source, block: block.id)
            }
            dismiss()
        }
    }
}
