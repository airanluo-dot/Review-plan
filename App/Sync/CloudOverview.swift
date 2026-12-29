import AppKit
import StudyStore
import SwiftUI

func cloudBytes(_ bytes: Int64) -> String {
    bytes == 0 ? "0 字节" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct CloudOverview: View {
    let session: Session
    let model: CloudModel
    @Binding var page: CloudPage
    @State private var disconnect = false
    @State private var reading = [UUID: [UUID: ReadingPosition]]()
    @State private var inspectQueue = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: model.icon).font(.largeTitle).foregroundStyle(.tint)
                        .frame(width: 44).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.label).font(.title3.weight(.semibold))
                            .accessibilityIdentifier("cloud.current.status")
                        if let binding = model.binding {
                            Text(binding.repository.fullName + "  ·  " + binding.key.branch)
                                .foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if let binding = model.binding {
                        if binding.paused || binding.disconnected {
                            Button(binding.disconnected ? "重新连接" : "继续同步") { model.resume() }
                                .accessibilityIdentifier("cloud.resume").disabled(model.busy)
                        } else {
                            Button(model.busy ? "完成后再同步" : "立即同步") { model.synchronize() }
                                .accessibilityIdentifier("cloud.sync.now").disabled(!model.canRequestSync)
                        }
                    } else {
                        Button("连接仓库…") { page = .connect }.accessibilityIdentifier("cloud.go.connect")
                    }
                }.buttonStyle(.borderedProminent)
                if let binding = model.binding {
                    LabeledContent(
                        "仓库",
                        value: (binding.repository.isPrivate ? "私有" : "公开")
                            + (binding.repository.canWrite ? " · 可读写" : " · 只读"))
                    LabeledContent("云端已确认版本") {
                        Text(binding.confirmedCommit.map { String($0.prefix(12)) } ?? "尚未确认")
                            .monospaced().textSelection(.enabled)
                    }
                    if let last = binding.lastSync {
                        LabeledContent("上次完整同步", value: last.formatted(date: .abbreviated, time: .standard))
                    }
                    if let deadline = binding.retryAfter, deadline > Date() {
                        LabeledContent("最早重试时间", value: deadline.formatted(date: .abbreviated, time: .standard))
                    }
                    if !model.busy, model.online, let date = model.nextAutomaticCheck {
                        LabeledContent("下次自动检查") {
                            Text(date, style: .relative).monospacedDigit()
                                .help(date.formatted(date: .abbreviated, time: .standard))
                        }
                    } else if !model.online, binding.options.automatic, !binding.paused, !binding.disconnected {
                        Text("联网后会重新核对 GitHub 版本。未确认的更改与下载进度保留在本机。")
                            .foregroundStyle(.secondary)
                    }
                    if session.learningRevision != nil {
                        Text("数学、英语、学业和课堂的私人工作区只保存在本机。跨设备迁移请使用完整私人备份。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if !model.canUseAccount {
                        Button("检查原账号与授权…") { page = .account }
                        Text("请使用 GitHub 用户编号 \(binding.key.userID) 的账号。其他账号不会接管本库的修改。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button("GitHub 账号与安装范围…") { page = .account }
                    Button("管理本机资料库…") { page = .locations }
                }
            }
            if let binding = model.binding, let summary = model.summary {
                queue(summary)
                OfflineAvailability(model: model, session: session, summary: summary)
                settings(binding)
                if binding.personal.reading {
                    Section("从其他设备续读") {
                        if reading.isEmpty { Text("当前没有其他设备的阅读记录。").foregroundStyle(.secondary) }
                        ForEach(Array(reading.keys).sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) {
                            device in
                            ForEach(Array(reading[device]?.values ?? [:].values), id: \.lesson) { value in
                                if let lesson = session.catalog?.lessons.first(where: { $0.id == value.lesson }) {
                                    Button("\(lesson.title) · 设备 \(device.uuidString.prefix(6))") {
                                        session.panel = nil
                                        session.scope = .all
                                        session.select([value.lesson])
                                        if let module = value.module { session.selectModule(module) }
                                        if let block = value.block { session.showBlock(block) }
                                        session.anchor = value.anchor ?? value.block
                                        session.anchorFraction = value.fraction
                                        session.scrollRequest = UUID()
                                        session.remember()
                                    }
                                }
                            }
                        }
                    }.task { reading = (try? await model.library.cloudReadingPositions()) ?? [:] }
                }
                Section {
                    Button("重新预览合并与同步范围…") { page = .connect }
                        .disabled(model.busy)
                    if !binding.disconnected {
                        Button("断开此资料库…", role: .destructive) { disconnect = true }
                            .accessibilityIdentifier("cloud.disconnect")
                            .confirmationDialog("断开这个资料库？", isPresented: $disconnect, titleVisibility: .visible) {
                                Button("保留本机资料并断开", role: .destructive) { model.pause(disconnect: true) }
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text("本机原件、学习记录和未上传的修改都会保留。尚未下载的原件需要重新连接才能取得。GitHub 历史不会改变。")
                            }
                    }
                }
            }
            let others = CloudCenter.shared.models.values.filter { $0 !== model && $0.binding != nil }
            if !others.isEmpty {
                Section("其他已连接的资料库") {
                    ForEach(
                        Array(others).sorted { $0.access.location.displayName < $1.access.location.displayName },
                        id: \.access.location.id
                    ) { other in
                        HStack {
                            Label(other.access.location.displayName, systemImage: other.icon)
                            Spacer()
                            Text(other.label).foregroundStyle(.secondary)
                            Button("打开") {
                                let target = other.access.location
                                session.perform("切换资料库") { try await session.switchTo(target) }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $inspectQueue) { CloudQueueDetails(model: model) }
    }

    private func settings(_ binding: CloudBinding) -> some View {
        Section {
            option("自动同步", \.automatic, binding)
            if model.supportsEvents { option("接收此库的更新提示", \.events, binding) }
            if binding.options.automatic {
                LabeledContent("远端检查", value: model.eventConnected ? "在线提示与定期检查" : "定期检查")
                Text("前台停止编辑约 15 秒后安排同步，持续编辑时约每分钟一次。后台、省电与限流可能延后。完全退出后停止检查。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            LabeledContent("同步内容", value: scope(binding))
            if !binding.repository.isPrivate {
                Text("公开仓库只同步课程和附件。公开过的提交历史不能自动撤回。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !binding.paused && !binding.disconnected {
                Button("暂停同步") { model.pause() }.accessibilityIdentifier("cloud.pause")
            }
        } header: {
            Text("同步设置")
        }
    }

    private func option(_ title: String, _ key: WritableKeyPath<SyncOptions, Bool>, _ binding: CloudBinding)
        -> some View
    {
        Toggle(
            title,
            isOn: Binding(
                get: { binding.options[keyPath: key] },
                set: { enabled in
                    var next = binding.options
                    next[keyPath: key] = enabled
                    model.perform("保存设置") {
                        try await model.library.updateSyncOptions(next)
                        model.signal(.foreground)
                    }
                })
        ).disabled(model.busy)
    }

    private func scope(_ binding: CloudBinding) -> String {
        var list = ["课程和附件"]
        if binding.personal.progress { list.append("备注、收藏、掌握状态与复习记录") }
        if binding.personal.boards { list.append("画布") }
        if binding.personal.times { list.append("个人时间") }
        if binding.personal.reading { list.append("续读位置") }
        return list.joined(separator: "、")
    }

    private func queue(_ summary: CloudSummary) -> some View {
        Section("传输与待处理项") {
            HStack {
                Text("等待上传")
                Spacer()
                Text(
                    summary.pending.isEmpty
                        ? (summary.hasPendingChanges ? "有待确认的操作" : "没有待传修改")
                        : "\(summary.pending.count) 项修改 · 约 \(cloudBytes(summary.pendingSize))"
                )
                .foregroundStyle(.secondary).monospacedDigit()
                Button("查看队列…") { inspectQueue = true }.accessibilityIdentifier("cloud.queue")
            }
            if let review = summary.publication {
                Text(review.summary).foregroundStyle(.secondary)
            }
            if summary.pendingOperation && !summary.pendingBatch {
                Button("取消尚未发布的整理或恢复选择") {
                    model.run("取消选择") { try $0.cancelPendingChoice() }
                }
            }
            if !summary.conflicts.isEmpty {
                Button("对照 \(summary.conflicts.count) 处冲突…") { page = .conflicts }
            }
            HStack {
                Text("附件")
                Spacer()
                let waiting = summary.assets.filter { !$0.isLocal }
                Text("\(waiting.count) 份未下载 · \(summary.failedCount) 份需检查").foregroundStyle(.secondary)
                Button("管理…") { page = .assets }
            }
            if !summary.inbox.isEmpty || !summary.claims.isEmpty {
                Button("整理云端收件箱…") { page = .inbox }
            }
        }
    }
}

private struct CloudQueueDetails: View {
    let model: CloudModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("同步队列").font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            List {
                if let summary = model.summary {
                    if let review = summary.publication {
                        Section("上一次同步") { CloudPublicationView(model: model, review: review) }
                    }
                    Section("待上传") {
                        if summary.pending.isEmpty { Text("没有待上传的修改").foregroundStyle(.secondary) }
                        ForEach(summary.pending) { item in
                            DisclosureGroup {
                                ForEach(Array(item.entries.enumerated()), id: \.offset) { _, entry in
                                    HStack {
                                        Text(entry.path.hasPrefix("private/") ? "个人学习记录" : entry.path)
                                            .textSelection(.enabled).lineLimit(3)
                                        Spacer()
                                        if entry.after == nil {
                                            Text("移除")
                                        } else if !entry.path.hasPrefix("private/") {
                                            Text(cloudBytes(entry.size))
                                        }
                                    }.foregroundStyle(.secondary)
                                }
                            } label: {
                                Text(
                                    "\(item.date.formatted(date: .abbreviated, time: .standard)) · \(item.entries.count) 个文件"
                                )
                            }
                        }
                    }
                    Section("尚未下载或需检查") {
                        ForEach(summary.assets.filter { !$0.isLocal || $0.error != nil }) { item in
                            LabeledContent(item.path, value: item.error ?? cloudBytes(item.size))
                        }
                    }
                }
            }
        }.padding(20).frame(width: 610, height: 420)
    }
}
