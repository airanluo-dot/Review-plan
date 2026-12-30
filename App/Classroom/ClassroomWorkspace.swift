import AppKit
import StudyCore
import StudyMath
import StudyStore
import SwiftUI
import UniformTypeIdentifiers

struct ClassroomWorkspace: View {
    let session: Session
    @Environment(\.openSettings) private var openSettings
    private var model: ClassroomSession { session.classroom }
    private var data: ClassroomRecord { session.learning.classroom }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            actions
            Divider()
            status
            HSplitView {
                sources.frame(minWidth: 162, idealWidth: 213, maxWidth: 320)
                VStack(spacing: 0) {
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    questionBar
                }.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Keep the native toolbar and document controls independently addressable.
        .onChange(of: session.studyTarget, initial: true) { _, id in model.focus(id, session: session) }
        .onChange(of: session.learningRevision) { _, _ in
            switch model.selection {
            case .document(let id) where !data.documents.contains(where: { $0.id == id }): model.selection = nil
            case .result(let id) where !data.results.contains(where: { $0.id == id }): model.selection = nil
            default: break
            }
            if model.selection == nil { model.focus(nil, session: session) }
        }
        .onChange(of: StudyModelPreferences.shared.active) { _, _ in model.useModel = false }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .documents(let value): ClassroomImportEditor(session: session, draft: value)
            case .review(let preview): ClassroomReviewEditor(session: session, preview: preview)
            case .speech(let document): ClassroomSpeechOptions(session: session, document: document)
            case .consent(let request, let truncated):
                ModelConsent(session: session, request: request, truncated: truncated)
            case .original(let url, let root):
                AttachmentPreview(url: url, root: root, displayName: document?.title)
            }
        }
    }

    private var actions: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            Button("导入课堂资料…", systemImage: "square.and.arrow.down") { chooseFiles() }
                .accessibilityIdentifier("classroom.import")
            Button("新建笔记", systemImage: "square.and.pencil") {
                model.presentDraft(
                    .documents(
                        .init(documents: [
                            .init(
                                title: "课堂笔记", kind: .notes, passages: [.init(text: "")],
                                lessonID: session.lesson?.id, courseID: session.lesson?.course.id)
                        ])))
            }
            .accessibilityIdentifier("classroom.new")
            Spacer()
            if let config = StudyModelPreferences.shared.active {
                Picker("整理方式", selection: $model.useModel) {
                    Text("本机提取").tag(false)
                    Text((try? config.endpoint().isLocal) == true ? "本机模型" : "外部模型").tag(true)
                }.labelsHidden().frame(maxWidth: 135).accessibilityIdentifier("classroom.engine")
            } else {
                Text("本机提取").font(.callout).foregroundStyle(.secondary)
            }
            Button {
                SoftwareUpdater.shared.selectedSettings = 6
                openSettings()
            } label: {
                Label("模型设置", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
            }.help("配置 LM Studio 或 OpenAI 兼容服务")
        }
        .disabled(model.activity != nil)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @ViewBuilder private var status: some View {
        if let activity = model.activity {
            HStack {
                if let value = model.fraction {
                    ProgressView(value: value).frame(width: 110)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(activity)
                Spacer()
                Button("取消") { model.cancel() }.accessibilityIdentifier("classroom.cancel")
            }.padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
        } else if let message = model.failure ?? model.message {
            HStack(spacing: 12) {
                Label(message, systemImage: model.failure == nil ? "info.circle" : "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer()
                if model.failure != nil && model.canRetry { Button("重试") { model.retry(session) } }
                Button("关闭提示", systemImage: "xmark") { model.clearFeedback() }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }.font(.callout).padding(.horizontal, 16).padding(.vertical, 9)
            Divider()
        }
    }

    private var sources: some View {
        @Bindable var model = model
        return VStack(spacing: 6) {
            TextField("查找原文与相关内容", text: $model.search)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 9).padding(.top, 10)
                .accessibilityIdentifier("classroom.search")
            if !model.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ClassroomSearchResults(session: session)
            } else {
                List(selection: $model.selection) {
                    if let block = session.block {
                        Section("当前课程") {
                            Label(session.module?.title ?? "选中内容", systemImage: "book")
                                .lineLimit(1).tag(ClassroomSession.Selection.block(block.id))
                        }
                    }
                    Section("私人资料") {
                        ForEach(data.documents) { doc in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(doc.title).lineLimit(2)
                                Text(doc.kind.title + " · " + doc.created.formatted(date: .numeric, time: .omitted))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 4).tag(ClassroomSession.Selection.document(doc.id))
                        }
                    }
                    if !data.results.isEmpty {
                        Section("整理记录") {
                            ForEach(data.results) { result in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(result.title).lineLimit(2)
                                    Text(result.task.title).font(.caption).foregroundStyle(.secondary)
                                }.padding(.vertical, 4).tag(ClassroomSession.Selection.result(result.id))
                            }
                        }
                    }
                }.listStyle(.inset)
            }
        }
    }

    private var document: ClassroomDocument? {
        guard let id = model.selectedDocumentID else { return nil }
        return data.documents.first(where: { $0.id == id })
    }

    @ViewBuilder private var detail: some View {
        if let document {
            ClassroomDocumentView(session: session, document: document).id(document.id)
        } else if case .block(let id) = model.selection, let block = session.block, block.id == id {
            VStack(spacing: 0) {
                HStack {
                    Text(session.module?.title ?? "当前内容").font(.headline).lineLimit(1)
                    Spacer()
                    Button("回到原文") { session.openStudySource(id) }
                    Menu("整理") {
                        if let scope = model.scope { StudyActions(session: session, scope: scope) }
                        if let lesson = session.lesson {
                            Menu("整理整个课次") { StudyActions(session: session, scope: .lesson(lesson.id)) }
                        }
                    }.fixedSize().disabled(model.activity != nil)
                }.padding(14)
                Divider()
                ScrollView { MathText(block.text, size: session.zoom).padding(20) }
            }
        } else if case .result(let id) = model.selection, let result = data.results.first(where: { $0.id == id }) {
            ClassroomResultView(session: session, result: result)
        } else {
            ContentUnavailableView {
                Label("整理课堂资料", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text("导入转录、讲义、板书或录音，也可以选择正文内容。原件和整理结果保存在当前资料库的私人空间。")
            } actions: {
                Button("导入文件…") { chooseFiles() }.buttonStyle(.borderedProminent)
            }
        }
    }

    private var questionBar: some View {
        @Bindable var model = model
        let scope = model.entireLibrary ? StudySourceScope.library : model.scope ?? .library
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if model.scope != nil {
                    Picker("问答范围", selection: $model.entireLibrary) {
                        Text("当前资料").tag(false)
                        Text("全部课程与课堂资料").tag(true)
                    }.fixedSize().labelsHidden()
                } else {
                    Text("全部课程与课堂资料").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.useModel && StudyModelPreferences.shared.active != nil {
                    Label("按引用核对回答", systemImage: "quote.opening").font(.caption)
                } else {
                    Text("本机检索相关原文").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("根据已有资料提问", text: $model.question, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.roundedBorder).accessibilityIdentifier("classroom.question")
                Button("查找答案") { model.analyze(.question, selected: scope, session: session) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(
                        model.activity != nil
                            || model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("classroom.ask")
            }
        }.padding(13)
    }

    private func chooseFiles() { session.chooseClassroomFiles() }
}

extension Session {
    static func prefersPrivateImport(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, urls.allSatisfy({ !$0.hasDirectoryPath }) else { return false }
        return urls.contains { url in
            let ext = url.pathExtension.lowercased()
            return ["docx", "csv", "tsv", "srt", "vtt", "markdown", "aif", "aiff", "flac", "mp4"].contains(ext)
                || (ext == "json" && url.lastPathComponent.lowercased() != "review.json")
        }
    }

    func startClassroomImport(_ urls: [URL]) {
        guard !classroom.hasUnfinishedWork, operation == nil, panel == nil else {
            error = "请先完成当前操作，再导入其他课堂资料。"
            return
        }
        if library == nil {
            perform("打开我的资料库") {
                try await self.switchTo(.personal)
                self.showStudy(.classroom)
                self.classroom.importFiles(urls, session: self)
            }
        } else {
            showStudy(.classroom)
            classroom.importFiles(urls, session: self)
        }
    }

    func chooseClassroomFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = LearningMedia.documentTypes.union(LearningMedia.audioTypes)
            .sorted().compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "预览导入"
        panel.message = "选择 Plaud 转录、文本、表格、DOCX、PDF、图片或录音。核对后复制到私人空间。"
        if panel.runModal() == .OK { startClassroomImport(panel.urls) }
    }
}

struct StudyActions: View {
    let session: Session
    let scope: StudySourceScope
    var body: some View {
        ForEach(ClassroomTask.allCases.filter { $0 != .question }) { task in
            Button(task.title) { session.classroom.analyze(task, selected: scope, session: session) }
                .accessibilityIdentifier("classroom.generate." + task.rawValue)
        }
    }
}

struct ClassroomSearchResults: View {
    let session: Session
    private var model: ClassroomSession { session.classroom }
    @State private var semantic = true

    private struct Query: Equatable {
        let text: String
        let semantic: Bool
        let generation: UUID?
        let revision: UUID?
    }

    var body: some View {
        let query = Query(
            text: model.search, semantic: semantic, generation: session.snapshot?.generation,
            revision: session.learningRevision)
        VStack(alignment: .leading) {
            HStack {
                Toggle("考虑语义", isOn: $semantic).controlSize(.small)
                Spacer()
                Button("清除") { model.search = "" }.buttonStyle(.link)
            }.padding(.horizontal, 12)
            if model.searching {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.matches.isEmpty {
                Text("没有匹配的原文").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.matches) { row in
                    Button {
                        model.open(row.citation, in: session)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.citation.title).font(.headline).lineLimit(2)
                            if !row.citation.location.isEmpty {
                                Text(row.citation.location).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(row.citation.excerpt).lineLimit(3)
                            if row.usedEmbedding {
                                Label("语义与关键词", systemImage: "text.magnifyingglass").font(.caption)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.inset)
            }
        }.task(id: query) {
            guard let catalog = session.catalog else { return }
            let corpus = StudyCorpus(
                catalog: catalog, classroom: session.learning.classroom, cache: model.retrieval)
            model.searching = true
            do {
                try await Task.sleep(for: .milliseconds(280))
                let work = Task.detached(priority: .userInitiated) {
                    try corpus.search(query.text, limit: 40, semantic: query.semantic)
                }
                let hits = try await withTaskCancellationHandler(
                    operation: { try await work.value }, onCancel: { work.cancel() })
                try Task.checkCancellation()
                model.matches = hits
                model.searching = false
            } catch is CancellationError {} catch {
                model.searching = false
                model.message = error.localizedDescription
            }
        }
    }
}
