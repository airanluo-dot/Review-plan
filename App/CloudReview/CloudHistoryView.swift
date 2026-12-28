import StudyCore
import StudyStore
import SwiftUI

private struct HistoryComparison: Identifiable {
    let id = UUID()
    let item: CloudHistoryItem
    let version: CloudVersion
    let comparison: CloudComparison
    let includePersonal: Bool
}

@MainActor
struct CloudHistoryView: View {
    let session: Session
    let model: CloudModel
    @State private var commits = [CloudCommit]()
    @State private var page = 0
    @State private var more = false
    @State private var selection: String?
    @State private var detail: CloudHistoryItem?
    @State private var preview: HistoryComparison?
    @State private var selectedVersion: String?
    @State private var changedOnly = true
    @State private var search = ""
    @State private var personal = false

    private var selected: CloudCommit? { commits.first { $0.oid == selection } }
    private var stale: Bool { detail != nil && detail?.expectedHead != model.binding?.confirmedCommit }
    private var canRead: Bool {
        model.binding?.paused == false && model.binding?.confirmedCommit != nil && !model.busy
    }
    private var matches: [CloudVersion] {
        guard let detail else { return [] }
        return detail.versions.filter { item in
            (!changedOnly || item.changed)
                && (search.isEmpty || item.path.localizedCaseInsensitiveContains(search)
                    || title(for: item).localizedCaseInsensitiveContains(search))
        }
    }
    private var active: CloudVersion? { matches.first(where: { $0.key == selectedVersion }) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("版本历史").font(.headline)
                Spacer()
                Button("刷新历史", systemImage: "arrow.clockwise") { load(page: 1) }
                    .disabled(!canRead).accessibilityIdentifier("cloud.history.refresh")
            }.padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if commits.isEmpty {
                ContentUnavailableView {
                    Label(model.busy ? "正在读取历史" : "目前没有可用的历史", systemImage: "clock.arrow.circlepath")
                } description: {
                    if model.binding?.confirmedCommit == nil {
                        Text("请先完成首次同步。")
                    } else if model.binding?.paused == true {
                        Text("请先恢复资料库连接和同步。")
                    } else {
                        Text("从 GitHub 读取此分支的版本，再选择要恢复的内容。")
                    }
                }.accessibilityIdentifier("cloud.history.empty")
            } else {
                HSplitView {
                    sidebar.frame(minWidth: 168, idealWidth: 204, maxWidth: 285)
                    if let detail, detail.commit == selection {
                        versions(detail).frame(minWidth: 325)
                    } else {
                        ContentUnavailableView {
                            Label("选择一个历史版本", systemImage: "clock")
                        } description: {
                            Text("查看这个版本的课程、附件与私人记录，再选择其中一项进行比较。")
                        } actions: {
                            Button("查看所选版本") { inspect() }
                                .disabled(!canRead || selected == nil)
                                .accessibilityIdentifier("cloud.history.inspect")
                        }
                    }
                }
            }
        }
        .task(id: model.binding?.id) { if canRead && page == 0 { load(page: 1) } }
        .onChange(of: model.account?.sessionID) { _, _ in
            commits = []
            page = 0
            more = false
            selection = nil
            detail = nil
            preview = nil
            selectedVersion = nil
            search = ""
            personal = false
            if canRead && !model.busy { load(page: 1) }
        }
        .onChange(of: selection) { _, _ in
            detail = nil
            selectedVersion = nil
            search = ""
            personal = false
        }
        .sheet(item: $preview) { item in
            HistoryRestoreSheet(info: item, model: model) {
                model.run("正在恢复所选内容") { coordinator in
                    let result = try await coordinator.restore(
                        item.item, version: item.version, includePersonal: item.includePersonal)
                    model.summary = result
                    if !result.pendingOperation && !result.pendingBatch {
                        model.feedback = "所选内容已作为新修改提交，旧的 GitHub 历史仍保留。"
                    }
                    detail = nil
                    selectedVersion = nil
                    await loadAfterRestore(coordinator)
                }
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(commits, selection: $selection) { commit in
                let current = commit.oid == model.binding?.confirmedCommit
                let stamp = commit.date?.formatted(date: .abbreviated, time: .standard) ?? "未注明时间"
                CloudReviewRow(
                    name: stamp, subtitle: current ? "当前已同步版本" : caption(commit),
                    symbol: current ? "checkmark.circle" : "clock"
                )
                .tag(commit.oid).help(stamp + "\n" + caption(commit))
                .accessibilityIdentifier("cloud.history.commit." + commit.oid)
            }
            .listStyle(.inset).accessibilityIdentifier("cloud.history.list")
            if more {
                Divider()
                Button("载入更早版本") { load(page: page + 1) }
                    .disabled(!canRead).accessibilityIdentifier("cloud.history.more").padding(10)
            }
        }
    }

    private func caption(_ commit: CloudCommit) -> String {
        if commit.message.hasPrefix("ReviewPlan sync [") { return "ReviewPlan 同步" }
        let line = commit.message.prefix { !$0.isNewline }
        return line.isEmpty ? "GitHub 版本" : String(line.prefix(120))
    }

    private func title(for version: CloudVersion) -> String {
        let title = CloudReviewInfo.title(version.path)
        if version.category != nil, let content = session.catalog?.identities[version.id] {
            return title + " · " + CloudReviewInfo.title(content)
        }
        return title
    }

    private func kind(_ version: CloudVersion) -> String {
        switch version.kind {
        case "course": return "课程"
        case "unit": return "单元"
        case "lesson": return "课次"
        case "module": return "文档"
        case "attachment": return "附件"
        default: return "私人记录"
        }
    }

    private func versions(_ item: CloudHistoryItem) -> some View {
        let filtered = matches
        let selection = active
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("查找课程或文件", text: $search)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("cloud.history.search")
                Toggle("仅看变动", isOn: $changedOnly)
                    .accessibilityIdentifier("cloud.history.changed")
            }
            if stale {
                CloudReviewNote(text: "当前同步版本发生变化，请重新读取清单。", warning: true)
                Button("重新读取清单") { inspect() }.disabled(!canRead)
                    .accessibilityIdentifier("cloud.history.reload")
            }
            List(filtered, id: \.key, selection: $selectedVersion) { version in
                HStack {
                    CloudReviewRow(
                        name: title(for: version), subtitle: version.path,
                        symbol: CloudReviewInfo.symbol(version.path))
                    Text(version.current == nil ? "已移除" : kind(version))
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                .tag(version.key).help(version.path).accessibilityIdentifier("cloud.history.version." + version.key)
            }
            .listStyle(.inset).accessibilityIdentifier("cloud.history.versions")
            .overlay {
                if filtered.isEmpty {
                    Text(
                        search.isEmpty
                            ? (changedOnly ? "与当前版本相同，可关闭“仅看变动”查看全部。" : "这个版本没有可恢复的资料。")
                            : "没有匹配的资料。"
                    )
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
            }
            if let version = selection, version.category == nil, let binding = model.binding,
                binding.canSharePersonal,
                binding.personal.progress || binding.personal.boards || binding.personal.times
            {
                Toggle("同时恢复已开启的私人记录", isOn: $personal)
                    .accessibilityIdentifier("cloud.history.includePersonal")
                    .help("只包括当前已开启同步的备注、掌握程度、收藏、白板和个人时间。")
            }
            HStack {
                Text("共 \(filtered.count) 项").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("对照并恢复…") {
                    if let version = selection { compare(item, version: version) }
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .buttonStyle(.borderedProminent)
                .disabled(selection == nil || !canRead || stale)
                .accessibilityIdentifier("cloud.history.compare")
            }
        }.padding(14)
    }

    private func load(page requested: Int) {
        model.run("正在读取 GitHub 历史") { coordinator in
            let commits = try await coordinator.history(page: requested)
            try Task.checkCancellation()
            accept(commits, page: requested)
        }
    }

    private func loadAfterRestore(_ coordinator: CloudCoordinator) async {
        do { accept(try await coordinator.history(), page: 1) } catch { model.feedback = "恢复已提交。暂时无法刷新历史，请稍后重试。" }
    }

    private func accept(_ incoming: [CloudCommit], page requested: Int) {
        if requested == 1 {
            commits = []
            selection = nil
            detail = nil
            selectedVersion = nil
        }
        var seen = Set(commits.map(\.oid))
        commits.append(contentsOf: incoming.filter { seen.insert($0.oid).inserted })
        page = requested
        more = incoming.count >= 100
        if selection == nil {
            selection =
                commits.first(where: { $0.oid != model.binding?.confirmedCommit })?.oid ?? commits.first?.oid
        }
    }

    private func inspect() {
        guard let selected else { return }
        model.run("正在检查历史资料") { coordinator in
            let value = try await coordinator.previewHistory(selected.oid)
            guard selection == selected.oid else { return }
            detail = value
            selectedVersion = value.versions.first(where: { $0.changed })?.key
            search = ""
            changedOnly = value.versions.contains(where: { $0.changed })
        }
    }

    private func compare(_ item: CloudHistoryItem, version: CloudVersion) {
        let include = version.category == nil && personal
        model.run("正在比较两个版本") { coordinator in
            let result = try await coordinator.compareHistory(item, version: version, includePersonal: include)
            guard selection == item.commit, selectedVersion == version.key else { return }
            preview = .init(item: item, version: version, comparison: result, includePersonal: include)
        }
    }
}

private struct HistoryRestoreSheet: View {
    let info: HistoryComparison
    let model: CloudModel
    let action: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    private var blocked: String? {
        if model.binding?.confirmedCommit != info.item.expectedHead {
            return "同步版本已经改变，请关闭后重新预览。"
        }
        if model.summary?.pending.isEmpty == false {
            return "本机仍有未上传的修改。请先同步，再重新对照这个版本。"
        }
        if info.comparison.base.isEmpty { return "内容一致，无需恢复。" }
        return CloudReviewInfo.blocked(model.summary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: info.version.path).font(.headline).lineLimit(2).textSelection(.enabled)
            if info.version.kind == "attachment" {
                let sides: [(VaultVersionSide, String)] =
                    info.version.current == nil
                    ? [(.remote, "历史版本")] : [(.local, "当前版本"), (.remote, "历史版本")]
                CloudReviewOriginalMenu(model: model, choices: sides, identifier: "cloud.history.original") {
                    side in
                    try await model.coordinator().previewHistoryOriginal(
                        info.item, version: info.version, historical: side == .remote)
                }
            }
            CloudReviewComparison(comparison: info.comparison, history: true)
            let total = info.comparison.base.split(separator: "\n").count
            if let blocked {
                CloudReviewNote(text: blocked, warning: true)
            } else {
                let note = info.includePersonal ? "包括已开启同步的关联私人记录。" : ""
                Text("将更改 \(total) 个文件。\(note)恢复会创建新提交，之前的版本仍可查看。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("恢复这个版本…") { confirming = true }
                    .buttonStyle(.borderedProminent).disabled(model.busy || blocked != nil)
                    .accessibilityIdentifier("cloud.history.restore")
                    .confirmationDialog("确认恢复所选内容？", isPresented: $confirming, titleVisibility: .visible) {
                        Button("确认恢复") {
                            dismiss(); action()
                        }
                        .accessibilityIdentifier("cloud.history.restore.confirm")
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("请先核对变更清单。所选内容将替换当前版本，并作为新修改同步到 GitHub。")
                    }
            }
        }
        .padding(18)
        .frame(minWidth: 580, idealWidth: 760, minHeight: 400, idealHeight: 540)
    }
}
