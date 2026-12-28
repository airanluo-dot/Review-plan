import AppKit
import StudyStore
import SwiftUI

/// A user selecting an arbitrary point from the history first sees the inverse.
/// Cmd-Z remains a single gesture for the current window's own last edit.
struct RecoveryHistory: View {
    let session: Session
    let points: [RestorePoint]
    @State private var checking: RestorePoint?
    @State private var plan: UndoPlan?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let plan {
                RecoveryImpact(plan: plan)
                HStack {
                    Button("返回恢复点") { self.plan = nil }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("确认撤销", role: plan.files.contains { $0.action == .remove } ? .destructive : nil) {
                        session.panel = nil
                        session.change("恢复中") { try await $0.undo(plan) }
                    }
                    .disabled(!session.writable)
                    .accessibilityIdentifier("history.apply")
                }
            } else {
                Label("恢复点", systemImage: "clock.arrow.circlepath")
                    .font(.title2.bold())
                Text("选择一条记录，先查看会改动哪些文件。若文件已有新版本，请从最近的操作开始核对。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                List(points) { point in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(point.rolledBack == true ? "已回滚 · " + point.title : point.title)
                                .lineLimit(2).help(point.title)
                            Text(point.date.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("查看文件") {
                            if let library = session.library {
                                NSWorkspace.shared.selectFile(
                                    nil,
                                    inFileViewerRootedAtPath:
                                        library.home.appendingPathComponent("history/\(point.id)").path)
                            }
                        }
                        Button("查看影响…") {
                            failure = nil
                            checking = point
                        }
                        .disabled(point.rolledBack == true || !session.writable || checking != nil)
                        .accessibilityIdentifier("history.preview." + point.id.uuidString)
                    }.padding(.vertical, 4)
                }
                .overlay { if points.isEmpty { Text("还没有恢复点").foregroundStyle(.secondary) } }
                if let failure {
                    Text(failure).textSelection(.enabled).foregroundStyle(.red)
                        .lineLimit(3).help(failure).accessibilityIdentifier("history.failure")
                }
                HStack {
                    if checking != nil {
                        ProgressView().controlSize(.small)
                        Text("正在核对文件版本…").font(.callout).foregroundStyle(.secondary)
                        Button("取消核对") { checking = nil }
                    }
                    Spacer()
                    Button("完成") { session.panel = nil }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22).frame(width: 610, height: 490)
        .task(id: checking?.id) {
            guard let point = checking, let library = session.library else { return }
            defer { if !Task.isCancelled, checking?.id == point.id { checking = nil } }
            do {
                let preview = try await library.previewUndo(point)
                guard !Task.isCancelled, checking?.id == point.id, session.library === library else { return }
                plan = preview
            } catch {
                guard !Task.isCancelled, checking?.id == point.id else { return }
                failure = error.localizedDescription
            }
        }
    }
}

struct RecoveryImpact: View {
    let plan: UndoPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("撤销前核对", systemImage: "arrow.uturn.backward.circle")
                .font(.title2.bold())
            Text(plan.point.title).font(.headline).lineLimit(2).help(plan.point.title)
            Text(plan.point.date.formatted()).foregroundStyle(.secondary)
            if plan.willQueue, let target = plan.destination {
                VStack(alignment: .leading, spacing: 5) {
                    Label(
                        target.repository + "  ·  " + target.branch,
                        systemImage: target.isPublic ? "globe" : "lock.icloud"
                    )
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                    .help(target.repository + "  ·  " + target.branch)
                    Text(destinationMessage(target))
                        .fixedSize(horizontal: false, vertical: true)
                    if plan.personalWillQueue {
                        Text("包含已选的私人学习记录。").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(
                    (target.isPublic ? Color.orange : Color.accentColor).opacity(0.11),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .accessibilityIdentifier("history.destination")
            } else {
                Label("这次撤销只改动本机记录。", systemImage: "internaldrive")
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if !personalSummary.isEmpty {
                        Text(personalSummary).fixedSize(horizontal: false, vertical: true)
                    }
                    if plan.retainedReviewCount > 0 {
                        Text("保留现有的 \(plan.retainedReviewCount) 条复习记录。")
                            .foregroundStyle(.secondary)
                    }
                    if !plan.files.isEmpty {
                        Text(fileSummary).font(.headline)
                            .accessibilityIdentifier("history.counts")
                        ForEach(plan.files) { item in
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.action.label).font(.callout.weight(.medium))
                                    .foregroundStyle(item.action == .remove ? Color.red : Color.primary)
                                    .frame(width: 56, alignment: .leading)
                                Text(item.path).lineLimit(2).truncationMode(.middle)
                                    .textSelection(.enabled).help(item.path)
                                Spacer()
                                if item.referenceOnly { Text("附件记录").font(.caption).foregroundStyle(.secondary) }
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("确认时会再次核对版本。发生冲突时，现有文件会保留。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.impact")
    }

    private func destinationMessage(_ destination: UndoPlan.Destination) -> String {
        let prefix = destination.isPublic ? "公开仓库。" : ""
        let effect = "撤销会形成一条新修改，发布后会影响其他设备。"
        if destination.disconnected { return prefix + effect + "当前已断开，修改会留在待传列表里。" }
        if destination.paused { return prefix + effect + "当前已暂停同步。" }
        if !destination.writable { return prefix + effect + "当前缺少写入权限，修改会留在本机。" }
        if destination.automatic { return prefix + "已开启自动同步。撤销会作为新修改发布到仓库，影响其他设备。" }
        return prefix + effect + "下次手动同步时发布。"
    }

    private var fileSummary: String {
        let actions: [UndoPlan.File.Action] = [.add, .replace, .remove, .changeTime]
        return actions.compactMap { action -> String? in
            let count = plan.files.lazy.filter { $0.action == action }.count
            return count > 0 ? "\(action.label) \(count) 项" : nil
        }.joined(separator: "　")
    }

    private var personalSummary: String {
        var items = [String]()
        if plan.progressCount > 0 { items.append("学习进度 \(plan.progressCount) 项") }
        if plan.boardCount > 0 { items.append("画布 \(plan.boardCount) 张") }
        if plan.timeCount > 0 { items.append("个人时间 \(plan.timeCount) 项") }
        if plan.positionCount > 0 { items.append("续读位置 \(plan.positionCount) 项") }
        if plan.updatesTrash { items.append("回收站内容") }
        if plan.updatesLocalState { items.append("本机导入或阅读记录") }
        return items.isEmpty ? "" : "同时更新 " + items.joined(separator: "、")
    }
}

private extension UndoPlan.File.Action {
    var label: String {
        switch self {
        case .add: "恢复"
        case .replace: "替换"
        case .remove: "移除"
        case .changeTime: "改时间"
        }
    }
}
