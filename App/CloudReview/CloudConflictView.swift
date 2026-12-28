import StudyStore
import SwiftUI

@MainActor
struct CloudConflictView: View {
    let session: Session
    let model: CloudModel
    @State private var stored = [VaultConflict]()
    @State private var decisions = [String: VaultChoice]()
    @State private var selection: String?
    @State private var showingCopies = false
    @State private var saving = false
    @State private var postponed = false

    private var pending: [VaultConflict] { model.summary?.conflicts ?? [] }
    private var rows: [VaultConflict] { showingCopies ? stored : pending }
    private var selected: VaultConflict? { rows.first { $0.id == selection } }
    private var refreshKey: String {
        let binding = model.summary?.binding
        return (binding?.id.uuidString ?? "") + "/" + (binding?.confirmedCommit ?? "")
            + "/" + String(binding?.sequence ?? 0) + "/" + pending.map(\.id).joined()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("冲突范围", selection: $showingCopies) {
                    Text("待处理 \(pending.count)").tag(false)
                    Text("保留副本 \(stored.count)").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .accessibilityIdentifier("cloud.conflict.scope")
                Spacer(minLength: 8)
                if !showingCopies && !decisions.isEmpty {
                    Button("应用选择并同步") { model.synchronize() }
                        .keyboardShortcut(.return, modifiers: [.command])
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            model.busy || saving || model.summary?.binding?.paused != false
                                || model.summary?.pendingBatch == true
                        )
                        .accessibilityIdentifier("cloud.conflict.sync")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView {
                    Label(
                        showingCopies ? "还没有保留副本" : "没有待处理的修改",
                        systemImage: showingCopies ? "doc.on.doc" : "checkmark.circle")
                } description: {
                    Text(showingCopies ? "解决冲突后，可以在这里重新查看保留的版本。" : "两端的修改需要你选择时，会在这里显示。")
                }
                .accessibilityIdentifier("cloud.conflict.empty")
            } else {
                HSplitView {
                    List(rows, selection: $selection) { item in
                        let path = item.localPath ?? item.remotePath ?? item.basePath ?? "资料"
                        let action = showingCopies ? nil : decisions[item.id]
                        CloudReviewRow(
                            name: CloudReviewInfo.title(path),
                            subtitle: action.map { "已选 · " + $0.title }
                                ?? ((path as NSString).deletingLastPathComponent),
                            symbol: action == nil ? CloudReviewInfo.symbol(path) : "checkmark.circle"
                        )
                        .tag(item.id).help(path)
                        .accessibilityIdentifier("cloud.conflict.row." + item.id)
                    }
                    .listStyle(.inset).frame(minWidth: 145, idealWidth: 180, maxWidth: 215)
                    .accessibilityIdentifier("cloud.conflict.list")
                    if let selected {
                        CloudConflictDetail(
                            session: session, model: model, item: selected, stored: showingCopies,
                            choice: decisions[selected.id],
                            enabled: !saving && !model.busy && model.summary?.pendingBatch != true,
                            save: { choose($0, for: selected) }
                        )
                        .id(selected.id + (showingCopies ? "-stored" : "-pending"))
                        .frame(minWidth: 330)
                    } else {
                        ContentUnavailableView {
                            Label(postponed ? "已留待稍后处理" : "请选择一组修改", systemImage: "doc.on.doc")
                        } description: {
                            Text(postponed ? "已保留双方版本。随时从左侧选取，继续比较。" : "可并排查看两份原文和它们的共同版本。")
                        }
                    }
                }
            }
        }
        .task(id: refreshKey) { await reload() }
        .onChange(of: showingCopies) { _, _ in
            postponed = false
            selection = rows.first?.id
        }
    }

    private func reload() async {
        guard let library = session.library else { return }
        do {
            let archive = try await library.retainedConflicts()
            let saved = try await library.conflictChoices()
            guard !Task.isCancelled, session.library === library else { return }
            stored = archive
            decisions = saved
            if selected == nil && !postponed { selection = rows.first?.id }
        } catch is CancellationError {} catch {
            if !Task.isCancelled { model.problem = error.localizedDescription }
        }
    }

    private func choose(_ value: VaultChoice?, for item: VaultConflict) {
        guard !saving, let library = session.library, !showingCopies else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                if value != nil || decisions[item.id] != nil {
                    try await library.chooseConflict(item, choice: value)
                }
                guard session.library === library else { return }
                decisions[item.id] = value
                postponed = value == nil
                if value == nil {
                    selection = rows.first(where: { $0.id != item.id && decisions[$0.id] == nil })?.id
                }
                await model.refresh()
            } catch { model.problem = error.localizedDescription }
        }
    }
}

private extension VaultChoice {
    var title: String {
        switch self {
        case .local: return "保留本机"
        case .remote: return "保留云端"
        case .both: return "保留两份"
        }
    }
}

private struct CloudConflictDetail: View {
    let session: Session
    let model: CloudModel
    let item: VaultConflict
    let stored: Bool
    let choice: VaultChoice?
    let enabled: Bool
    let save: (VaultChoice?) -> Void
    @State private var comparison: CloudComparison?
    @State private var failure: String?
    @State private var retry = 0
    @State private var proposal: VaultChoice?
    @State private var confirm = false

    @State private var fileID: String?
    @State private var choosingFile = false
    private var selectedFile: VaultConflictFile { item.file(fileID) ?? item.primaryFile }
    private var path: String { selectedFile.path }
    private var fileCount: Int { 1 + (item.relatedFiles?.count ?? 0) }
    private var title: String {
        if proposal == .local && item.local == nil { return "按本机版本删除" }
        if proposal == .remote && item.remote == nil { return "按云端版本删除" }
        return proposal?.title ?? "保存选择"
    }
    private var explanation: String {
        let group = fileCount > 1 ? "这组有 \(fileCount) 份文件，选择会应用到整组冲突。" : ""
        if proposal == .both {
            if item.primaryFile.path.contains("/boards/") && fileCount == 1 {
                return "两份白板都能在课次的白板版本中打开。"
            }
            return group + "独立副本将使用新编号，并保留原件引用。"
        }
        return group + "下次同步会采用所选版本。冲突时的原文仍可在“保留副本”中查看。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(verbatim: CloudReviewInfo.title(path)).font(.headline).lineLimit(1).truncationMode(.middle)
                    if fileCount > 1 {
                        Spacer()
                        Button("对照同组 \(fileCount) 份文件…") { choosingFile = true }
                            .controlSize(.small).accessibilityIdentifier("cloud.conflict.files")
                    }
                }
                Text(verbatim: path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
                    .accessibilityIdentifier("cloud.conflict.path")
            }
            Text(verbatim: item.reason).font(.callout).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
            if let originals = selectedFile.originals, !originals.isEmpty {
                let sides: [(VaultVersionSide, String)] = [(.local, "本机版本"), (.remote, "云端版本"), (.base, "共同版本")]
                CloudReviewOriginalMenu(
                    model: model, choices: sides.filter { originals[$0.0.rawValue] != nil },
                    identifier: "cloud.conflict.original"
                ) { side in
                    if let local = try await model.library.localConflictOriginal(item, side: side, fileID: fileID) {
                        return local
                    }
                    return try await model.coordinator().previewConflictOriginal(item, side: side, fileID: fileID)
                }
                .id(selectedFile.id)
            }
            if let comparison {
                CloudReviewComparison(comparison: comparison, history: false, paths: item.paths)
                    .id(selectedFile.id).frame(minHeight: 110)
            } else if let failure {
                ContentUnavailableView {
                    Label("无法读取保留版本", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") { retry += 1 }
                }
            } else {
                ProgressView("正在读取原文…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !stored {
                Divider()
                if let choice {
                    Text("已在本机保存“\(choice.title)”，下次同步时应用。")
                        .foregroundStyle(.secondary).font(.callout)
                        .accessibilityIdentifier("cloud.conflict.chosen")
                }
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) {
                        HStack { choices }
                        postpone
                    }
                }
                .disabled(!enabled || comparison == nil)
            }
        }
        .padding(14)
        .sheet(isPresented: $choosingFile) {
            RelatedVersionPicker(files: [item.primaryFile] + (item.relatedFiles ?? []), current: selectedFile.id) {
                id in
                guard id != selectedFile.id else { return }
                comparison = nil
                fileID = id
            }
        }
        .task(id: selectedFile.id + "/" + String(retry)) {
            failure = nil
            do {
                guard let library = session.library else { throw SyncIssue.unbound }
                let result = try await library.compareConflict(item, fileID: fileID)
                if !Task.isCancelled, session.library === library { comparison = result }
            } catch is CancellationError {} catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .confirmationDialog(title + "？", isPresented: $confirm, titleVisibility: .visible) {
            Button(title) { save(proposal) }.accessibilityIdentifier("cloud.conflict.confirm")
            Button("取消", role: .cancel) {}
        } message: {
            Text(explanation)
        }
    }

    @ViewBuilder private var actions: some View {
        postpone
        Spacer(minLength: 4)
        choices
    }

    private var postpone: some View {
        Button("稍后处理") { save(nil) }.accessibilityIdentifier("cloud.conflict.defer")
    }

    @ViewBuilder private var choices: some View {
        ForEach(VaultChoice.allCases, id: \.rawValue) { value in
            if (value != .both || path != VaultManifest.path)
                && (item.needsHistoricalVersion != true || value == .remote)
            {
                Button(value.title) {
                    proposal = value; confirm = true
                }
                .accessibilityIdentifier("cloud.conflict." + value.rawValue)
            }
        }
    }
}

private struct RelatedVersionPicker: View {
    let files: [VaultConflictFile]
    let current: String
    let select: (String) -> Void
    @State private var search = ""
    @State private var selected: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let matching = files.filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }
        return VStack(alignment: .leading, spacing: 12) {
            Text("同组文件").font(.title2.bold())
            Text("这些文件需要一起处理。可以逐一查看版本，再为整组选择保留方式。")
                .font(.callout).foregroundStyle(.secondary)
            TextField("查找文件", text: $search).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("cloud.conflict.fileSearch")
            List(matching, selection: $selected) { file in
                CloudReviewRow(
                    name: CloudReviewInfo.title(file.path), subtitle: file.path,
                    symbol: CloudReviewInfo.symbol(file.path)
                )
                .tag(file.id)
            }.listStyle(.inset)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("对照版本") {
                    if let selected { select(selected) }
                    dismiss()
                }
                .disabled(!matching.contains { $0.id == selected })
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("cloud.conflict.showFile")
            }
        }
        .onAppear { selected = current }
        .padding(18).frame(minWidth: 390, idealWidth: 520, minHeight: 320, idealHeight: 440)
    }
}
