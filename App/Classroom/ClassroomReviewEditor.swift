import StudyCore
import StudyStore
import SwiftUI

struct ModelConsent: View {
    let session: Session
    let request: StudyAIRequest
    let truncated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("确认向外部服务发送资料", systemImage: "hand.raised").font(.title2.bold())
            Text(request.endpoint.url.absoluteString).textSelection(.enabled)
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            Text("模型 \(request.configuration.model) · \(request.task.title) · \(request.sources.count) 个原文片段")
                .font(.callout)
            Text("服务提供方可能留存所发内容。下方是本次请求正文，原件与未选中的记录不会上传。取消后仍可使用本机提取。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if truncated {
                Label("本次只能处理部分原文，建议先查看片段。", systemImage: "exclamationmark.triangle")
            }
            ScrollView {
                Text(verbatim: request.preview)
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(.background, in: .rect(cornerRadius: 6))
            .accessibilityIdentifier("studyAI.preview")
            HStack {
                Spacer()
                Button("取消") {
                    session.classroom.sheet = nil
                    session.classroom.clearFeedback()
                }.keyboardShortcut(.cancelAction)
                Button("仅发送这一次") { session.classroom.approve(request, session: session) }
                    .accessibilityIdentifier("studyAI.confirmOnce")
            }
        }
        .padding(20).frame(minWidth: 480, idealWidth: 625, minHeight: 395, idealHeight: 530)
        .interactiveDismissDisabled()
    }
}

struct ClassroomReviewEditor: View {
    let session: Session
    let partial: Bool
    @State private var result: ClassroomResult
    @State private var excluded = Set<UUID>()
    @State private var targets = StudyDestinations()
    @State private var discard = false
    @State private var regenerate = false
    private var selected: [StudySuggestion] { result.suggestions.filter { !excluded.contains($0.id) } }
    private var kinds: Set<StudySuggestion.Kind> { Set(selected.map(\.kind)) }

    init(session: Session, preview: ClassroomPreview) {
        self.session = session
        self.partial = preview.partial
        _result = State(initialValue: preview.result)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(result.task.title).font(.title2.bold())
                Spacer()
                if session.classroom.canRetry {
                    Button("重新生成…", systemImage: "arrow.clockwise") { regenerate = true }
                }
            }
            Text((result.model ?? "本机整理") + " · 勾选并修订要保留的条目。请根据原文核对答案、日期和引用。")
                .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if partial { Label("输入受长度限制，只整理了部分片段。", systemImage: "info.circle") }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach($result.suggestions) { $item in
                        StudySuggestionEditor(item: $item, excluded: $excluded)
                        Divider()
                    }
                }.padding(.trailing, 8).padding(.vertical, 5)
            }
            .accessibilityIdentifier("classroom.suggestions")
            Divider()
            destinations
            if let error = session.error { Text(error).foregroundStyle(.red).textSelection(.enabled).lineLimit(3) }
            HStack {
                Text("已选 \(selected.count) 项，保存后可撤销").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { discard = true }.keyboardShortcut(.cancelAction)
                Button("确认保存") { save() }
                    .disabled(selected.isEmpty).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("classroom.commit")
            }
        }
        .padding(20).frame(minWidth: 520, idealWidth: 690, minHeight: 430, idealHeight: 630)
        .disabled(session.busy != nil).interactiveDismissDisabled()
        .onAppear { session.error = nil }
        .confirmationDialog("放弃当前预览和未保存的修订？", isPresented: $discard) {
            Button("放弃", role: .destructive) {
                session.classroom.clearFeedback()
                session.classroom.sheet = nil
            }
            Button("继续编辑", role: .cancel) {}
        }
        .confirmationDialog("重新生成会替换当前未保存的修订。", isPresented: $regenerate) {
            Button("重新生成") {
                session.classroom.sheet = nil
                session.classroom.retry(session)
            }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder private var destinations: some View {
        if !kinds.isDisjoint(with: [.homework, .concept]) {
            Picker("作业与知识点", selection: $targets.courseID) {
                Text("仅保留在整理记录中").tag(nil as UUID?)
                ForEach(session.learning.academics.courses) { course in
                    let term = session.learning.academics.terms.first(where: { $0.id == course.termID })
                    Text("添加到 " + (term?.title ?? "") + " › " + course.title).tag(Optional(course.id))
                }
            }
        }
        HStack {
            if kinds.contains(.word) { Toggle("加入英语词汇", isOn: $targets.includeWords) }
            if kinds.contains(.card) || (kinds.contains(.exercise) && !targets.exercisesIntoMath) {
                Toggle("加入私人复习卡", isOn: $targets.includeCards)
            }
            if kinds.contains(.exercise) {
                Toggle("练习加入数学题库", isOn: $targets.exercisesIntoMath)
            }
        }.font(.callout)
    }

    private func save() {
        guard let store = session.library, let base = session.snapshot, session.operation == nil else { return }
        var copy = result
        copy.suggestions = selected
        let proposal = copy
        let allowed = targets
        session.perform("保存整理结果") {
            let check = Task.detached(priority: .userInitiated) {
                var value = base.learning
                try value.accept(proposal, into: allowed, catalog: base.catalog)
                return value
            }
            let records = try await withTaskCancellationHandler(
                operation: { try await check.value }, onCancel: { check.cancel() })
            let saved = try await store.saveLearning(records, from: base, title: "采用课堂整理结果")
            session.acceptLearning(saved)
            session.classroom.sheet = nil
            session.classroom.select(.result(proposal.id))
            session.classroom.clearFeedback()
            session.classroom.message = "已保存到私人空间。按 ⌘Z 可撤销本次保存。"
        }
    }
}

private struct StudySuggestionEditor: View {
    @Binding var item: StudySuggestion
    @Binding var excluded: Set<UUID>

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(item.kind.title, isOn: Binding(
                get: { !excluded.contains(item.id) },
                set: { if $0 { excluded.remove(item.id) } else { excluded.insert(item.id) } }
            )).font(.headline)
            if !excluded.contains(item.id) {
                TextField("问题、词条或标题", text: $item.prompt, axis: .vertical).lineLimit(1...5)
                TextField("答案、释义或正文", text: $item.answer, axis: .vertical).lineLimit(1...12)
                TextField("解析或原文例句", text: $item.explanation, axis: .vertical).lineLimit(1...6)
                if item.kind == .homework {
                    HStack {
                        Toggle("指定截止时间", isOn: Binding(
                            get: { item.due != nil }, set: { item.due = $0 ? .now : nil }))
                        if let value = item.due {
                            DatePicker("截止", selection: Binding(
                                get: { item.due ?? value }, set: { item.due = $0 })).labelsHidden()
                        }
                    }
                }
                DisclosureGroup("核对引用（\(item.citations.count)）") {
                    ForEach(item.citations.indices, id: \.self) { index in
                        let source = item.citations[index]
                        Text("[\(index + 1)] \(source.title) \(source.location)").fontWeight(.medium)
                        Text(verbatim: source.excerpt).textSelection(.enabled).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.font(.callout)
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}
