import StudyStore
import SwiftUI

struct CloudConnector: View {
    let session: Session
    let model: CloudModel
    @Binding var page: CloudPage
    @State private var directory: CloudDirectory?
    @State private var selected: GitHubVaultRepository?
    @State private var branch = ""
    @State private var name = ""
    @State private var createPrivate = true
    @State private var publicWarning = false
    @State private var preview: CloudPreview?
    @State private var options = SyncOptions()
    @State private var confirmPublic = false
    @State private var confirmDuplicate = false
    @State private var creating = false
    @State private var unfinished = [IncompleteCreation]()
    @State private var forgetting: IncompleteCreation?

    private struct SelectionContext: Equatable {
        let sessionID: String?
        let credentialContext: String?
        let connectedLibrary: UUID?
        let authorized: Bool
    }

    private struct LoadRequest: Equatable {
        let context: SelectionContext
        let busy: Bool
    }

    private var selectionContext: SelectionContext {
        .init(
            sessionID: model.account?.sessionID, credentialContext: model.account?.credentialContext,
            connectedLibrary: model.binding?.id, authorized: model.canUseAccount)
    }

    var body: some View {
        Group {
            if !model.canUseAccount {
                ContentUnavailableView {
                    Label("连接 GitHub", systemImage: "person.crop.circle.badge.plus")
                } description: {
                    Text(
                        model.configured
                            ? "先在系统浏览器中登录资料库所属的 GitHub 账号，再选择允许访问的仓库。"
                            : "请先填写 GitHub App 和认证服务的公开配置。本机编辑与保存不受影响。")
                } actions: {
                    Button(model.configured ? "前往登录" : "设置 GitHub 账号") { page = .account }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("cloud.connector.account")
                }
            } else if let preview {
                CloudFirstReview(
                    value: preview, libraryName: session.access?.location.displayName ?? "",
                    publicAccepted: $confirmPublic, duplicateAccepted: $confirmDuplicate,
                    busy: model.busy, back: { self.preview = nil },
                    confirm: { rebuild in
                        model.run(preview.rechecking ? "正在核对同步范围" : "正在建立连接并核对首次合并") { coordinator in
                            let status = try await model.confirmConnection(
                                preview, using: coordinator, confirmPublic: confirmPublic,
                                confirmDuplicate: confirmDuplicate, confirmNewBaseline: rebuild,
                                connected: { page = .status })
                            if !status.conflicts.isEmpty { page = .conflicts }
                        }
                    })
            } else {
                Form {
                    if let binding = model.binding {
                        Section("当前连接") {
                            LabeledContent("仓库", value: binding.repository.fullName)
                            LabeledContent("固定分支", value: binding.key.branch)
                            Button("用新的本机资料库连接其他仓库…") { page = .locations }
                        }
                        Section {
                            Text("调整共享范围会保留已核对的课程版本。若分支历史已改变，需要另外确认。未完成的操作可以先预览。")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Section {
                            Picker("连接方式", selection: $creating) {
                                Text("选择已有仓库").tag(false)
                                Text("新建仓库").tag(true)
                            }.pickerStyle(.segmented)
                        }
                        if !unfinished.isEmpty { attempts }
                        if creating { creation } else { discovery }
                    }
                    if let repo = selected, !creating { review(repo) }
                }
                .formStyle(.grouped)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let selected, !creating {
                        VStack(spacing: 0) {
                            Divider()
                            HStack {
                                Text(selected.fullName).lineLimit(1).truncationMode(.middle).foregroundStyle(
                                    .secondary)
                                Spacer()
                                previewButton(selected)
                            }.padding(.vertical, 11).padding(.horizontal, 20)
                        }.background(.bar)
                    }
                }
                .disabled(model.busy)
            }
        }
        .task(id: LoadRequest(context: selectionContext, busy: model.busy)) {
            let context = selectionContext
            guard context.authorized, !model.busy, model.binding == nil else { return }
            do {
                let attempts = try await model.coordinator().unfinishedCreations()
                try Task.checkCancellation()
                guard selectionContext == context else { return }
                unfinished = attempts
            } catch is CancellationError {} catch {
                if !Task.isCancelled && selectionContext == context { model.problem = error.localizedDescription }
            }
        }
        .onChange(of: selectionContext, initial: true) { _, current in
            preview = nil
            directory = nil
            unfinished = []
            selected = nil
            forgetting = nil
            creating = false
            name = ""
            branch = ""
            createPrivate = true
            publicWarning = false
            confirmPublic = false
            confirmDuplicate = false
            if current.authorized, let binding = model.binding {
                select(binding.repository)
                branch = binding.key.branch
                options = binding.options
            }
        }
    }

    private var discovery: some View {
        Section {
            HStack {
                Text(model.account.map { "@\($0.login)" } ?? "GitHub 账号").font(.headline)
                Spacer()
                Button(directory == nil ? "查找已授权的资料库" : "刷新列表") {
                    model.run("正在核对安装范围与资料库格式") { service in
                        let context = selectionContext
                        let next = try await service.discover()
                        try Task.checkCancellation()
                        guard selectionContext == context else { throw CancellationError() }
                        directory = next
                        selected = nil
                    }
                }.accessibilityIdentifier("cloud.discover")
            }
            if let directory {
                if let explanation = authorizationMessage(directory) {
                    Text(explanation).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cloud.directory.authorization")
                    Button("安装或调整授权…") { page = .account }
                        .accessibilityIdentifier("cloud.directory.permissions")
                } else {
                    if directory.access == .noMatchingVault {
                        Text("此账号已授权仓库，但默认分支中未找到可用的 ReviewPlan 资料库。可检查其他分支或新建私有仓库。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(directory.repositories) { candidate in
                        let repo = candidate.repository
                        Button {
                            select(repo)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected?.id == repo.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(.tint).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(candidate.manifest?.displayName ?? repo.fullName).font(.headline)
                                    Text(repo.fullName + " · " + repo.defaultBranch)
                                        .font(.callout).foregroundStyle(.secondary)
                                    if let error = candidate.explanation {
                                        Text(error).foregroundStyle(.secondary).font(.caption)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                Text((repo.isPrivate ? "私有" : "公开") + (repo.canWrite ? " · 读写" : " · 只读"))
                                    .foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("cloud.repo.\(repo.id)")
                    }
                }
            }
        } header: {
            Text("授权仓库")
        } footer: {
            Text("只检查当前账号和 GitHub App 共同获准访问的仓库。普通内容目录仍可从“文件 → 检查资料更新”只读导入。")
        }
    }

    private func authorizationMessage(_ directory: CloudDirectory) -> String? {
        switch directory.access {
        case .notInstalled: return "GitHub 账号已登录，尚未安装 GitHub App。安装后请明确选择资料仓库。"
        case .suspended: return "GitHub App 当前已被暂停。请先在 GitHub 恢复安装，再刷新列表。"
        case .missingContentsPermission: return "应用尚未取得读取仓库内容的权限。请检查安装权限。"
        case .noAuthorizedRepositories: return "应用已安装，尚未授权可读取的仓库。请在 GitHub 选择资料仓库。"
        case .noMatchingVault, .available: return nil
        }
    }

    private var attempts: some View {
        Section {
            ForEach(unfinished) { item in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.request.name).font(.headline)
                        Text(
                            item.submittedManifest
                                ? "初始化已发出，等待核对"
                                : item.confirmedRepositoryID == nil ? "创建结果待核对" : "仓库已创建，等待初始化"
                        )
                        .font(.callout).foregroundStyle(.secondary)
                        Text(item.request.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("继续核对") {
                        name = item.request.name
                        createPrivate = item.request.isPrivate
                        create()
                    }.accessibilityIdentifier("cloud.create.resume")
                    Button("移除记录…") { forgetting = item }
                }
            }
        } header: {
            Text("上次创建未完成")
        } footer: {
            Text("核对会检查原账号、仓库标记和初始化版本。没有权限时，先在 GitHub 授权此仓库。")
        }
        .confirmationDialog(
            "仅移除这台 Mac 上的创建记录？",
            isPresented: Binding(
                get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), titleVisibility: .visible,
            presenting: forgetting
        ) { item in
            Button("移除本机记录", role: .destructive) {
                model.run("正在移除记录") { service in
                    try await service.forgetCreation(item)
                    unfinished = try await service.unfinishedCreations()
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("请先在 GitHub 核对 \(item.request.name)。移除记录不会删除远端仓库，如果仓库已经创建，此申请将不能再自动继续初始化。")
        }
    }

    private var creation: some View {
        Section {
            TextField("仓库名称", text: $name, prompt: Text("ReviewPlan-Study"))
                .accessibilityIdentifier("cloud.create.name")
            Picker("可见性", selection: $createPrivate) {
                Text("私有").tag(true)
                Text("公开 · 仅课程内容").tag(false)
            }
            if !createPrivate {
                Label("任何人都可以查看已上传的课程和附件，以及保存在提交历史中的版本。", systemImage: "globe")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(createPrivate ? "创建私有资料库" : "确认创建公开资料库…") {
                if createPrivate { create() } else { publicWarning = true }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("cloud.create")
            .disabled(name.isEmpty || name != name.trimmingCharacters(in: .whitespacesAndNewlines))
            .confirmationDialog("确认创建公开仓库？", isPresented: $publicWarning, titleVisibility: .visible) {
                Button("创建公开仓库") { create() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这个仓库对所有人可见。初始化只写入资料库格式，课程会在你预览确认后上传。")
            }
        } header: {
            Text("在个人 GitHub 账号下创建")
        } footer: {
            Text("先创建仓库并初始化资料库说明，再检查本机资料。若授权范围还未更新，调整授权后请用相同名称继续。")
        }
    }

    private func create() {
        model.run("创建并核对资料库") { service in
            let context = selectionContext
            let repo = try await service.create(name: name, isPrivate: createPrivate)
            try Task.checkCancellation()
            guard selectionContext == context else { throw CancellationError() }
            select(repo)
            creating = false
            model.feedback = "已创建 \(repo.fullName)。请核对上传范围。"
        }
    }

    private func select(_ repo: GitHubVaultRepository) {
        selected = repo
        branch = repo.defaultBranch
        options = SyncOptions(personal: repo.isPrivate ? .init() : .none)
        confirmPublic = false
        confirmDuplicate = false
    }

    private func previewButton(_ repository: GitHubVaultRepository) -> some View {
        Button("预览合并…") {
            model.run("读取固定版本并检查本机资料", initialPreview: model.binding == nil) { service in
                let context = selectionContext
                let discovered = directory?.repositories.compactMap { CloudVaultReference($0) } ?? []
                let active = CloudCenter.shared.models.values.compactMap(\.binding).map(CloudVaultReference.init)
                let saved = await Task.detached(priority: .userInitiated) {
                    LibraryLocation.saved.compactMap { CloudVaultReference.saved(in: $0.privateDirectory) }
                }.value
                try Task.checkCancellation()
                confirmDuplicate = false
                confirmPublic = false
                let value = try await service.preview(
                    repository, branch: branch, options: options,
                    resetBaseline: model.binding != nil, knownVaults: discovered + active + saved)
                try Task.checkCancellation()
                guard selectionContext == context else { throw CancellationError() }
                preview = value
            }
        }.buttonStyle(.borderedProminent).disabled(branch.isEmpty)
            .accessibilityIdentifier("cloud.preview")
    }

    private func review(_ repository: GitHubVaultRepository) -> some View {
        Section {
            LabeledContent("所选仓库", value: repository.fullName)
            TextField("同步分支", text: $branch).disabled(model.binding != nil)
                .accessibilityIdentifier("cloud.branch")
            if repository.isPrivate {
                Toggle("私人备注、收藏、掌握状态和复习记录", isOn: $options.personal.progress)
                Toggle("个人画布及其保留版本", isOn: $options.personal.boards)
                Toggle("个人指定时间", isOn: $options.personal.times)
                Toggle("按设备共享续读位置", isOn: $options.personal.reading)
            } else {
                Text("公开仓库不上传任何私人学习记录。").foregroundStyle(.secondary)
            }
            Toggle("自动同步", isOn: $options.automatic)
            Toggle("下载全部原件并保持离线", isOn: $options.keepOffline)
        } header: {
            Text("选择范围")
        } footer: {
            Text("同步已归类的课程和附件。未导入的散件留在本机。仓库已有的推送自动化可能随提交运行。")
        }
    }
}

struct CloudFirstReview: View {
    let value: CloudPreview
    let libraryName: String
    @Binding var publicAccepted: Bool
    @Binding var duplicateAccepted: Bool
    let busy: Bool
    let back: () -> Void
    let confirm: (Bool) -> Void
    @State private var confirmedRebuild = false
    @State private var selectedRemote = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(value.reviewOnly ? "核对两边的资料" : (value.rechecking ? "重新核对同步范围" : "确认首次合并"))
                .font(.title2.weight(.semibold))
            Text(libraryName + "  ↔  " + value.binding.repository.fullName + " · " + value.binding.key.branch)
                .textSelection(.enabled)
            Picker("查看清单", selection: $selectedRemote) {
                Text("本机 \(value.localLessons) 课次 · \(cloudBytes(value.localBytes))").tag(false)
                Text("GitHub \(value.remoteLessons) 课次 · \(cloudBytes(value.remoteBytes))").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            List {
                if value.reducingScope {
                    Section("停止共享的私人类别") {
                        Text("这些记录继续保存在本机。以前上传的记录和 Git 历史仍会保留在仓库里。")
                            .fixedSize(horizontal: false, vertical: true)
                        if value.excludedPendingCount > 0 {
                            Text("已有 \(value.excludedPendingCount) 条待传修改包含这些类别。确认后，这部分只留在本机。")
                                .accessibilityIdentifier("cloud.scope.excluded")
                        }
                    }
                }
                if !value.conflicts.isEmpty {
                    Section("\(value.conflicts.count) 处需要对照的修改") {
                        ForEach(value.conflicts) { conflict in
                            VStack(alignment: .leading) {
                                Text(conflict.localPath ?? conflict.remotePath ?? conflict.groupID)
                                Text(conflict.reason).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                let paths = selectedRemote ? value.remoteFiles : value.localFiles
                Section("文件 · \(paths.count)") {
                    if paths.isEmpty { Text("没有课程文件").foregroundStyle(.secondary) }
                    ForEach(paths, id: \.self) { Text($0).lineLimit(2).textSelection(.enabled) }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 9))
            Text(
                "预计新增上传 \(cloudBytes(value.uploadEstimate))。\(value.containsPrivateState ? "包含所选私人学习记录。" : "本次没有私人记录上传。")\(value.binding.options.keepOffline ? "将下载所有原件。" : "附件在打开时下载。")"
            )
            .fixedSize(horizontal: false, vertical: true)
            if value.reviewOnly {
                let reason = value.unfinishedPublication?.summary ?? "上一次整理或恢复仍需确认"
                Text(reason + "。本次只能预览。请先回到同步队列核对上一次操作。")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cloud.preview.readonly")
            } else if !value.binding.repository.canWrite {
                Text("此库只读。本机修改将保留并列入待传队列。").foregroundStyle(.secondary)
            }
            if value.needsNewBaseline && !value.reviewOnly {
                Toggle("历史或资料库布局已改变。我已核对两边的资料，同意重新建立共同版本。", isOn: $confirmedRebuild)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cloud.confirm.rebuild")
            }
            if !value.reviewOnly && !value.binding.repository.isPrivate {
                Toggle("我确认公开这些课程和附件，已了解历史版本也可见。", isOn: $publicAccepted)
                    .accessibilityIdentifier("cloud.confirm.public")
            }
            if !value.reviewOnly, let duplicateOf = value.duplicateRepositories.first {
                let more = value.duplicateRepositories.count > 1 ? "等 \(value.duplicateRepositories.count) 处" : ""
                Toggle("此库与 \(duplicateOf)\(more) 的资料库编号相同。我确认将它作为独立仓库连接。", isOn: $duplicateAccepted)
                    .accessibilityIdentifier("cloud.confirm.duplicate")
            }
            HStack {
                Text("未选定的冲突版本都会保留。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("返回", action: back)
                Button(value.rechecking ? "确认并同步" : "连接并同步") { confirm(confirmedRebuild) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("cloud.confirm")
                    .disabled(
                        value.reviewOnly || (value.needsNewBaseline && !confirmedRebuild)
                            || (!value.binding.repository.isPrivate && !publicAccepted)
                            || (!value.duplicateRepositories.isEmpty && !duplicateAccepted))
            }
        }.padding(22).disabled(busy)
    }
}
