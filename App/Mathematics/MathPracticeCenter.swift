import StudyCore
import StudyMath
import StudyStore
import SwiftUI

extension Session {
    func startMathPaper(title: String, problems: [MathProblem], minutes: Int? = nil) {
        guard mathematics.attempt == nil else {
            mathematics.page = .practice
            notice = "请先保存或提交当前试卷，再开始另一份练习。"
            return
        }
        do {
            let paper = try MathPaper(title: title, problems: problems, minutes: minutes)
            updateLearning(
                "开始数学练习",
                { records in
                    try records.math.savePaper(paper, replacing: nil)
                },
                onSaved: {
                    self.mathematics.selectedPaper = paper.id
                    self.mathematics.attempt = MathPaperAttempt(paper)
                    self.mathematics.page = .practice
                })
        } catch { self.error = error.localizedDescription }
    }
}

struct MathPracticeCenter: View {
    let session: Session
    @Bindable var model: MathematicsState
    @State private var setup = false
    @State private var pending: MathPaper?

    var body: some View {
        Group {
            if let attempt = model.attempt {
                MathAnswerView(session: session, attempt: attempt).id(attempt.saved.id)
            } else {
                history
            }
        }
        .sheet(isPresented: $setup) { MathPaperSetup(session: session) }
        .confirmationDialog(
            "删除这份试卷及作答？错题本与学业时长记录仍会保留。",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
        ) { item in
            Button("删除试卷", role: .destructive) {
                session.updateLearning("删除数学试卷") { value in
                    guard let index = value.math.papers.firstIndex(of: item) else { throw MathRecord.stale }
                    value.math.papers.remove(at: index)
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var history: some View {
        let papers = session.learning.math.papers.reversed()
        return HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                Button("组卷与专项训练…") { setup = true }
                    .accessibilityIdentifier("math.exam.setup")
                List(papers, selection: $model.selectedPaper) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline).lineLimit(2)
                        Text(item.start, style: .date).font(.callout).foregroundStyle(.secondary)
                        Text(item.status).font(.callout).foregroundStyle(.secondary)
                    }.tag(item.id).padding(.vertical, 4)
                        .contextMenu {
                            if item.submitted == nil {
                                Button("继续作答") { model.attempt = MathPaperAttempt(item) }
                            }
                            Button("删除试卷", role: .destructive) { pending = item }
                        }
                }
            }.padding(12).frame(minWidth: 185, idealWidth: 214, maxWidth: 315)
            if let paper = papers.first(where: { $0.id == model.selectedPaper }) ?? papers.first {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(paper.title).font(.title2.weight(.semibold))
                            Spacer()
                            Button {
                                session.exportMathematics(title: paper.title, body: paper.printable)
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .help(paper.submitted == nil ? "仅导出题面 PDF" : "导出题目、作答与解析 PDF")
                            Button(role: .destructive) {
                                pending = paper
                            } label: {
                                Image(systemName: "trash")
                            }
                            .help("删除试卷")
                        }
                        Text(paper.status).font(.headline)
                        if let deadline = paper.deadline {
                            Text("截止 \(deadline.formatted(date: .abbreviated, time: .standard))")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if paper.submitted == nil {
                            Text(
                                "已作答 \(paper.responses.filter { !$0.text.isEmpty }.count) / \(paper.responses.count) 题"
                            )
                            Button("继续作答") { model.attempt = MathPaperAttempt(paper) }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Text(
                                "答对 \(paper.correctCount) / \(paper.responses.count) 题 · 作答窗口累计活跃 \(Int(paper.activeTime.rounded())) 秒"
                            )
                            .font(.callout).foregroundStyle(.secondary)
                            if paper.pendingCount > 0 {
                                Text("请对照解析为待核对题目评分。全部核对后才计算总分。")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(Array(paper.responses.enumerated()), id: \.element.id) { i, response in
                                MathPaperReview(session: session, paper: paper, response: response, number: i + 1)
                            }
                        }
                    }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
                }.id(paper.id).frame(minWidth: 306, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("开始专项训练或模拟考试", systemImage: "checklist")
                } description: {
                    Text("从题库与错题中随机选题，或按知识点自动出题。可设置限时，交卷后查看解析。")
                } actions: {
                    Button("组卷…") { setup = true }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

private extension MathPaper {
    var status: String {
        if submitted == nil {
            if let deadline, deadline <= Date() { return "已到时 · 打开后交卷" }
            return minutes == nil ? "练习中" : "考试中"
        }
        if let score { return "得分 " + score.formatted(.number.precision(.fractionLength(0...1))) + " / 100" }
        return "待核对 \(pendingCount) 题"
    }

    var printable: String {
        responses.enumerated().map { index, response in
            let title = "## 第 \(index+1) 题 · \(response.problem.topic)\n" + response.problem.prompt
            guard submitted != nil else { return title }
            let answer = response.text.isEmpty ? "未作答" : response.text
            return title + "\n\n我的作答\n\(answer)\n\n### 参考答案与解析\n\(response.problem.solutionText)"
        }.joined(separator: "\n\n")
    }
}

private struct MathPaperReview: View {
    let session: Session
    let paper: MathPaper
    let response: MathResponse
    let number: Int

    private var mistake: MathMistake? {
        session.learning.math.mistakes.first { $0.paperID == paper.id && $0.problem.id == response.id }
    }

    var body: some View {
        Divider()
        HStack {
            Text("第 \(number) 题 · \(response.problem.topic)").font(.headline)
            Spacer()
            if let correct = response.correct {
                Label(correct ? "答对" : "答错", systemImage: correct ? "checkmark.circle" : "xmark.circle")
                    .foregroundStyle(correct ? Color.green : Color.orange)
            } else {
                Text("待核对").foregroundStyle(.secondary)
            }
        }
        MathText(response.problem.prompt, size: 16)
        Text(response.text.isEmpty ? "未作答" : "我的作答").font(.callout.weight(.medium))
        if !response.text.isEmpty { MathText(response.text, size: 15) }
        Text("参考答案与解析").font(.callout.weight(.medium))
        MathText(response.problem.solutionText, size: 15)
        HStack {
            if response.correct == nil {
                Button("我答对了") { grade(true) }
                Button("答错，加入错题本") { grade(false) }
            } else if let mistake {
                Button("查看错题订正") {
                    session.mathematics.selectedMistake = mistake.id
                    session.mathematics.page = .mistakes
                }
            }
            if let id = response.problem.sourceBlockID {
                Button("原文") { session.openStudySource(id) }.buttonStyle(.link)
            }
        }
    }

    private func grade(_ result: Bool) {
        session.updateLearning("核对数学作答") { value in
            var updated = paper
            try updated.mark(response.id, correct: result)
            try value.math.savePaper(updated, replacing: paper)
        }
    }
}

private struct MathPaperSetup: View {
    enum Source: String, CaseIterable {
        case generated = "按题型生成", bank = "我的题库", mistakes = "未订正错题", mixed = "题库与自动生成"
    }

    let session: Session
    @State private var source = Source.generated
    @State private var family: MathFamily?
    @State private var topic: String?
    @State private var count = 5
    @State private var timed = false
    @State private var minutes = 30
    @State private var title = ""
    @State private var message: String?
    @Environment(\.dismiss) private var dismiss

    private var selection: [MathProblem] {
        let record = session.learning.math
        switch source {
        case .generated: return []
        case .mistakes: return record.mistakes.filter { !$0.resolved && !$0.problem.answer.isEmpty }.map(\.problem)
        default: return record.problems
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("组卷与训练").font(.title2.weight(.semibold))
            Form {
                TextField("名称", text: $title, prompt: Text(timed ? "模拟考试" : "专项练习"))
                Picker("题目来源", selection: $source) {
                    ForEach(Source.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                }.onChange(of: source) { _, next in
                    if next == .bank || next == .mistakes { family = nil }
                    topic = nil; message = nil
                }
                if source == .generated || source == .mixed {
                    Picker("自动题型", selection: $family) {
                        Text("综合随机").tag(MathFamily?.none)
                        ForEach(MathFamily.allCases, id: \.self) { item in Text(item.rawValue).tag(Optional(item)) }
                    }
                }
                if source != .generated {
                    Picker("已存知识点", selection: $topic) {
                        Text("全部").tag(String?.none)
                        ForEach(Set(selection.map(\.topic)).sorted(), id: \.self) { key in
                            Text(key).tag(Optional(key))
                        }
                    }
                }
                Stepper("题量  \(count)", value: $count, in: 1...100)
                Toggle("模拟考试 · 限时作答", isOn: $timed)
                if timed { Stepper("时长  \(minutes) 分钟", value: $minutes, in: 1...360) }
            }
            if let message { Text(message).foregroundStyle(.red).textSelection(.enabled) }
            if source == .mixed {
                Text("先从题库随机抽取，数量不足时再由自动题型补齐。").font(.callout).foregroundStyle(.secondary)
            } else if source == .mistakes {
                Text("仅选择有参考答案、尚未订正的错题。").font(.callout).foregroundStyle(.secondary)
            }
            Text(timed ? "开始后即使离开窗口也会继续倒计时。到时停止作答，再次打开时按截止时间交卷。" : "每题等分。答错或空白题会进入错题本。自建题在交卷后核分。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始") { start() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("math.exam.start")
            }
        }.padding(20).frame(width: 425)
    }

    private func start() {
        do {
            let families: [MathFamily] =
                (source == .generated || source == .mixed)
                ? (family.map { [$0] } ?? MathFamily.allCases) : []
            let bank = selection.filter { topic == nil || $0.topic == topic }
            let chosen = try MathPractice.paper(count: count, bank: bank, families: families)
            let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = (topic ?? family?.rawValue ?? "综合") + (timed ? "模拟考试" : "专项练习")
            dismiss()
            session.startMathPaper(
                title: label.isEmpty ? fallback : label, problems: chosen, minutes: timed ? minutes : nil)
        } catch { message = error.localizedDescription }
    }
}
