import AppKit
import Combine
import StudyMath
import StudyStore
import SwiftUI

struct MathAnswerView: View {
    let session: Session
    @Bindable var attempt: MathPaperAttempt
    @Environment(\.scenePhase) private var phase
    @State private var index = 0
    @State private var now = Date()
    @State private var confirmSubmit = false
    @State private var discard = false
    @State private var attemptedTimeout = false
    @State private var composing = false
    @State private var inputError: String?
    @State private var selection = NativeEditorSelection()
    @State private var saving = false

    private var paper: MathPaper { attempt.draft }
    private var expired: Bool { paper.deadline.map { $0 <= now } ?? false }
    private var unanswered: Int {
        paper.responses.filter { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            let item = paper.responses[index]
            HStack {
                Text("第 \(index+1) 题 · \(item.problem.topic)").font(.headline)
                Spacer()
                Picker("跳转", selection: Binding(get: { index }, set: move)) {
                    ForEach(paper.responses.indices, id: \.self) { i in
                        Text("第 \(i+1) 题" + (paper.responses[i].text.isEmpty ? " · 未答" : " · 已答")).tag(i)
                    }
                }.fixedSize().disabled(composing || saving)
            }
            ScrollView {
                MathText(item.problem.prompt, size: 18).padding(.vertical, 5)
            }.frame(minHeight: 75, maxHeight: .infinity).id(item.id)
            HStack {
                Text(item.problem.family == nil ? "写出解题过程，交卷后对照解析核分。" : "输入精确数值，可使用分数。有多个实根时请用逗号分隔。")
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                if item.problem.family == nil {
                    FormulaInsertButton(insert: { selection.insert($0) }).disabled(expired || saving || composing)
                }
            }
            NativeEditor(
                text: answer(for: item.id), label: "第 \(index+1) 题作答",
                composing: { value in
                    composing = value
                    session.mathematics.composing = value
                }, insertion: selection
            )
            .frame(minHeight: 68, idealHeight: 108, maxHeight: 160)
            .id(item.id).disabled(expired || saving)
            if let problem = inputError ?? session.error {
                HStack {
                    Text(problem).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("复制本卷作答") { copyAnswers() }
                    Button("放弃未保存作答…", role: .destructive) { discard = true }
                }
            }
            footer
        }
        .padding(18)
        .onAppear {
            index = paper.responses.firstIndex { $0.text.isEmpty } ?? 0
            refreshClock()
        }
        .onDisappear {
            attempt.pause()
            session.mathematics.composing = false
        }
        .onChange(of: phase) { _, state in
            if state == .active { refreshClock() } else { attempt.pause() }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in refreshClock() }
        .confirmationDialog(
            "交卷后不能再修改答案。还剩 \(unanswered) 题未作答。", isPresented: $confirmSubmit, titleVisibility: .visible
        ) {
            Button("确认交卷") { save(submit: true, close: true) }
            Button("继续作答", role: .cancel) {}
        }
        .confirmationDialog("放弃本窗口尚未保存的作答？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃未保存的作答", role: .destructive) { session.mathematics.attempt = nil }
            Button("取消", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(paper.title).font(.title2.weight(.semibold)).lineLimit(1)
            Spacer()
            Text("已答 \(paper.responses.count-unanswered)/\(paper.responses.count)").monospacedDigit()
            if let deadline = paper.deadline {
                let seconds = Int(max(0, ceil(deadline.timeIntervalSince(now))))
                Label(
                    expired ? "已到时" : String(format: "%02d:%02d", seconds / 60, seconds % 60), systemImage: "timer"
                )
                .monospacedDigit().foregroundStyle(seconds <= 60 ? Color.red : Color.primary)
                .accessibilityLabel("剩余 \(seconds / 60) 分 \(seconds % 60) 秒")
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("上一题") { move(index - 1) }.disabled(index == 0)
            Button("下一题") { move(index + 1) }.disabled(index + 1 == paper.responses.count)
            if saving { ProgressView().controlSize(.small) }
            Spacer()
            if !expired {
                Button("保存并返回") { save(submit: false, close: true) }
                    .help("限时试卷离开后仍按原截止时间交卷")
            }
            Button(expired ? "到时交卷" : "交卷…") {
                if expired { save(submit: true, close: true) } else { confirmSubmit = true }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("math.exam.submit")
        }
        .disabled(composing || saving || session.busy != nil)
    }

    private func answer(for id: UUID) -> Binding<String> {
        Binding(
            get: { attempt.draft.responses.first(where: { $0.id == id })?.text ?? "" },
            set: { text in
                do {
                    try attempt.draft.answer(id, text: text)
                    inputError = nil
                } catch { inputError = error.localizedDescription }
            })
    }

    private func refreshClock() {
        now = Date()
        guard !session.mathematics.isFlushing else { return }
        if expired && !attemptedTimeout && !composing && !saving && session.busy == nil {
            attemptedTimeout = true
            confirmSubmit = false
            save(submit: true, close: true)
        } else if !expired && phase == .active && !saving {
            attempt.begin(at: now)
        }
    }

    private func move(_ next: Int) {
        guard paper.responses.indices.contains(next) && !saving && !composing else { return }
        index = next
        if attempt.dirty && !expired { save(submit: false, close: false) }
    }

    private func save(submit: Bool, close: Bool) {
        guard !saving && !composing && !session.mathematics.isFlushing && session.busy == nil else { return }
        let moment = Date()
        attempt.pause(at: moment)
        let original = attempt.saved
        var value = attempt.draft
        if submit {
            do {
                try value.submit(at: moment) { problem, text in
                    guard problem.family != nil else { return nil }
                    let expected = problem.answer.split(separator: ",").compactMap { Int64($0) }
                    return MathGrading.matches(text, integers: expected)
                }
            } catch { inputError = error.localizedDescription; return }
        }
        let saved = value
        if saved == original {
            if close { session.mathematics.attempt = nil } else { attempt.begin() }
            return
        }
        // A mixed paper cannot borrow the only surviving lesson reference.
        // Explicit academic links may resolve a common course on their own.
        let blocks = Set(saved.responses.map(\.problem.sourceBlockID))
        let block = blocks.count == 1 ? (blocks.first ?? nil) : nil
        let topicIDs = Set(saved.responses.map(\.problem.academicTopicID))
        var course = block.flatMap { id in session.catalog?.lessons.first { $0.module(for: id) != nil }?.course.id }
        if !topicIDs.contains(nil) {
            let record = session.learning.academics
            let topics = record.topics.filter { topicIDs.contains($0.id) }
            let courses = Set(topics.map(\.courseID))
            if topics.count == topicIDs.count && courses.count == 1, let courseID = courses.first,
                let linked = record.courses.first(where: { $0.id == courseID })
            {
                course = linked.catalogCourseID
            }
        }
        saving = true
        session.updateLearning(
            submit ? "提交数学试卷" : "保存数学作答",
            { records in
                try records.math.savePaper(saved, replacing: original)
                if submit, let first = saved.periods.first, let end = saved.submitted {
                    records.academics.recordActivity(
                        id: saved.id, title: saved.title, startedAt: first.start, endedAt: end,
                        blockID: block, catalogCourseID: course, origin: .mathematics,
                        intervals: saved.periods.map { AcademicSpan($0.start, $0.end) })
                }
            },
            onSaved: {
                attempt.draft = saved
                attempt.saved = saved
                session.mathematics.selectedPaper = saved.id
                if close { session.mathematics.attempt = nil } else if phase == .active { attempt.begin() }
            })
        // A failed compare-on-save must also re-enable retry, without replacing
        // the typed exam or submitting the same expired paper once per second.
        let task = session.operation
        Task {
            await task?.value
            saving = false
        }
    }

    private func copyAnswers() {
        let text = paper.responses.enumerated().map { i, response in
            "第 \(i+1) 题\n\(response.problem.prompt)\n\n\(response.text)"
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
