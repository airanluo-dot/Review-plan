import AppKit
import StudyStore
import SwiftUI

struct EnglishTraining: View {
    let session: Session
    let navigation: EnglishNavigation
    let projection: EnglishProjection
    private enum Scope: String, CaseIterable {
        case due = "今日到期", new = "未练习", lapse = "需巩固", all = "全部词条", selected = "词库所选"
    }
    private enum Phase { case setup, practice, summary }
    @State private var phase = Phase.setup
    @State private var scope = Scope.all
    @State private var mode = EnglishPractice.spelling
    @State private var count = 15
    @State private var drills = [EnglishDrill]()
    @State private var position = 0
    @State private var results = [EnglishAttempt]()
    @State private var issue: String?
    @State private var preparing = false
    @State private var request: UUID?
    @State private var quit = false

    var body: some View {
        Group {
            switch phase {
            case .setup: setup
            case .practice:
                if drills.indices.contains(position) {
                    practice(drills[position])
                }
            case .summary: summary
            }
        }
        .onAppear {
            if navigation.practiceSelection != nil {
                scope = .selected
            } else if !projection.due.isEmpty {
                scope = .due
            } else {
                scope = .all
            }
        }
        .onDisappear { navigation.voice.stop() }
        .task(id: request) {
            if let request { await prepare(request) }
        }
        .confirmationDialog("结束本轮练习？已提交的作答会保留。", isPresented: $quit) {
            Button("结束练习") {
                navigation.voice.stop()
                phase = .summary
            }
            Button("继续练习", role: .cancel) {}
        }
    }

    @ViewBuilder private var setup: some View {
        if session.learning.english.words.allSatisfy(\.archived) {
            ContentUnavailableView {
                Label("个人词库还没有可练习的词条", systemImage: "text.book.closed")
            } description: {
                Text("从课堂资料提取词条，或手动添加后开始练习。")
            } actions: {
                Button("打开词库") { navigation.page = .words }
            }
        } else {
            Form {
                Section {
                    Picker("题型", selection: $mode) {
                        ForEach(EnglishPractice.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("english.practiceMode")
                    Picker("范围", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { item in
                            if item != .selected || navigation.practiceSelection != nil {
                                Text(item.rawValue).tag(item)
                            }
                        }
                    }
                    Stepper("最多 \(count) 题", value: $count, in: 1...100)
                } header: {
                    Text("本轮练习")
                } footer: {
                    Text(instruction)
                }
                Section {
                    LabeledContent("今天到期及逾期", value: "\(projection.due.count) 个词条")
                    if let issue {
                        Label(issue, systemImage: "info.circle").foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("到词库筛选…") { navigation.page = .words }
                        Spacer()
                        if preparing {
                            ProgressView().controlSize(.small)
                            Button("取消") {
                                request = nil; preparing = false
                            }
                        } else {
                            Button("开始练习") { request = UUID() }
                                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                                .accessibilityIdentifier("english.practiceStart")
                        }
                    }
                } footer: {
                    Text("每题提交后只保留评分、题型和用时。课程词条的建议日期会计入本机练习，通用复习次数只统计原课程反馈。")
                }
            }.formStyle(.grouped)
                .onChange(of: mode) { _, _ in cancelPreparation() }
                .onChange(of: scope) { _, _ in cancelPreparation() }
                .onChange(of: count) { _, _ in cancelPreparation() }
        }
    }

    private var instruction: String {
        switch mode {
        case .spelling: "根据释义拼写单词或短语。大小写、弯引号和多余空格不影响评分。"
        case .dictation: "自动朗读英文，可重复播放。可在朗读设置中切换声音和语速。"
        case .choice: "从词库中的不同释义中选择。至少需要两种不同释义。"
        case .cloze: "用例句或已存语境中的实际词形填空。缺少可匹配例句的词条会跳过。"
        case .meaning: "先看英文，回忆释义，再揭示答案并自行评分。"
        case .term: "先看释义，回忆英文，再揭示答案并自行评分。"
        }
    }

    private func practice(_ drill: EnglishDrill) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(mode.label + " · \(position + 1) / \(drills.count)").monospacedDigit()
                ProgressView(value: Double(position), total: Double(drills.count))
                    .accessibilityLabel("练习进度").frame(maxWidth: 250)
                Spacer()
                Button("结束练习") { quit = true }
            }.padding(16)
            Divider()
            EnglishQuestion(
                session: session, voice: navigation.voice, item: drill, final: position + 1 == drills.count,
                saved: { results.append($0) },
                advance: {
                    navigation.voice.stop()
                    if position + 1 == drills.count { phase = .summary } else { position += 1 }
                }
            ).id(drill.id)
        }
    }

    private var summary: some View {
        let scored = results.compactMap(\.correct)
        let failures = Set(results.filter { $0.feedback == .again }.map(\.wordID))
        return VStack(alignment: .leading, spacing: 14) {
            Text("本轮练习").font(.title2.bold())
            if scored.isEmpty {
                Text("回忆 \(results.count) 次，需再练 \(failures.count) 个词条")
            } else {
                Text("答对 \(scored.filter { $0 }.count) / \(scored.count) 题，需再练 \(failures.count) 个词条")
            }
            List(results) { attempt in
                HStack {
                    let word = projection.byID[attempt.wordID]
                    Text(word?.term ?? "原词条暂不可用")
                    Spacer()
                    Text(attempt.feedback.feedback)
                    if let date = projection.memory[attempt.wordID]?.due {
                        Text("下次 " + date.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(.secondary)
                    }
                    if let word {
                        Button("词条") { navigation.openWord(word) }.buttonStyle(.link)
                    }
                }.padding(.vertical, 3)
            }.listStyle(.inset)
            HStack {
                if !failures.isEmpty {
                    Button("重练未记住的词") {
                        navigation.practiceSelection = failures
                        scope = .selected
                        phase = .setup
                    }
                }
                Spacer()
                Button("再次练习") { phase = .setup }.keyboardShortcut(.defaultAction)
                Button("查看趋势") { navigation.page = .trends }
            }
        }.padding(20)
    }

    private func cancelPreparation() {
        issue = nil
        request = nil
        preparing = false
    }

    private func prepare(_ current: UUID) async {
        guard mode != .dictation || navigation.voice.available else {
            issue = "此 Mac 没有可用英语声音。请打开朗读设置。"
            return
        }
        let candidates = session.learning.english.words
        let selected = navigation.practiceSelection ?? []
        let scope = scope, mode = mode, count = count, cache = projection
        preparing = true
        issue = nil
        let job = Task.detached(priority: .userInitiated) {
            let words: [EnglishWord]
            switch scope {
            case .all: words = candidates
            case .due: words = cache.due.compactMap { cache.byID[$0] }
            case .selected: words = candidates.filter { selected.contains($0.id) }
            case .new: words = candidates.filter { cache.memory[$0.id] == nil }
            case .lapse:
                words = candidates.filter {
                    EnglishStage.stage(cache.memory[$0.id], now: .now) == .lapsing
                }
            }
            return try EnglishDrill.make(
                mode, words: words, alternatives: candidates, limit: count, shuffle: scope != .due)
        }
        let response = await withTaskCancellationHandler {
            await job.result
        } onCancel: {
            job.cancel()
        }
        guard !Task.isCancelled, request == current else { return }
        preparing = false
        switch response {
        case .success(let items):
            guard !items.isEmpty else {
                issue = "所选范围没有适用词条。请切换范围或题型，或在词库中补全释义和例句。"
                return
            }
            drills = items
            position = 0
            results = []
            phase = .practice
        case .failure(let error): issue = error.localizedDescription
        }
    }
}

private struct EnglishQuestion: View {
    let session: Session
    let voice: EnglishVoice
    let item: EnglishDrill
    let final: Bool
    let saved: (EnglishAttempt) -> Void
    let advance: () -> Void
    @State private var answer = ""
    @State private var revealed = false
    @State private var result: EnglishAttempt?
    @State private var pending: EnglishAttempt?
    @State private var elapsed: TimeInterval = 0
    @State private var resumed: Date?
    @FocusState private var typing: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text(item.prompt).font(item.mode == .cloze ? .title3 : .title)
                    .multilineTextAlignment(.center).textSelection(.enabled).lineSpacing(5)
                if item.mode == .dictation {
                    Button("再听一次", systemImage: "speaker.wave.2") { voice.speak(item.answer) }
                }
                if let result {
                    feedback(result)
                } else if let pending {
                    if session.busy == nil {
                        Button("重试保存本题") { save(pending) }
                        Button("重新作答") {
                            self.pending = nil; resumed = .now
                        }
                    } else {
                        ProgressView("正在保存…")
                    }
                } else {
                    controls
                }
            }
            .padding(28).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .onAppear {
            resumed = .now
            if item.mode == .dictation { voice.speak(item.answer) }
            typing = true
        }
        .onChange(of: phase) { _, next in
            if next == .active, result == nil, pending == nil { resumed = .now } else { pause() }
        }
    }

    @ViewBuilder private var controls: some View {
        if item.mode.selfRated {
            if revealed {
                solution
                HStack {
                    ForEach(VaultReviewEvent.Result.allCases, id: \.self) { grade in
                        Button(grade.feedback) { submit(grade) }
                    }
                }
            } else {
                Button("揭示答案") { revealed = true }.keyboardShortcut(.defaultAction)
            }
        } else if item.mode == .choice {
            ForEach(item.choices, id: \.self) { option in
                Button {
                    answer = option; submit(nil)
                } label: {
                    Text(option).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
        } else {
            TextField("输入答案", text: $answer)
                .textFieldStyle(.roundedBorder).font(.title3).focused($typing)
                .autocorrectionDisabled().accessibilityIdentifier("english.answer")
                .onSubmit {
                    if !EnglishText.key(answer).isEmpty { submit(nil) }
                }
            Button("提交答案") { submit(nil) }
                .disabled(EnglishText.key(answer).isEmpty).accessibilityIdentifier("english.submit")
        }
    }

    @ViewBuilder private var solution: some View {
        VStack(spacing: 10) {
            Text(item.answer).font(.title2.bold()).textSelection(.enabled)
            if !item.word.phonetic.isEmpty { Text(item.word.phonetic).foregroundStyle(.secondary) }
            if !item.word.example.isEmpty {
                Text(item.word.example).textSelection(.enabled).multilineTextAlignment(.center)
            }
            Button("朗读词条", systemImage: "speaker.wave.2") { voice.speak(item.word.term) }
                .disabled(!voice.available)
        }
    }

    private func feedback(_ result: EnglishAttempt) -> some View {
        VStack(spacing: 16) {
            if let correct = result.correct {
                Label(correct ? "回答正确" : "再试一次", systemImage: correct ? "checkmark.circle" : "xmark.circle")
                    .font(.headline).accessibilityIdentifier("english.judgement")
                if !correct { Text("你的答案：" + answer).textSelection(.enabled) }
            } else {
                Text("已记录「\(result.feedback.feedback)」").font(.headline)
            }
            solution
            Button(final ? "查看本轮结果" : "下一题", action: advance).keyboardShortcut(.defaultAction)
        }
    }

    private func pause() {
        if let resumed { elapsed += max(0, Date.now.timeIntervalSince(resumed)) }
        resumed = nil
    }

    private func submit(_ feedback: VaultReviewEvent.Result?) {
        guard pending == nil, result == nil else { return }
        pause()
        do {
            let attempt = try item.score(response: answer, feedback: feedback, elapsed: elapsed)
            pending = attempt
            save(attempt)
        } catch {
            resumed = .now
            session.error = error.localizedDescription
        }
    }

    private func save(_ attempt: EnglishAttempt) {
        session.updateLearning(
            "保存英语练习",
            { records in
                try records.english.record(attempt, for: item.word)
                let source = item.word.sources.first
                records.academics.recordActivity(
                    id: attempt.id, title: "英语" + item.mode.label,
                    startedAt: attempt.date.addingTimeInterval(-attempt.duration), endedAt: attempt.date,
                    blockID: source?.blockID, catalogCourseID: source?.courseID, origin: .english)
            },
            onSaved: {
                pending = nil
                result = attempt
                saved(attempt)
            })
    }
}
