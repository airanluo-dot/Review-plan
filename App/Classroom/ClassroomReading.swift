import AppKit
import StudyCore
import StudyMath
import StudyStore
import SwiftUI

struct ClassroomDocumentView: View {
    let session: Session
    let document: ClassroomDocument
    @State private var deleting = false
    @State private var recommendations = false
    private var model: ClassroomSession { session.classroom }
    private var media: LearningMedia? {
        session.learning.media.first(where: { $0.id == document.mediaID })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(document.title).font(.headline).lineLimit(1).help(document.title)
                    Text(
                        [document.kind.title, document.created.formatted(date: .abbreviated, time: .omitted)]
                            .joined(separator: " · ")
                    ).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if document.kind == .audio {
                    Button("转录…") { model.sheet = .speech(document) }
                }
                Menu("整理") {
                    StudyActions(session: session, scope: .document(document.id))
                }.fixedSize().disabled(document.passages.isEmpty)
                    .accessibilityIdentifier("classroom.actions")
                options
            }
            .disabled(model.activity != nil)
            .padding(.horizontal, 14).padding(.vertical, 12)
            Divider()
            if document.passages.isEmpty {
                ContentUnavailableView {
                    Label("录音已保存在私人空间", systemImage: "waveform")
                } description: {
                    Text("可使用这台 Mac 的语音识别生成转录，或放到英语工作区精听、跟读。")
                } actions: {
                    Button("本机转录…") { model.sheet = .speech(document) }
                    Button("英语精听") { session.listenInEnglish(document) }
                }.disabled(model.activity != nil)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if !document.tags.isEmpty {
                                Text(document.tags.joined(separator: " · "))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(document.passages) { passage in
                                passageView(passage)
                            }
                            Divider()
                            DisclosureGroup("相关资料", isExpanded: $recommendations) {
                                if recommendations {
                                    RelatedPassages(session: session, document: document)
                                }
                            }
                        }
                        .frame(maxWidth: 760, alignment: .leading)
                        .padding(20).frame(maxWidth: .infinity)
                    }
                    .onChange(of: model.selectedPassage, initial: true) { _, id in
                        if let id { reader.scrollTo(id, anchor: .top) }
                    }
                }
            }
        }
        .confirmationDialog("移除私人资料「\(document.title)」？", isPresented: $deleting) {
            Button("移除", role: .destructive) {
                session.updateLearning("移除私人课堂资料") { records in
                    guard let index = records.classroom.documents.firstIndex(of: document) else {
                        throw SyncIssue.stalePreview
                    }
                    records.classroom.documents.remove(at: index)
                    records.removeUnreferencedMedia()
                }
            }
        } message: {
            Text("同时移除没有其他引用的私人原件。已保存的引用片段、复习卡和练习记录会保留。可从恢复点撤销。")
        }
    }

    private func passageView(_ passage: StudyPassage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !passage.location.isEmpty {
                Text(passage.location).font(.callout).foregroundStyle(.secondary)
            }
            MathText(passage.text, size: session.zoom)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                if model.selectedPassage == passage.id { Capsule().fill(.tint).frame(width: 3) }
            }
            .id(passage.id)
            .contextMenu {
                Menu("只整理这一段") {
                    StudyActions(session: session, scope: .passage(document: document.id, id: passage.id))
                }
                Button("用作复习卡答案…") {
                    model.sheet = .review(
                        .init(
                            result: .init(
                                task: .cards,
                                suggestions: [
                                    .init(
                                        kind: .card, prompt: "回忆这段内容", answer: passage.text,
                                        citations: [
                                            .init(
                                                source: .passage(document: document.id, id: passage.id),
                                                title: document.title, location: passage.location,
                                                excerpt: String(passage.text.prefix(1500)))
                                        ])
                                ]), partial: false))
                }.disabled(passage.text.utf8.count > 64 << 10)
                Button("复制段落") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(passage.text, forType: .string)
                }
            }
    }

    private var options: some View {
        Menu {
            Button("编辑与关联课次…") {
                model.sheet = .documents(.init(documents: [document], original: document))
            }
            if let block = document.sourceBlockID {
                Button("回到课程原文") { session.openStudySource(block) }
            }
            if let media {
                Button("导出原件副本…") { session.exportClassroomOriginal(media) }
            }
            if let media, ContentPath.attachmentTypes.contains(media.fileExtension) {
                Button("预览原件…") {
                    Task {
                        do {
                            guard let home = session.library?.home else { return }
                            let url = try await session.learningMediaURL(media.id)
                            model.sheet = .original(url, home)
                        } catch { model.message = error.localizedDescription }
                    }
                }
            }
            if document.kind == .audio {
                Button("送到英语精听") { session.listenInEnglish(document) }
            }
            if !document.passages.isEmpty {
                Button("从这份资料提取英语词汇…") { session.showStudy(.english, target: document.id) }
                Button("导出私人 Markdown…") {
                    let item = document
                    session.exportPrivateMarkdown {
                        let sections = item.passages.map { passage in
                            passage.location.isEmpty
                                ? passage.text : "**" + passage.location + "**\n\n" + passage.text
                        }
                        return "# " + item.title + "\n\n" + sections.joined(separator: "\n\n")
                    }
                }
            }
            Divider()
            Button("移除私人资料…", role: .destructive) { deleting = true }
        } label: {
            Label("资料选项", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }.menuIndicator(.hidden).fixedSize().help("资料选项")
    }
}

private struct RelatedPassages: View {
    let session: Session
    let document: ClassroomDocument
    @State private var related: [StudyMatch]?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let related {
                if related.isEmpty { Text("暂时没有找到其他相关资料。").foregroundStyle(.secondary) }
                ForEach(related) { hit in
                    Button {
                        session.classroom.open(hit.citation, in: session)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(hit.citation.title).fontWeight(.medium)
                            Text(hit.citation.excerpt).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }.buttonStyle(.link)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: session.learningRevision) {
            guard let catalog = session.catalog else { return }
            let corpus = StudyCorpus(catalog: catalog, classroom: session.learning.classroom)
            let id = document.id
            let query =
                document.title + " " + document.tags.joined(separator: " ") + " "
                + String((document.passages.first?.text ?? "").prefix(200))
            let work = Task.detached(priority: .utility) {
                let list = try corpus.search(query, limit: 40)
                return Array(
                    list.filter {
                        if case .passage(let owner, _) = $0.citation.source, owner == id { return false }
                        return true
                    }.prefix(5))
            }
            let result = await withTaskCancellationHandler(
                operation: { await work.result }, onCancel: { work.cancel() })
            guard !Task.isCancelled else { return }
            related = (try? result.get()) ?? []
        }
    }
}

struct ClassroomResultView: View {
    let session: Session
    let result: ClassroomResult
    @State private var deleting = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.task.title).font(.headline)
                    Text(result.date.formatted() + " · " + (result.model ?? "本机整理"))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Menu("结果操作") {
                    Button("编辑整理记录…") {
                        session.classroom.sheet = .review(.init(result: result, partial: false, existing: true))
                    }
                    Button("从原资料重新生成") { session.classroom.regenerate(result, in: session) }
                        .disabled(session.classroom.activity != nil)
                    Button("导出私人 Markdown…") {
                        let value = result
                        session.exportPrivateMarkdown {
                            var text = "# " + value.title + "\n\n"
                            for item in value.suggestions {
                                text +=
                                    "## " + item.prompt + "\n\n" + item.answer + "\n\n" + item.explanation + "\n\n"
                                for citation in item.citations {
                                    text +=
                                        "> " + citation.title + " " + citation.location + "\n> "
                                        + citation.excerpt.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
                                }
                            }
                            return text
                        }
                    }
                    Button("查看恢复点…") { session.showHistory() }
                    Divider()
                    Button("删除整理记录…", role: .destructive) { deleting = true }
                }.fixedSize()
            }.padding(14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(result.suggestions) { item in
                        HStack {
                            Text(item.kind.title).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if !item.answer.isEmpty {
                                cardAction(item)
                            }
                        }
                        MathText(item.prompt, size: session.zoom)
                        if !item.answer.isEmpty { MathText(item.answer, size: session.zoom) }
                        if !item.explanation.isEmpty { MathText(item.explanation, size: max(13, session.zoom - 2)) }
                        ForEach(item.citations.indices, id: \.self) { index in
                            let reference = item.citations[index]
                            DisclosureGroup {
                                Text(reference.excerpt).textSelection(.enabled)
                                Button("定位原文") { session.classroom.open(reference, in: session) }
                            } label: {
                                Text("[\(index + 1)] " + reference.title + " " + reference.location)
                                    .font(.callout).lineLimit(2)
                            }
                        }
                        Divider()
                    }
                }.frame(maxWidth: 760, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
        }
        .confirmationDialog("删除这条整理记录？", isPresented: $deleting) {
            Button("删除记录", role: .destructive) {
                session.updateLearning("删除课堂整理记录") { records in
                    guard let index = records.classroom.results.firstIndex(of: result) else {
                        throw SyncIssue.stalePreview
                    }
                    records.classroom.results.remove(at: index)
                }
            }
        } message: {
            Text("已添加到其他工作区的项目会保留。若要撤销整次保存，请使用「编辑 → 撤销」或选择对应恢复点。")
        }
    }
    private func cardAction(_ item: StudySuggestion) -> some View {
        let existing = session.learning.cards.first {
            $0.relatedArea == .classroom && $0.relatedID == item.id
        }
        return Button(existing == nil ? "加入复习卡" : "查看卡片") {
            if let existing {
                session.privateCardTarget = existing.id
                session.panel = .review(nil)
            } else {
                session.updateLearning("从整理记录创建复习卡") { records in
                    guard records.classroom.results.contains(result) else { throw SyncIssue.stalePreview }
                    let answer = [item.answer, item.explanation].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    try records.addCard(
                        prompt: item.prompt, answer: answer, relatedArea: .classroom, relatedID: item.id)
                }
            }
        }.buttonStyle(.link).font(.callout)
    }

}

extension Session {
    func exportClassroomOriginal(_ media: LearningMedia) {
        guard let library, let source = snapshot else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "将导出「\(media.name)」的私人副本。文件名使用记录编号，已有副本不会被替换。"
        panel.prompt = "导出原件副本"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        perform("正在核对原件和副本") {
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            try BackupFolder.check(folder)
            let destination = try PrivateStudyExport(folder: folder, excluding: [library.root, library.home])
            let file = try await library.exportLearningMedia(media.id, from: source, to: destination)
            self.classroom.message = "已导出「\(file.lastPathComponent)」。"
        }
    }

    func exportPrivateMarkdown(_ render: @escaping @Sendable () -> String) {
        guard let library else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "将导出含私人文字与引用的明文副本。请选择资料库和同步目录以外的受保护文件夹。"
        panel.prompt = "导出副本"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        perform("导出私人副本") {
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            try BackupFolder.check(folder)
            let exporter = try PrivateStudyExport(folder: folder, excluding: [library.home, library.root])
            let name = "ReviewPlan 课堂资料-" + UUID().uuidString.prefix(8) + ".md"
            let file = try await Task.detached {
                try exporter.write(Data(render().utf8), name: String(name))
            }.value
            self.classroom.message = "已导出「\(file.lastPathComponent)」。"
        }
    }
}
