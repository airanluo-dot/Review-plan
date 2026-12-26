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
        case .preview(let url): AttachmentPreview(url: url)
        case .name(let request): NameSheet(session: session, action: request)
        case .github: GitHubSheet(session: session)
        case .history(let points): history(points)
        case .confirmTrash(let ids):
            VStack(alignment: .leading, spacing: 18) {
                Text("将 \(ids.count) 个课次移入回收站？").font(.title2.bold())
                Text("课程文件和附件将移到本机回收站，私人记录和画布会保留。")
                HStack {
                    Spacer()
                    Button("取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                    Button("移入回收站", role: .destructive) {
                        session.panel = nil
                        session.change("移入回收站") { try await $0.trash(ids) }
                    }
                }
            }.padding(24).frame(width: 400)
        }
    }

    func restore(_ plan: RestorePlan) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("恢复完整私人备份", systemImage: "clock.arrow.circlepath").font(.title2.bold())
            Text("目标资料库　" + (session.access?.location.kind == .own ? "我的资料库" : plan.rootDescription)).textSelection(
                .enabled)
            Text("备份时间　" + plan.date.formatted())
            Text(
                "当前资料库有 \(plan.existingLessons) 个课次。确认后将恢复到备份时的状态，包含 \(plan.restoredLessons) 个课次、\(plan.entries) 条个人记录、\(plan.boards) 张画布和 \(plan.trash) 个已移除课次。"
            )
            if plan.looseCount > 0 { Text("另有 \(plan.looseCount) 份原始散件。同名但内容不同的原件不会被覆盖。") }
            if plan.personalTimeCount > 0 { Text("将恢复 \(plan.personalTimeCount) 个个人指定时间。") }
            if plan.retimedOriginals > 0 {
                Text("其中 \(plan.retimedOriginals) 份同名散件内容相同，将只恢复修改时间，保留原件内容。")
            }
            Text("恢复前的更改会存入本机恢复点。").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                Button("确认恢复") { session.restore(plan) }
                    .accessibilityIdentifier("restore.confirm")
            }
        }
        .padding(24).frame(width: 450)
    }

    func history(_ points: [RestorePoint]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("恢复点").font(.title2.bold())
            Text("撤销会核对文件版本。若有后续修改，请先按从新到旧的顺序恢复。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(points) { point in
                HStack {
                    VStack(alignment: .leading) {
                        Text(point.rolledBack == true ? "已回滚 · " + point.title : point.title)
                        Text(point.date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("查看文件") {
                        if let library = session.library {
                            NSWorkspace.shared.open(library.home.appendingPathComponent("history/\(point.id)"))
                        }
                    }
                    Button("撤销此操作") {
                        session.panel = nil
                        session.change("恢复中") { try await $0.undo(point) }
                    }.disabled(point.rolledBack == true || !session.writable)
                }.padding(.vertical, 4)
            }
            .overlay { if points.isEmpty { Text("还没有恢复点").foregroundStyle(.secondary) } }
            HStack {
                Spacer(); Button("完成") { session.panel = nil }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 540, height: 410)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(draft.privateNote ? "个人备注" : "编辑课程内容", systemImage: draft.privateNote ? "lock" : "doc.text")
                .font(.title2.bold())
            Text(draft.privateNote ? "仅保存在本机和完整私人备份中。" : "正在修改「\(draft.title)」的 Markdown 源文，修改会自动保存到资料文件。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            NativeEditor(text: $draft.text, label: draft.privateNote ? "个人备注" : "课程 Markdown")
                .id(draft.id)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.separator))
            if let problem = draft.problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled)
                HStack {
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
                Text(draft.saving ? "正在保存…" : draft.dirty ? "尚未保存" : "已保存").foregroundStyle(.secondary)
                Spacer()
                Button("完成") {
                    Task {
                        await draft.flush()
                        if !draft.dirty { session.panel = nil }
                    }
                }.keyboardShortcut(.defaultAction).disabled(draft.saving).accessibilityIdentifier("editor.done")
            }
        }
        .interactiveDismissDisabled(draft.dirty || draft.saving)
        .confirmationDialog("确认放弃这份草稿？", isPresented: $discard) {
            Button("放弃未保存的内容", role: .destructive) {
                session.panel = nil; session.rescan()
            }
        }
        .padding(22).frame(minWidth: 480, idealWidth: 600, minHeight: 360, idealHeight: 470)
    }
}
