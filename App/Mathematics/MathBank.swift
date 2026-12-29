import StudyCore
import StudyMath
import StudyStore
import SwiftUI

extension MathProblem {
    var solutionText: String {
        explanation.isEmpty ? answer : "\(answer)\n\n\(explanation)"
    }
    var completeText: String { "\(prompt)\n\n## 参考答案\n\(solutionText)" }
}

struct MathBank: View {
    let session: Session
    @Bindable var model: MathematicsState
    @State private var query = ""
    @State private var topic: MathProblem.Group?
    @State private var edit: Request?
    @State private var correction: MathMistake?
    @State private var pending: MathProblem?

    private struct Request: Identifiable {
        let value: MathProblem
        let original: MathProblem?
        var id: UUID { value.id }
    }

    private var bank: [MathProblem] { session.learning.math.problems }

    private var matches: [MathProblem] {
        bank.reversed().filter { item in
            (topic == nil || item.group == topic)
                && (query.isEmpty || item.prompt.localizedStandardContains(query)
                    || item.topic.localizedStandardContains(query)
                    || item.explanation.localizedStandardContains(query))
        }
    }

    var body: some View {
        let items = matches
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button("新建题目…") { create() }.accessibilityIdentifier("math.bank.add")
                    Spacer(minLength: 2)
                    Menu("生成") {
                        ForEach(MathFamily.allCases, id: \.self) { family in
                            Button(family.rawValue) { draft(MathPractice.generate(family)) }
                        }
                    }.fixedSize()
                }
                TextField("查找题目与解析", text: $query)
                MathTopicFilter(
                    label: "知识点", questions: bank, academics: session.learning.academics, selection: $topic)
                List(items, selection: $model.selectedProblem) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.topic).font(.headline).lineLimit(1)
                        Text(String(item.prompt.prefix(100))).lineLimit(2).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4).tag(item.id)
                    .contextMenu {
                        Button("编辑题目…") { edit = Request(value: item, original: item) }
                        Button("练习此题") { start(item) }
                        Button("记录错题…") { correction = MathMistake(problem: item) }
                        Divider()
                        Button("从题库移除", role: .destructive) { pending = item }
                    }
                }
                Text("共 \(items.count) 题").font(.caption).foregroundStyle(.secondary)
            }.padding(12).frame(minWidth: 192, idealWidth: 220, maxWidth: 326)
            if let selected = items.first(where: { $0.id == model.selectedProblem }) ?? items.first {
                detail(selected).id(selected.id)
            } else if bank.isEmpty {
                ContentUnavailableView {
                    Label("创建数学题库", systemImage: "square.and.pencil")
                } description: {
                    Text("录入一道题，或生成带有完整步骤的同类题。")
                } actions: {
                    Button("新建题目…") { create() }
                    Button("生成二次方程") { draft(MathPractice.generate(.quadratic)) }
                }
            } else {
                ContentUnavailableView.search(text: query.isEmpty ? "所选知识点" : query)
            }
        }
        .onChange(of: model.selectedProblem) { _, id in
            if let id, !items.contains(where: { $0.id == id }) { query = ""; topic = nil }
        }
        .sheet(item: $edit) { request in
            MathProblemEditor(session: session, value: request.value, original: request.original) { id in
                model.selectedProblem = id
                query = ""
                topic = nil
            }
        }
        .sheet(item: $correction) { item in
            MathMistakeEditor(session: session, value: item, original: nil) { id in
                model.selectedMistake = id
                model.page = .mistakes
            }
        }
        .confirmationDialog(
            "从题库移除这道题？历史试卷与错题本仍保留作答时的版本。",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
        ) { item in
            Button("移除", role: .destructive) {
                session.updateLearning("移除数学题目") { value in
                    guard let index = value.math.problems.firstIndex(of: item) else { throw MathRecord.stale }
                    value.math.problems.remove(at: index)
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func detail(_ item: MathProblem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(item.topic).font(.title2.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("编辑…") { edit = Request(value: item, original: item) }
                    MathOutputMenu(
                        session: session, title: item.topic, sourceBlock: item.sourceBlockID,
                        relatedID: item.id, markdown: { item.completeText },
                        question: item.prompt, solution: item.solutionText)
                    Button(role: .destructive) {
                        pending = item
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("从题库移除")
                }
                if let id = item.sourceBlockID {
                    Button("回到关联原文") { session.openStudySource(id) }.buttonStyle(.link)
                }
                MathTopicReference(session: session, problem: item)
                MathText(item.prompt)
                MathSolutionDisclosure(problem: item)
                Divider()
                HStack {
                    Button("练习此题") { start(item) }.buttonStyle(.borderedProminent)
                    Button("记入错题本…") { correction = MathMistake(problem: item) }
                }
                MathVariantControls(problem: item, create: draft)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 308, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func create() {
        let previous = bank.first { $0.group == topic }
        var problem = MathProblem(prompt: "", answer: "", explanation: "", topic: previous?.topic ?? "综合")
        problem.academicTopicID = previous?.academicTopicID
        draft(problem)
    }

    private func draft(_ problem: MathProblem) { edit = Request(value: problem, original: nil) }

    private func start(_ item: MathProblem) {
        session.startMathPaper(title: item.topic + " · 单题练习", problems: [item])
    }
}

struct MathSolutionDisclosure: View {
    let problem: MathProblem
    @State private var visible = false

    var body: some View {
        DisclosureGroup("参考答案与解析", isExpanded: $visible) {
            if visible { MathText(problem.solutionText, size: 16).padding(.top, 8) }
        }
        .font(.headline)
    }
}

struct MathVariantControls: View {
    let problem: MathProblem
    let create: (MathProblem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let family = problem.recipe {
                Button("生成同类题 · \(family.rawValue)…") { generate(family, keepTopic: true) }
                    .accessibilityIdentifier("math.variant")
            } else {
                Menu("选择同类题模板…") {
                    ForEach(MathFamily.allCases, id: \.self) { family in
                        Button(family.rawValue) { generate(family, keepTopic: false) }
                    }
                }.fixedSize()
            }
            Text("自动更换题目参数并生成答案与分步解析。核对后保存到题库。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func generate(_ family: MathFamily, keepTopic: Bool) {
        var exercise = MathPractice.generate(
            family, topic: keepTopic ? problem.topic : nil, sourceBlockID: problem.sourceBlockID)
        for _ in 0..<6 where exercise.prompt == problem.prompt {
            exercise = MathPractice.generate(
                family, topic: keepTopic ? problem.topic : nil, sourceBlockID: problem.sourceBlockID)
        }
        exercise.academicTopicID = problem.academicTopicID
        create(exercise)
    }
}

struct MathProblemEditor: View {
    let session: Session
    let original: MathProblem?
    let initial: MathProblem
    let saved: (UUID) -> Void
    @State private var value: MathProblem
    @State private var generated: MathProblem?
    @Environment(\.dismiss) private var dismiss

    init(session: Session, value: MathProblem, original: MathProblem?, saved: @escaping (UUID) -> Void) {
        self.session = session
        self.initial = value
        self.original = original
        self.saved = saved
        _value = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(original == nil ? "加入数学题库" : "编辑题目").font(.title2.weight(.semibold))
                Spacer()
                if let family = initial.family, original == nil {
                    Button("重新生成") {
                        let linked = value.academicTopicID
                        value = MathPractice.generate(
                            family, topic: value.topic, sourceBlockID: value.sourceBlockID)
                        value.academicTopicID = linked
                        generated = value
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("知识点", text: $value.topic)
                    MathProblemLink(session: session, problem: $value)
                    MathWritingField(label: "题目", text: $value.prompt, owner: session.mathematics).frame(
                        height: 122)
                    MathWritingField(label: "参考答案", text: $value.answer, owner: session.mathematics).frame(
                        height: 105)
                    MathWritingField(label: "分步解析", text: $value.explanation, owner: session.mathematics).frame(
                        height: 146)
                    if value.family == nil {
                        Picker("关联同类题模板", selection: $value.variantFamily) {
                            Text("不指定").tag(MathFamily?.none)
                            ForEach(MathFamily.allCases, id: \.self) { family in
                                Text(family.rawValue).tag(Optional(family))
                            }
                        }
                    }
                }.padding(2).padding(.trailing, 6)
            }
            if let error = session.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text(automatic ? "保留整数答案自动判分" : "交卷后对照解析自行核分")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(
                        session.mathematics.composing || value.answer.isEmpty || value.prompt.isEmpty
                            || value.topic.isEmpty)
            }
        }.padding(20)
            .frame(minWidth: 455, idealWidth: 565, minHeight: 370, idealHeight: 560)
            .disabled(session.busy != nil)
            .mathDraft(value, initial: initial, state: session.mathematics)
    }

    private var automatic: Bool {
        let baseline = generated ?? initial
        return value.family != nil && value.prompt.utf8.elementsEqual(baseline.prompt.utf8)
            && value.answer.utf8.elementsEqual(baseline.answer.utf8)
    }

    private func save() {
        var proposed = value
        if !automatic { proposed.useManualGrading() }
        session.updateLearning(
            "保存数学题目",
            { records in
                try proposed.validate()
                try records.math.store(proposed, replacing: original, in: \.problems)
            },
            onSaved: {
                dismiss()
                saved(proposed.id)
            })
    }
}

struct MathProblemLink: View {
    let session: Session
    @Binding var problem: MathProblem
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                if let id = problem.sourceBlockID {
                    Label("关联原文", systemImage: "link")
                        .help(id.uuidString).lineLimit(1)
                    Button("取消关联") { problem.sourceBlockID = nil }
                }
                if let block = session.block, problem.sourceBlockID != block.id {
                    Button("关联「\(session.module?.title ?? "当前内容")」选中块") { problem.sourceBlockID = block.id }
                }
            }
            HStack {
                if let id = problem.academicTopicID {
                    let topic = session.learning.academics.topics.first { $0.id == id }
                    Label(topic?.title ?? "原课程知识点已移除", systemImage: "graduationcap")
                        .lineLimit(1).help(id.uuidString)
                    Button("解除关联") { problem.academicTopicID = nil }
                }
                Button(problem.academicTopicID == nil ? "关联课程知识点…" : "更换知识点…") { choosing = true }
                    .accessibilityIdentifier("math.link.topic")
                    .popover(isPresented: $choosing) {
                        MathTopicPicker(session: session, problem: $problem)
                    }
            }
        }.font(.callout).buttonStyle(.link)
    }
}
