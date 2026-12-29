import AppKit
import StudyCanvas
import StudyCore
import StudyStore
import SwiftUI

struct WorkspacePanel: View {
    @Bindable var session: Session
    let panel: Panel

    @ViewBuilder var body: some View {
        switch panel {
        case .edit(let draft): EditorSheet(session: session, draft: draft)
        case .update(let plan): UpdateSheet(session: session, plan: plan)
        case .restore(let plan): restore(plan)
        case .preview(let url, _): AttachmentPreview(url: url, root: session.library?.root)
        case .cloud(let page): CloudWorkspace(session: session, page: page)
        case .quickFind: QuickFind(session: session)
        case .review(let block): ReviewCenter(session: session, historyOf: block)
        case .transferModule(let id): OrganizeModule(session: session, moduleID: id)
        case .name(let request): NameSheet(session: session, action: request)
        case .github: GitHubSheet(session: session)
        case .history(let points): RecoveryHistory(session: session, points: points)
        case .confirmTrash(let ids): RecycleConfirmation(session: session, ids: ids)
        }
    }

    func restore(_ plan: RestorePlan) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("恢复完整私人备份", systemImage: "clock.arrow.circlepath").font(.title2.bold())
            Text("目标资料库　" + (session.access?.location.kind == .own ? "我的资料库" : plan.rootDescription)).textSelection(
                .enabled)
            Text("备份时间　" + plan.date.formatted())
            Text(
                "当前资料库有 \(plan.existingLessons) 个课次。确认后将恢复到备份时的状态，包含 \(plan.restoredLessons) 个课次、\(plan.entries) 条个人记录、\(plan.boards) 张画布和 \(plan.trash) 项回收站内容。"
            )
            if let detail = plan.learningDetail {
                Text("备份包含\(detail)。将替换本库的私人学习工作区，可从恢复点撤销。")
            } else if plan.keepsCurrentLearning {
                Text("备份没有私人学习工作区，现有数学、英语、学业、课堂资料和私人卡片会保留。")
            }
            if plan.reviewCount > 0 || plan.retainedReviews > 0 {
                Text("备份中有 \(plan.reviewCount) 条复习记录。本机另外 \(plan.retainedReviews) 条会保留，同一条只计算一次。")
            }
            if plan.looseCount > 0 { Text("另有 \(plan.looseCount) 份原始散件。同名但内容不同的原件不会被覆盖。") }
            if plan.personalTimeCount > 0 { Text("将恢复 \(plan.personalTimeCount) 个个人指定时间。") }
            if plan.retimedOriginals > 0 {
                Text("其中 \(plan.retimedOriginals) 份同名散件内容相同，将只恢复修改时间，保留原件内容。")
            }
            Text("恢复前的更改会存入本机恢复点。").foregroundStyle(.secondary)
            if session.cloud?.binding != nil {
                Text("此资料库已连接，恢复后更改将按本机现有授权排队。如需仅在本机恢复，请先新建未连接的资料库。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                Button("确认恢复") { session.restore(plan) }
                    .accessibilityIdentifier("restore.confirm")
            }
        }
        .padding(24).frame(width: 450)
    }

}

private struct NameSheet: View {
    let session: Session
    let action: NameAction
    @State private var text = ""
    @State private var kind = "text"
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(action.title).font(.title2.bold())
            TextField("名称", text: $text).focused($focused).accessibilityIdentifier("name.value")
            if case .create(.module, _) = action {
                Picker("模块类型", selection: $kind) {
                    Text("正文").tag("text")
                    Text("笔记").tag("notes")
                    Text("词汇").tag("vocabulary")
                    Text("定义").tag("definition")
                    Text("例题").tag("example")
                    Text("练习").tag("exercise")
                    Text("复习").tag("review")
                }
            }
            if case .rename(let ids, _) = action, ids.count > 1 { Text("批量重命名会依次追加序号 1、2、3…") }
            HStack {
                Spacer()
                Button("取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                Button("确定") { session.submitName(action, text: text, kind: kind) }
                    .keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear {
            text = action.initial; focused = true
        }
        .padding(24).frame(width: 380)
    }
}

private struct EditorSheet: View {
    let session: Session
    @Bindable var draft: Draft
    @State private var discard = false
    @State private var comparison: DraftComparison?
    @State private var insertion = NativeEditorSelection()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(draft.privateNote ? "个人备注" : "编辑课程内容", systemImage: draft.privateNote ? "lock" : "doc.text")
                    .font(.title2.bold())
                Spacer()
                FormulaInsertButton(insert: { markdown in insertion.insert(markdown) })
                    .disabled(draft.isComposing)
            }
            let sharing = session.cloud?.binding?.personal.progress == true
            let noteStorage =
                sharing
                ? "备注会保存在本机，并按资料库设置同步到已连接的私有仓库。"
                : "备注保存在本机，完整私人备份也会包含它。"
            Text(draft.privateNote ? noteStorage : "正在修改「\(draft.title)」的 Markdown 源文，修改会自动保存到资料文件。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            NativeEditor(
                text: $draft.text, label: draft.privateNote ? "个人备注" : "课程 Markdown",
                composing: draft.markComposition, insertion: insertion
            )
            .id(draft.id)
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.separator))
            if let problem = draft.problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled)
                HStack {
                    if draft.encounteredOtherEdit {
                        Button("对照修改…") { Task { comparison = await draft.compare() } }
                            .accessibilityIdentifier("editor.compare").disabled(draft.isComposing || draft.saving)
                    }
                    Button("复制草稿") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(draft.text, forType: .string)
                    }
                    Button("另存草稿…") {
                        let save = NSSavePanel()
                        save.nameFieldStringValue = "草稿.txt"
                        if save.runModal() == .OK, let url = save.url {
                            do { try Data(draft.text.utf8).write(to: url, options: .withoutOverwriting) } catch {
                                draft.problem = error.localizedDescription
                            }
                        }
                    }
                    Button("放弃未保存更改…", role: .destructive) { discard = true }
                }
            }
            HStack {
                Text(draft.isComposing ? "正在输入…" : draft.saving ? "正在保存…" : draft.dirty ? "尚未保存" : "已保存在本机")
                    .foregroundStyle(.secondary).accessibilityIdentifier("editor.state")
                Spacer()
                Button("完成") {
                    Task {
                        await draft.flush()
                        if !draft.dirty && !draft.isComposing { session.panel = nil }
                    }
                }.keyboardShortcut(.defaultAction).disabled(draft.saving || draft.isComposing)
                    .accessibilityIdentifier("editor.done")
            }
        }
        .interactiveDismissDisabled(draft.dirty || draft.saving || draft.isComposing)
        .sheet(item: $comparison) { pair in
            DraftComparisonSheet(comparison: pair) { mine in
                comparison = nil
                Task { await draft.choose(pair, mine: mine) }
            }
        }
        .confirmationDialog("确认放弃这份草稿？", isPresented: $discard) {
            Button("放弃未保存的内容", role: .destructive) {
                session.panel = nil; session.rescan()
            }
        }
        .padding(22).frame(minWidth: 480, idealWidth: 600, minHeight: 360, idealHeight: 470)
    }
}
