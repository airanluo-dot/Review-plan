import StudyMath
import StudyStore
import SwiftUI

private extension MathMistake {
    var completeText: String {
        var parts = ["## \(problem.topic)", problem.completeText, "## 错因 · \(cause.rawValue)"]
        if !attempt.isEmpty { parts.append("原作答\n" + attempt) }
        if !reflection.isEmpty { parts.append(reflection) }
        for (i, step) in steps.enumerated() { parts.append("### 第 \(i+1) 步\n" + step.markdown) }
        return parts.joined(separator: "\n\n")
    }
}

struct MathCorrections: View {
    let session: Session
    @Bindable var model: MathematicsState
    @State private var cause: MathErrorCause?
    @State private var onlyActive = false
    @State private var query = ""
    @State private var editor: Request?
    @State private var generated: MathProblem?
    @State private var pending: MathMistake?

    private struct Request: Identifiable {
        let value: MathMistake
        let original: MathMistake?
        var id: UUID { value.id }
    }

    private var matches: [MathMistake] {
        session.learning.math.mistakes.filter { item in
            (!onlyActive || !item.resolved) && (cause == nil || item.cause == cause)
                && (query.isEmpty || item.problem.topic.localizedStandardContains(query)
                    || item.problem.prompt.localizedStandardContains(query)
                    || item.reflection.localizedStandardContains(query)
                    || item.steps.contains(where: { $0.markdown.localizedStandardContains(query) }))
        }.sorted { $0.modified > $1.modified }
    }

    var body: some View {
        let values = matches
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                Button("新增错题…") { create() }.accessibilityIdentifier("math.mistakes.add")
                TextField("查找错题、知识点与步骤", text: $query)
                Picker("错因", selection: $cause) {
                    Text("全部").tag(MathErrorCause?.none)
                    ForEach(MathErrorCause.allCases, id: \.self) { c in Text(c.rawValue).tag(Optional(c)) }
                }
                Toggle("只看待订正", isOn: $onlyActive)
                List(values, selection: $model.selectedMistake) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(item.problem.topic, systemImage: item.resolved ? "checkmark.circle" : "circle.dashed")
                            .font(.headline).lineLimit(1)
                        Text(item.cause.rawValue).foregroundStyle(.secondary)
                        Text(String(item.problem.prompt.prefix(95))).font(.callout).lineLimit(2)
                    }.tag(item.id).padding(.vertical, 4)
                        .contextMenu {
                            Button("编辑订正…") { edit(item) }
                            Button("移除错题", role: .destructive) { pending = item }
                        }
                }
                Text("共 \(values.count) 道错题").font(.caption).foregroundStyle(.secondary)
            }.padding(12).frame(minWidth: 194, idealWidth: 228, maxWidth: 326)
            if let selected = values.first(where: { $0.id == model.selectedMistake }) ?? values.first {
                detail(selected).id(selected.id)
            } else {
                ContentUnavailableView {
                    Label("暂无符合条件的错题", systemImage: "checkmark.circle")
                } description: {
                    Text("错题可由练习自动汇入，也可手动记录错因、知识点和推导步骤。")
                } actions: {
                    Button("新增错题…") { create() }
                }
            }
        }
        .onChange(of: model.selectedMistake) { _, id in
            if let id, !values.contains(where: { $0.id == id }) { query = ""; onlyActive = false; cause = nil }
        }
        .sheet(item: $editor) { request in
            MathMistakeEditor(session: session, value: request.value, original: request.original) { id in
                onlyActive = false
                query = ""
                cause = nil
                model.selectedMistake = id
            }
        }
        .sheet(item: $generated) { exercise in
            MathProblemEditor(session: session, value: exercise, original: nil) { id in
                model.selectedProblem = id
                model.page = .bank
            }
        }
        .confirmationDialog(
            "从错题本移除这道题与订正步骤？试卷记录会保留。",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
        ) { item in
            Button("移除", role: .destructive) {
                session.updateLearning("移除错题") { value in
                    guard let i = value.math.mistakes.firstIndex(of: item) else { throw MathRecord.stale }
                    value.math.mistakes.remove(at: i)
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func detail(_ item: MathMistake) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(item.problem.topic).font(.title2.weight(.semibold)).lineLimit(2)
                    Spacer()
                    Button("编辑订正…") { edit(item) }
                    MathOutputMenu(
                        session: session, title: item.problem.topic + " · 错题订正",
                        sourceBlock: item.problem.sourceBlockID,
                        relatedID: item.id, markdown: { item.completeText }, question: item.problem.prompt,
                        solution: ([item.problem.solutionText] + item.steps.map(\.markdown)).joined(
                            separator: "\n\n"))
                    Button(role: .destructive) {
                        pending = item
                    } label: {
                        Image(systemName: "trash")
                    }.help("移除错题")
                }
                HStack {
                    Label(
                        item.resolved ? "已订正" : "待订正",
                        systemImage: item.resolved ? "checkmark.circle" : "circle.dashed")
                    Text(item.cause.rawValue)
                    if let id = item.problem.sourceBlockID {
                        Button("原文") { session.openStudySource(id) }.buttonStyle(.link)
                    }
                    if let id = item.paperID, session.learning.math.papers.contains(where: { $0.id == id }) {
                        Button("原试卷") {
                            model.selectedPaper = id; model.page = .practice
                        }.buttonStyle(.link)
                    }
                }.font(.callout).foregroundStyle(.secondary)
                MathTopicReference(session: session, problem: item.problem)
                MathText(item.problem.prompt)
                if !item.attempt.isEmpty {
                    Text("原作答").font(.headline)
                    MathText(item.attempt, size: 15)
                }
                if !item.problem.answer.isEmpty { MathSolutionDisclosure(problem: item.problem) }
                Divider()
                if !item.reflection.isEmpty {
                    Text("反思").font(.headline)
                    MathText(item.reflection, size: 16)
                }
                if !item.steps.isEmpty {
                    Text("我的解题过程").font(.headline)
                    ForEach(Array(item.steps.enumerated()), id: \.element.id) { i, step in
                        HStack(alignment: .top) {
                            Text("\(i+1).").monospacedDigit().foregroundStyle(.secondary)
                            MathText(step.markdown, size: 16)
                        }
                    }
                } else {
                    Button("补充解题步骤…") { edit(item) }.buttonStyle(.link)
                }
                Divider()
                if !item.problem.answer.isEmpty {
                    Button("重做此题") {
                        session.startMathPaper(title: item.problem.topic + " · 订正练习", problems: [item.problem])
                    }
                }
                MathVariantControls(problem: item.problem) { generated = $0 }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 310, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func edit(_ value: MathMistake) { editor = Request(value: value, original: value) }

    private func create() {
        let item = MathProblem(prompt: "", answer: "", explanation: "")
        editor = Request(value: MathMistake(problem: item), original: nil)
    }
}

struct MathMistakeEditor: View {
    let session: Session
    let initial: MathMistake
    let original: MathMistake?
    let saved: (UUID) -> Void
    @State private var value: MathMistake
    @State private var showProblem: Bool
    @State private var removeStep: MathWorkStep?
    @Environment(\.dismiss) private var dismiss

    init(session: Session, value: MathMistake, original: MathMistake?, saved: @escaping (UUID) -> Void) {
        self.session = session
        initial = value
        self.original = original
        self.saved = saved
        _value = State(initialValue: value)
        _showProblem = State(initialValue: value.problem.answer.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(original == nil ? "记录数学错题" : "编辑错题与订正").font(.title2.weight(.semibold))
                Spacer()
                Toggle("已订正", isOn: $value.resolved)
            }
            HStack {
                TextField("知识点", text: $value.problem.topic)
                Picker("错因", selection: $value.cause) {
                    ForEach(MathErrorCause.allCases, id: \.self) { cause in Text(cause.rawValue).tag(cause) }
                }.fixedSize()
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        MathProblemLink(session: session, problem: $value.problem)
                        if value.paperID == nil {
                            DisclosureGroup("题目与参考答案", isExpanded: $showProblem) {
                                MathWritingField(
                                    label: "题目", text: $value.problem.prompt, owner: session.mathematics
                                ).frame(height: 116)
                                MathWritingField(
                                    label: "参考答案，待订正时可留空", text: $value.problem.answer, owner: session.mathematics
                                ).frame(
                                    height: 108)
                                MathWritingField(
                                    label: "分步解析", text: $value.problem.explanation, owner: session.mathematics
                                ).frame(height: 110)
                            }
                        } else {
                            MathText(value.problem.prompt, size: 16)
                            MathSolutionDisclosure(problem: value.problem)
                        }
                        MathWritingField(label: "原作答", text: $value.attempt, owner: session.mathematics).frame(
                            height: 110)
                        MathWritingField(label: "错误原因与改进方法", text: $value.reflection, owner: session.mathematics)
                            .frame(height: 119)
                        Divider()
                        Text("解题步骤").font(.headline)
                        ForEach($value.steps) { $step in
                            let id = step.id
                            let index = value.steps.firstIndex(where: { $0.id == id }) ?? 0
                            VStack(alignment: .leading, spacing: 5) {
                                MathWritingField(
                                    label: "第 \(index+1) 步", text: $step.markdown, owner: session.mathematics
                                ).frame(height: 114)
                                HStack {
                                    Button("上移") { move(id, by: -1) }.disabled(index == 0)
                                    Button("下移") { move(id, by: 1) }.disabled(index + 1 == value.steps.count)
                                    Spacer()
                                    Button("删除这一步", role: .destructive) { removeStep = step }
                                }.controlSize(.small)
                            }.id(id)
                        }
                        Button("新增步骤") {
                            let next = MathWorkStep()
                            value.steps.append(next)
                            Task { @MainActor in
                                await Task.yield()
                                scroll.scrollTo(next.id, anchor: .center)
                            }
                        }.accessibilityIdentifier("math.step.add")
                    }.padding(2).padding(.trailing, 8)
                }
            }
            if let error = session.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text("订正内容仅写入错题本。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(
                        session.mathematics.composing || value.problem.prompt.isEmpty || value.problem.topic.isEmpty
                            || (value.resolved && value.problem.answer.isEmpty))
            }
        }
        .padding(20)
        .frame(minWidth: 490, idealWidth: 570, minHeight: 380, idealHeight: 575)
        .disabled(session.busy != nil)
        .mathDraft(value, initial: initial, state: session.mathematics)
        .confirmationDialog(
            "删除这一步？",
            isPresented: Binding(
                get: { removeStep != nil }, set: { if !$0 { removeStep = nil } }), presenting: removeStep
        ) { target in
            Button("删除", role: .destructive) { value.steps.removeAll { $0.id == target.id } }
            Button("取消", role: .cancel) {}
        }
    }

    private func move(_ id: UUID, by direction: Int) {
        guard let index = value.steps.firstIndex(where: { $0.id == id }),
            value.steps.indices.contains(index + direction)
        else { return }
        value.steps.swapAt(index, index + direction)
    }

    private func save() {
        var candidate = value
        if candidate.problem.prompt != initial.problem.prompt || candidate.problem.answer != initial.problem.answer
        {
            candidate.problem.useManualGrading()
        }
        candidate.modified = Date()
        session.updateLearning(
            "保存数学错题",
            { records in
                try records.math.store(candidate, replacing: original, in: \.mistakes)
            },
            onSaved: {
                dismiss()
                saved(candidate.id)
            })
    }
}
