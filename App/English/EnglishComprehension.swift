import Foundation
import StudyStore
import SwiftUI

struct EnglishComprehension: View {
    let session: Session
    let passage: EnglishPassage
    let generate: () -> Void
    let compose: () -> Void
    let evidence: (UUID) -> Void
    @State private var selected: UUID?
    @State private var deleting = false

    private var item: EnglishReadingQuestion? {
        passage.questions.first { $0.id == selected } ?? passage.questions.first
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("生成定位题", action: generate)
                    .help("从文章中只出现一次的细节出题，需要至少两段正文")
                    .accessibilityIdentifier("english.reading.generate")
                Button("手动出题…", action: compose)
                Spacer()
                if item != nil {
                    Button("删除题目…", systemImage: "trash", role: .destructive) {
                        deleting = true
                    }.labelStyle(.iconOnly)
                }
            }
            if let item {
                Picker("题目", selection: $selected) {
                    ForEach(passage.questions.indices, id: \.self) { i in
                        let question = passage.questions[i]
                        Text("第 \(i + 1) 题 · 已答 \(question.reviews.count) 次").tag(Optional(question.id))
                    }
                }
                EnglishReadingTest(
                    session: session, passage: passage, question: item,
                    evidence: { evidence(item.paragraphID) }, next: { advance(from: item) }
                ).id(item.id)
            } else {
                ContentUnavailableView(
                    "尚未出题", systemImage: "questionmark.bubble",
                    description: Text("可按文章细节生成定位题，也可以添加选择题或简答题，核对原文和解析。"))
            }
        }
        .padding(15)
        .onChange(of: passage.questions.map(\.id), initial: true) { _, ids in
            if selected == nil || !ids.contains(where: { $0 == selected }) { selected = ids.first }
        }
        .confirmationDialog("删除题目和本题作答记录？", isPresented: $deleting, presenting: item) { question in
            Button("删除题目", role: .destructive) {
                session.updateLearning(
                    "删除阅读题",
                    { records in
                        guard let i = records.english.passages.firstIndex(where: { $0.id == passage.id }),
                            let j = records.english.passages[i].questions.firstIndex(of: question)
                        else { throw EnglishRecord.stale }
                        records.english.passages[i].questions.remove(at: j)
                    })
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func advance(from item: EnglishReadingQuestion) {
        guard let i = passage.questions.firstIndex(where: { $0.id == item.id }), !passage.questions.isEmpty else {
            return
        }
        selected = passage.questions[(i + 1) % passage.questions.count].id
    }
}

private struct EnglishReadingTest: View {
    let session: Session
    let passage: EnglishPassage
    let question: EnglishReadingQuestion
    let evidence: () -> Void
    let next: () -> Void
    @State private var options = [String]()
    @State private var response = ""
    @State private var revealed = false
    @State private var submitted: VaultReviewEvent.Result?
    @State private var started = Date.now

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(question.prompt).font(.title3.weight(.medium)).textSelection(.enabled)
                if revealed {
                    explanation
                } else if question.distractors.isEmpty {
                    TextField("写下你的回答", text: $response, axis: .vertical).lineLimit(3...8)
                    Button("核对参考答案") { revealed = true }
                        .keyboardShortcut(.defaultAction).disabled(response.isEmpty)
                } else {
                    ForEach(options, id: \.self) { value in
                        Button {
                            response = value
                            grade(value == question.answer ? .good : .again)
                        } label: {
                            Text(value).frame(maxWidth: .infinity, alignment: .leading).padding(5)
                        }
                    }
                }
            }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        }.onAppear { reset() }
    }

    @ViewBuilder private var explanation: some View {
        Text("我的回答  " + response).textSelection(.enabled)
        Text("参考答案  " + question.answer).fontWeight(.medium).textSelection(.enabled)
        if !question.explanation.isEmpty { Text(question.explanation).textSelection(.enabled) }
        if let paragraph = passage.paragraphs.first(where: { $0.id == question.paragraphID }),
            question.explanation != paragraph.text
        {
            Text(paragraph.text).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if let submitted {
            Label(
                submitted == .again ? "需巩固" : question.distractors.isEmpty ? submitted.feedback : "回答正确",
                systemImage: submitted == .again ? "arrow.clockwise" : "checkmark.circle")
            HStack {
                Button("定位原文", action: evidence)
                Button("重练本题") { reset() }
                if passage.questions.count > 1 { Button("下一题", action: next) }
            }
        } else {
            Text("请按参考答案和原文自评。").foregroundStyle(.secondary)
            HStack {
                ForEach(VaultReviewEvent.Result.allCases, id: \.self) { value in
                    Button(value.feedback) { grade(value) }
                }
            }
        }
    }

    private func reset() {
        options = (question.distractors + [question.answer]).shuffled()
        response = ""
        submitted = nil
        revealed = false
        started = .now
    }

    private func grade(_ value: VaultReviewEvent.Result) {
        var next = question
        next.record(value)
        session.updateLearning(
            "记录阅读练习",
            { records in
                guard let i = records.english.passages.firstIndex(where: { $0.id == passage.id }),
                    let j = records.english.passages[i].questions.firstIndex(of: question)
                else { throw EnglishRecord.stale }
                records.english.passages[i].questions[j] = next
                if let attempt = next.reviews.last {
                    records.academics.recordActivity(
                        id: attempt.id, title: "英语阅读理解", startedAt: started, endedAt: attempt.date,
                        blockID: passage.sourceBlockID, origin: .english)
                }
            },
            onSaved: {
                submitted = value
                revealed = true
            })
    }
}

struct EnglishQuestionEditor: View {
    let session: Session
    let article: EnglishPassage
    let saved: () -> Void
    @State private var paragraph: UUID
    @State private var prompt = ""
    @State private var answer = ""
    @State private var explanation = ""
    @State private var alternatives = ""
    @Environment(\.dismiss) private var dismiss

    init(session: Session, article: EnglishPassage, anchor: EnglishParagraph, saved: @escaping () -> Void) {
        self.session = session
        self.article = article
        self.saved = saved
        _paragraph = State(initialValue: anchor.id)
    }

    var body: some View {
        EnglishForm(
            session: session, title: "新建阅读理解题", dirty: !prompt.isEmpty || !answer.isEmpty,
            enabled: !prompt.isEmpty && !answer.isEmpty, height: 465, save: save
        ) {
            Form {
                Section("原文依据") {
                    Picker("段落", selection: $paragraph) {
                        ForEach(article.paragraphs.indices, id: \.self) { i in
                            Text("第 \(i + 1) 段").tag(article.paragraphs[i].id)
                        }
                    }
                    Text(article.paragraphs.first(where: { $0.id == paragraph })?.text ?? "")
                        .textSelection(.enabled).lineLimit(6)
                }
                Section {
                    TextField("题干", text: $prompt, axis: .vertical).lineLimit(1...5)
                    TextField("参考答案", text: $answer, axis: .vertical).lineLimit(1...5)
                    TextField("解析", text: $explanation, axis: .vertical).lineLimit(1...6)
                    TextField("其他选项", text: $alternatives, axis: .vertical).lineLimit(2...7)
                } footer: {
                    Text("填写其他选项将出选择题，每行一项，最多七项。留空则为简答题。")
                }
            }.formStyle(.grouped)
        }
    }

    private func save() {
        let choices = alternatives.split(whereSeparator: \.isNewline).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        let item = EnglishReadingQuestion(
            paragraphID: paragraph, prompt: prompt, answer: answer, explanation: explanation,
            distractors: choices)
        session.updateLearning(
            "添加阅读理解题",
            { records in
                guard let index = records.english.passages.firstIndex(of: article) else {
                    throw EnglishRecord.stale
                }
                records.english.passages[index].questions.append(item)
            },
            onSaved: {
                saved()
                dismiss()
            })
    }
}
