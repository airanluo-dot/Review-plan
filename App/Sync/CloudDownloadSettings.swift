import AppKit
import StudyStore
import SwiftUI

struct CloudDownloadSettings: View {
    let model: CloudModel?
    var session: Session? = nil
    var navigate: ((CloudPage) -> Void)? = nil
    var monitoringOnly = false
    @State private var previousConnection = false
    @State private var value = DownloadPreferences.current
    @State private var delayed: Task<Void, Never>?
    @State private var unsavedSettings = false
    @State private var history: DownloadHistoryPage?
    @State private var limit = 50
    @State private var problem: String?
    @State private var link: DownloadLinkRequest?
    @State private var cancelJob: DownloadJob?

    private var canSeeEarlier: Bool {
        guard let model else { return false }
        return !monitoringOnly && model.binding != nil && model.canUseAccount
            && model.downloadOwner != model.unboundDownloadOwner
    }
    private var owner: DownloadOwner {
        guard let model else { return .local(profile: LibraryLocation.profile) }
        return previousConnection && canSeeEarlier ? model.unboundDownloadOwner : model.downloadOwner
    }
    private var rows: [DownloadJob] { history?.entries ?? [] }
    private var pending: Int { rows.filter { !$0.state.terminal }.count }

    var body: some View {
        Form {
            Section {
                HStack {
                    if !monitoringOnly {
                        Button("从链接下载资料…", systemImage: "link.badge.plus") {
                            link = .init(owner: owner)
                        }
                        .disabled(previousConnection && canSeeEarlier)
                        .accessibilityIdentifier("cloud.download.link")
                    } else {
                        Text("可单独控制当前资料库的下载任务。").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if pending > 0 { Text("\(pending) 个未完成").foregroundStyle(.secondary) }
                }
                if let problem {
                    HStack {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer()
                        Button("关闭提示", systemImage: "xmark") { self.problem = nil }
                            .buttonStyle(.borderless).labelStyle(.iconOnly)
                    }
                }
            }
            Section {
                Stepper("同时下载 \(value.files) 个文件", value: $value.files, in: 1...3)
                    .accessibilityIdentifier("cloud.download.files")
                Toggle("自动调整连接数", isOn: $value.automatic)
                    .accessibilityIdentifier("cloud.download.automatic")
                if !value.automatic {
                    numeric("连接上限", value: $value.connections, range: 1...256, unit: "个")
                }
                numeric("速度上限", value: $value.speedMiB, range: 0...1024, unit: "MiB/s")
            } header: {
                Text("这台 Mac 的下载偏好")
            } footer: {
                Text("速度设为 0 表示不限速。服务器支持分段时会按文件大小和传输情况调整并发。GitHub 的请求额度和账户限制始终生效。")
            }
            if !monitoringOnly && !(previousConnection && canSeeEarlier) {
                DownloadLocationControls(model: model, owner: owner).id(owner)
            }
            Section {
                if canSeeEarlier {
                    Picker("任务范围", selection: $previousConnection) {
                        Text("当前连接").tag(false)
                        Text("连接前的下载").tag(true)
                    }.pickerStyle(.segmented).accessibilityIdentifier("cloud.download.scope")
                }
                if history == nil {
                    ProgressView().controlSize(.small)
                } else if rows.isEmpty {
                    Text("还没有下载记录。").foregroundStyle(.secondary)
                }
                if let count = history?.damaged, count > 0 {
                    Label("\(count) 条记录无法读取，已保留原记录。", systemImage: "exclamationmark.triangle")
                }
                if let pending = history?.cleanupCount, pending > 0 {
                    HStack {
                        Text("有 \(pending) 个任务的临时文件或钥匙串记录等待清理。").foregroundStyle(.secondary)
                        Spacer()
                        Button("重新检查") { Task { await PublicDownloads.shared.retryCleanup(owner) } }
                    }
                }
                ForEach(rows) { row in
                    downloadRow(row)
                }
                HStack {
                    if history?.hasMore == true {
                        Button("更多记录") { limit += 50 }
                            .accessibilityIdentifier("cloud.download.more")
                    }
                    if !monitoringOnly && !previousConnection {
                        if let model, model.busy {
                            Button("停止本次传输") { model.cancel() }
                        } else if let model, model.binding != nil {
                            Button("继续同步") { model.synchronize() }
                                .disabled(model.binding?.paused == true || !model.canUseAccount)
                        }
                    }
                    Spacer()
                    Button("清除完成记录") {
                        let context = owner
                        run { try await DownloadHistory.shared.clearFinished(owner: context) }
                    }
                    .disabled(!rows.contains(where: \.state.terminal))
                    .accessibilityIdentifier("cloud.download.clear")
                }
            } header: {
                Text(model == nil ? "本机链接下载记录" : "当前资料库的下载记录")
            } footer: {
                Text("清除记录会保留已下载的文件、未完成的任务和待同步修改。服务器不支持分段时，继续下载会从头开始。")
            }
        }
        .formStyle(.grouped)
        .sheet(item: $link) { request in DownloadLinkSheet(request: request, model: model) }
        .confirmationDialog(
            "取消下载？",
            isPresented: Binding(
                get: { cancelJob != nil }, set: { if !$0 { cancelJob = nil } }
            ), presenting: cancelJob
        ) { job in
            Button("取消下载", role: .destructive) {
                let context = owner
                run {
                    if job.kind == .link {
                        try await PublicDownloads.shared.cancel(job.id, owner: context)
                    } else {
                        try await DownloadHistory.shared.cancel(job.id, owner: context)
                    }
                }
            }
            Button("继续保留", role: .cancel) {}
        } message: { job in
            Text(job.kind == .link ? "将清理本次未完成的下载。已有文件会保留。" : "本次传输会停止。下一次同步仍会核对所需的原件。")
        }
        .onChange(of: value) { _, next in
            delayed?.cancel()
            unsavedSettings = true
            delayed = Task {
                do {
                    try await Task.sleep(for: .milliseconds(400))
                    try await DownloadPreferences.save(next)
                    if value == next { unsavedSettings = false }
                } catch is CancellationError {} catch { problem = error.localizedDescription }
            }
        }
        .onDisappear {
            delayed?.cancel()
            if unsavedSettings {
                let final = value
                Task { try? await DownloadPreferences.save(final) }
            }
        }
        .onChange(of: model?.downloadOwner) { _, _ in
            previousConnection = false; problem = nil
        }
        .task(id: owner) {
            let context = owner
            history = nil
            link = nil
            cancelJob = nil
            limit = 50
            await PublicDownloads.shared.retryCleanup(context)
            while !Task.isCancelled {
                do {
                    let next = try await DownloadHistory.shared.page(owner: context, limit: limit)
                    guard !Task.isCancelled, owner == context else { return }
                    history = next
                    try await Task.sleep(for: .milliseconds(next.live.isEmpty ? 850 : 350))
                } catch is CancellationError { return } catch {
                    problem = DownloadJobError.storage.localizedDescription; return
                }
            }
        }
    }

    @ViewBuilder private func downloadRow(_ job: DownloadJob) -> some View {
        let active = history?.live.contains(job.id) == true
        let context = owner
        let title = name(of: job)
        let symbol = job.kind == .link ? "arrow.down.doc" : (job.kind == .lfs ? "shippingbox" : "doc")
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: symbol)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(stage(job, active: active)).foregroundStyle(.secondary)
            }
            if !job.state.terminal, job.state != .failed, job.state != .interrupted {
                if let total = job.metrics.total, total > 0 {
                    ProgressView(value: Double(min(total, job.metrics.received)), total: Double(total))
                        .accessibilityLabel("下载进度")
                } else if active {
                    ProgressView().controlSize(.small)
                }
            }
            HStack {
                Text(cloudBytes(job.metrics.received) + (job.metrics.total.map { " / " + cloudBytes($0) } ?? ""))
                if active, job.state == .running {
                    Text(
                        "\(cloudBytes(Int64(job.metrics.bytesPerSecond)))/秒 · \(job.metrics.activeConnections) 个连接")
                } else {
                    Text(job.updated.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 7) {
                    if job.canReveal {
                        Button("在访达中显示") {
                            run {
                                try await PublicDownloads.shared.reveal(job.id, owner: context) { url in
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                        }
                        .accessibilityIdentifier("cloud.download.reveal")
                    }
                    if job.state.terminal {
                        Button("移除记录", systemImage: "xmark.circle") {
                            run { try await DownloadHistory.shared.clearFinished(owner: context, id: job.id) }
                        }.labelStyle(.iconOnly)
                    } else {
                        if active, job.state == .running || job.state == .queued {
                            Button("暂停") { run { try await DownloadHistory.shared.pause(job.id, owner: context) } }
                                .accessibilityIdentifier("cloud.download.pause")
                        } else if job.state != .publishing || !active {
                            if job.kind == .link
                                && ((job.state == .failed && !active)
                                    || job.state == .paused || job.state == .interrupted)
                            {
                                Button("更新链接…") { link = .init(owner: context, existing: job) }
                                    .accessibilityIdentifier("cloud.download.replaceLink")
                            }
                            Button(resumeTitle(job, active: active)) { resume(job, context: context) }
                                .disabled(monitoringOnly && !active && job.kind != .link)
                                .accessibilityIdentifier("cloud.download.resume")
                        }
                        Button("取消下载", systemImage: "xmark.circle") { cancelJob = job }
                            .labelStyle(.iconOnly).disabled(job.state == .publishing)
                            .accessibilityIdentifier("cloud.download.cancel")
                    }
                }
                .controlSize(.small).buttonStyle(.bordered)
            }.font(.callout).monospacedDigit()
            if job.remembersLink {
                HStack {
                    Label("已用本机钥匙串记住链接", systemImage: "key").foregroundStyle(.secondary)
                    Spacer()
                    Button("不再记住") { run { try await PublicDownloads.shared.forgetLink(job.id, owner: context) } }
                        .accessibilityIdentifier("cloud.download.forgetLink")
                }.font(.callout).controlSize(.small)
            }
            if let issue = job.problem {
                Text(issue).foregroundStyle(.secondary).font(.callout).textSelection(.enabled)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cloud.download.row.\(job.id)")
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        problem = nil
        Task {
            do { try await action() } catch is CancellationError {} catch {
                problem =
                    (error as? DownloadJobError)?.localizedDescription
                    ?? DownloadJobError.storage.localizedDescription
            }
        }
    }

    private func name(of job: DownloadJob) -> String {
        if let name = job.outputName { return name }
        if let id = job.originalID, job.purpose == .original,
            let asset = model?.summary?.assets.first(where: { $0.id == id && job.matches($0) })
        {
            return (asset.path as NSString).lastPathComponent
        }
        switch job.purpose {
        case .original: return job.kind == .lfs ? "Git LFS 原件" : "课次附件"
        case .synchronization: return "同步资料"
        case .preview: return "连接预览"
        case .inbox: return "收件箱原件"
        case .history: return "历史版本"
        case .conflict: return "冲突原件"
        case .trash: return "回收站原件"
        case .readOnly: return "只读来源"
        case .link: return "链接下载"
        }
    }

    private func resumeTitle(_ job: DownloadJob, active: Bool) -> String {
        if !active {
            switch job.purpose {
            case .readOnly, .inbox, .conflict, .history, .preview: return "回到来源…"
            default: break
            }
        }
        return job.state == .failed ? "重试" : "继续"
    }

    private func resume(_ job: DownloadJob, context: DownloadOwner) {
        run {
            if job.kind == .link {
                do {
                    try await PublicDownloads.shared.resume(
                        job.id, owner: context,
                        policy: .reviewPlan(model, owner: context))
                } catch DownloadJobError
                    .missingLink
                { link = .init(owner: context, existing: job) } catch DownloadJobError.chooseAgain {
                    link = .init(owner: context, existing: job, needsFolder: true)
                }
                return
            }
            guard owner == context else { throw CancellationError() }
            if try await DownloadHistory.shared.resumeIfActive(job.id, owner: context) { return }
            guard let model, !model.busy, !monitoringOnly else { throw DownloadJobError.busy }
            guard owner == context else { throw CancellationError() }
            switch job.purpose {
            case .link: return
            case .readOnly, .inbox, .history, .conflict, .preview:
                try await DownloadHistory.shared.allowRetryFromSource(job.id, owner: context)
                guard owner == context else { throw CancellationError() }
                switch job.purpose {
                case .readOnly:
                    if let session { session.panel = .github } else { problem = "请在原资料库中重新检查只读来源。" }
                case .inbox: navigate?(.inbox)
                case .history: navigate?(.history)
                case .conflict: navigate?(.conflicts)
                default: navigate?(.connect)
                }
                if job.purpose != .readOnly {
                    model.feedback = "请重新选择要读取的版本。仅复用与它完全匹配的已验证数据。"
                }
            case .original, .trash, .synchronization:
                guard model.binding?.paused == false, model.canUseAccount, model.downloadOwner == context else {
                    problem = "请先恢复此资料库的连接，再继续下载。"
                    return
                }
                if job.purpose == .original {
                    guard let id = job.originalID,
                        let asset = model.summary?.assets.first(where: {
                            $0.id == id && job.matches($0) && !$0.isLocal
                        })
                    else {
                        problem = "原件版本已变化或已经在本机。请到“附件与空间”查看。"
                        return
                    }
                    model.run("继续下载原件") { service in
                        _ = try await DownloadPurpose.$retryID.withValue(job.id) {
                            try await service.hydrate(asset.id)
                        }
                    }
                } else if job.purpose == .trash {
                    guard let id = job.originalID else { problem = "请从回收站重新选择原件。"; return }
                    model.run("取回历史原件") { service in
                        try await DownloadPurpose.$retryID.withValue(job.id) {
                            try await service.materializeTrash([id])
                        }
                        model.feedback = "原件已取回。请在回收站选择是否恢复。"
                    }
                } else {
                    DownloadPurpose.$retryID.withValue(job.id) { model.synchronize() }
                }
            }
        }
    }

    private func numeric(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, unit: String) -> some View {
        LabeledContent(title) {
            Slider(
                value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) }),
                in: Double(range.lowerBound)...Double(range.upperBound), step: 1
            )
            .frame(maxWidth: 205).accessibilityLabel(title)
            TextField(
                title,
                value: Binding(
                    get: { value.wrappedValue },
                    set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                format: .number.grouping(.never)
            )
            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 59)
            Stepper(title, value: value, in: range).labelsHidden()
            Text(unit).foregroundStyle(.secondary).frame(minWidth: 40, alignment: .leading)
        }
    }

    private func stage(_ job: DownloadJob, active: Bool) -> String {
        switch job.state {
        case .queued: return active ? "排队中" : "等待来源"
        case .completed: return "已完成"
        case .cancelled: return "已取消"
        case .paused: return "已暂停"
        case .interrupted: return "上次下载中断"
        case .failed: return "下载失败"
        case .publishing: return active ? "保存文件" : "等待核对输出"
        case .running: break
        }
        switch job.metrics.stage {
        case .checking: return "检查原件"
        case .queued, .waitingConnection: return "排队中"
        case .connecting, .probing: return "检查分段支持"
        case .transferring: return "下载中"
        case .retryWaiting: return "等待第 \(job.metrics.attempt) 次尝试"
        case .merging: return "合并分片"
        case .verifying: return "校验中"
        case .publishing: return "安装原件"
        case .completed: return "正在确认"
        }
    }
}
