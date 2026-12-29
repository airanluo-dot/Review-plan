import StudyStore
import SwiftUI

struct CloudConnector: View {
    let session: Session
    let model: CloudModel
    @Binding var page: CloudPage
    @Binding var drafts: CloudConnectionDrafts
    @State private var directory: CloudDirectory?
    @State private var selected: GitHubVaultRepository?
    @State private var inspected: CloudCandidate?
    @State private var branchProblem: String?
    @State private var inspectionID = UUID()
    @State private var initialization: CloudInitialization?
    @State private var resuming: IncompleteCreation?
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
        let userID: Int64?
        let sessionID: String?
        let credentialContext: String?
        let connectedLibrary: UUID?
        let authorized: Bool
    }

    private struct BranchRequest: Equatable {
        let context: SelectionContext
        let repo: GitHubVaultRepository?
        let ref: Data
        let revision: UUID
    }

    private var owner: CloudConnectionDrafts.Owner {
        .init(
            session: model.account?.sessionID, authority: model.account?.credentialContext,
            library: model.access.location.id)
    }

    private var branchRequest: BranchRequest {
        .init(context: selectionContext, repo: selected, ref: Data(branch.utf8), revision: inspectionID)
    }

    private struct LoadRequest: Equatable {
        let context: SelectionContext
        let busy: Bool
    }

    private var selectionContext: SelectionContext {
        .init(
            userID: model.account?.userID, sessionID: model.account?.sessionID,
            credentialContext: model.account?.credentialContext,
            connectedLibrary: model.binding?.id, authorized: model.canUseAccount && !model.needsLogin)
    }

    var body: some View {
        Group {
            if !model.canUseAccount || model.needsLogin {
                CloudAccountSettings { _ in CloudCenter.shared.reloadAccount() }
            } else if let initialization {
                CloudInitializationReview(
                    plan: initialization, publicAccepted: $confirmPublic, busy: model.busy,
                    back: { self.initialization = nil }, confirm: { initialize(initialization) })
            } else if let preview {
                CloudFirstReview(
                    value: preview, libraryName: session.access?.location.displayName ?? "",
                    publicAccepted: $confirmPublic, duplicateAccepted: $confirmDuplicate,
                    busy: model.busy, back: { self.preview = nil },
                    confirm: { rebuild in connect(preview, rebuild: rebuild) })
            } else {
                // Keep preview controls outside the scrollable form. On a short
                // window a bottom inset can cover a live switch's hit target.
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        Form {
                            if let binding = model.binding {
                                Section("当前连接") {
                                    LabeledContent("仓库", value: binding.repository.fullName)
                                    LabeledContent("固定分支", value: binding.key.branch)
                                    Button("用新的本机资料库连接其他仓库…") { page = .locations }
                                }
                            } else {
                                Section {
                                    Text("登录 GitHub → 选择或新建仓库 → 核对同步范围 → 连接并同步")
                                        .font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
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
                        .onChange(of: selected?.id) { _, target in
                            if target != nil { proxy.scrollTo("selected-sync-branch", anchor: .top) }
                        }
                    }
                    if let selected, !creating {
                        VStack(spacing: 0) {
                            Divider()
                            HStack {
                                Text(selected.fullName).lineLimit(1).truncationMode(.middle).foregroundStyle(
                                    .secondary)
                                Spacer()
                                if model.binding == nil, let plan = inspected?.initialization {
                                    Button("预览初始化…") {
                                        confirmPublic = false
                                        initialization = plan
                                    }
                                    .buttonStyle(.borderedProminent).disabled(!selected.canWrite)
                                    .accessibilityIdentifier("cloud.initialize.preview")
                                } else {
                                    previewButton(selected)
                                }
                            }.padding(.vertical, 11).padding(.horizontal, 20)
                        }.background(.bar)
                    }
                }
                .disabled(model.busy)
            }
        }
        .confirmationDialog("确认创建公开仓库？", isPresented: $publicWarning, titleVisibility: .visible) {
            Button("创建公开仓库") { create(resuming) }
            Button("取消", role: .cancel) { resuming = nil }
        } message: {
            Text("这个仓库对所有人可见。初始化只写入资料库格式，课程会在你预览确认后上传。")
        }
        .task(id: branchRequest) { await inspectBranch() }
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
            inspected = nil
            branchProblem = nil
            initialization = nil
            resuming = nil
            forgetting = nil
            creating = false
            name = ""
            branch = ""
            createPrivate = true
            publicWarning = false
            confirmPublic = false
            confirmDuplicate = false
            if current.authorized, let binding = model.binding {
                selected = binding.repository
                branch = binding.key.branch
                options = binding.options
            } else if current.authorized && model.account != nil && model.usesGitHub {
                discover()
            }
        }
    }

    private func discover() {
        guard !model.busy else { return }
        let context = selectionContext
        model.run("正在核对安装范围与资料库格式") { service in
            do {
                let next = try await service.discover()
                try Task.checkCancellation()
                guard selectionContext == context else { throw CancellationError() }
                directory = next
                if let row = drafts.selected(in: next, owner: owner) {
                    select(row.repository, candidate: row)
                } else {
                    selected = nil
                    inspected = nil
                }
            } catch {
                if selectionContext == context, !Task.isCancelled {
                    // A failed refresh cannot keep an obsolete authorization
                    // actionable. The user's choices are still in drafts.
                    directory = nil
                    selected = nil
                    inspected = nil
                }
                throw error
            }
        }
    }

    private func retry(_ issue: CloudRepositoryIssue, in previous: CloudDirectory) {
        let context = selectionContext
        model.run("正在重新核对仓库授权") { service in
            let next = try await service.retry(issue, in: previous)
            try Task.checkCancellation()
            guard selectionContext == context else { throw CancellationError() }
            directory = next
            if selected == nil, let row = drafts.selected(in: next, owner: owner) {
                select(row.repository, candidate: row)
            }
        }
    }

    private func retry(_ row: CloudCandidate) {
        let context = selectionContext
        model.run("正在重新核对仓库清单") { service in
            let next = try await service.inspect(row.repository, branch: row.branch)
            try Task.checkCancellation()
            guard selectionContext == context else { throw CancellationError() }
            directory = directory?.refreshing(next)
            if selected?.id == next.id, next.selectable { select(next.repository, candidate: next) }
        }
    }

    private var discovery: some View {
        Section {
            HStack {
                Text(model.account.map { "@\($0.login)" } ?? "GitHub 账号").font(.headline)
                Spacer()
                Button(directory == nil ? "查找已授权的资料库" : "刷新列表") {
                    discover()
                }.accessibilityIdentifier("cloud.discover")
            }
            if let directory {
                if let explanation = authorizationMessage(directory) {
                    Text(explanation).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cloud.directory.authorization")
                } else {
                    if !directory.issues.isEmpty || directory.repositories.contains(where: { !$0.selectable }) {
                        Text("部分仓库未能核对。你可以选择其余仓库，或单独重试。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if directory.access == .noMatchingVault {
                        Text("默认分支中未找到现有资料库。可核对其他分支、初始化空仓库或新建私有仓库。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(directory.repositories) { candidate in
                        repositoryRow(candidate)
                    }
                    ForEach(directory.issues) { issue in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(issue.verifiedName ?? "仓库信息不完整").font(.headline)
                                Text(issue.explanation).foregroundStyle(.secondary).font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button("重试") { retry(issue, in: directory) }
                                .accessibilityLabel("重新核对" + (issue.verifiedName ?? "未能识别的仓库"))
                                .accessibilityIdentifier("cloud.retry.issue." + issue.id)
                        }
                    }
                }
                Button("安装或调整授权…") { page = .account }
                    .accessibilityIdentifier("cloud.directory.permissions")
            }
        } header: {
            Text("授权仓库")
        }
    }

    private func repositoryRow(_ candidate: CloudCandidate) -> some View {
        let repo = candidate.repository
        return HStack(spacing: 10) {
            Button {
                select(repo, candidate: candidate)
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
                    let visibility = repo.isPrivate ? "私有" : (repo.visibility == "public" ? "公开" : "内部")
                    Text(visibility + (repo.canWrite ? " · 读写" : " · 只读"))
                        .foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!candidate.selectable)
            .accessibilityValue(selected?.id == repo.id ? "已选择" : "未选择")
            .accessibilityIdentifier("cloud.repo.\(repo.id)")
            if !candidate.selectable {
                Button("重试") { retry(candidate) }
                    .accessibilityLabel("重新核对" + repo.fullName)
                    .accessibilityIdentifier("cloud.retry.repo.\(repo.id)")
            }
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

    private func creationStatus(_ item: IncompleteCreation) -> String {
        switch item.phase {
        case .notSubmitted: return "建库申请尚未发出"
        case .rejected:
            switch item.rejection {
            case .permission: return "未创建，请先核对个人建库和内容写入权限"
            case .validation: return "未创建，请核对名称、可见性和账号限制"
            case .rateLimit: return "GitHub 暂时限流，未创建仓库"
            case .nameConflict: return "名称已使用，请另选名称"
            case nil: return "GitHub 已拒绝申请，未创建仓库"
            }
        case .uncertain: return "创建结果待核对"
        case .initializing:
            return item.submittedManifest ? "初始化已发出，等待核对" : "仓库已创建，等待授权和初始化"
        case .completed: return "初始化已完成"
        }
    }

    private var attempts: some View {
        Section {
            ForEach(unfinished) { item in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.request.name).font(.headline)
                        Text(creationStatus(item)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let deadline = item.retryAfter, deadline > Date() {
                            Text("请在 \(deadline.formatted(date: .abbreviated, time: .standard)) 后重试。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Text(item.request.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(item.phase.canRetryCreation ? "重新创建" : "继续核对") {
                        name = item.request.name
                        createPrivate = item.request.isPrivate
                        if !createPrivate && item.phase.canRetryCreation {
                            resuming = item
                            publicWarning = true
                        } else {
                            create(item)
                        }
                    }.accessibilityIdentifier("cloud.create.resume")
                    Button("移除记录…") { forgetting = item }
                }
            }
        } header: {
            Text("上次创建未完成")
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

    private var personalInstallation: CloudInstallation? {
        guard let account = model.account else { return nil }
        return directory?.installations.first { $0.accountID == account.userID }
    }

    private var creation: some View {
        Section {
            if model.account != nil {
                if directory == nil {
                    Text("尚未核对建库权限。").foregroundStyle(.secondary)
                } else if let installation = personalInstallation {
                    switch installation.canCreate {
                    case .some(true): Text("已取得个人建库和内容写入权限。")
                    case .some(false): Text("缺少建库或内容写入权限。你仍可选择已有的合规仓库。")
                    case nil: Text("已取得内容写入权限。GitHub 将在提交申请时核对建库权限。")
                    }
                } else {
                    Text("请先把 GitHub App 安装到个人账号。")
                }
                HStack {
                    Button("管理仓库授权…") { page = .account }
                    Button("刷新授权") { discover() }
                }
                Text("建议只授权选定的私有仓库。创建后若看不到新仓库，请将它加入安装范围，再继续核对。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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
                resuming = nil
                if createPrivate { create(nil) } else { publicWarning = true }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("cloud.create")
            .disabled(
                name.isEmpty || name != name.trimmingCharacters(in: .whitespacesAndNewlines)
                    || (model.account != nil && directory != nil
                        && (personalInstallation == nil || personalInstallation?.canCreate == false)))
        } header: {
            Text("在个人 GitHub 账号下创建")
        }
    }

    private func create(_ item: IncompleteCreation?) {
        let context = selectionContext
        let requestedName = name
        let privacy = createPrivate
        model.run("创建并核对资料库") { service in
            let repo: GitHubVaultRepository
            if let item {
                repo = try await service.resumeCreation(item)
            } else {
                repo = try await service.create(name: requestedName, isPrivate: privacy)
            }
            let row = try await service.inspect(repo, branch: repo.defaultBranch)
            try Task.checkCancellation()
            guard selectionContext == context else { throw CancellationError() }
            select(row.repository, candidate: row)
            creating = false
            resuming = nil
            model.feedback = "已创建 \(repo.fullName)。请核对上传范围。"
        }
    }

    private func select(
        _ repo: GitHubVaultRepository, candidate: CloudCandidate? = nil, requested: String? = nil
    ) {
        let draft = drafts.select(
            repo, owner: owner, branch: requested,
            defaults: SyncOptions(
                automatic: model.usesGitHub, events: !model.usesGitHub,
                personal: repo.isPrivate ? .init() : .none))
        selected = repo
        branch = draft.branch
        options = draft.options
        invalidate()
        if let candidate, candidate.branch.utf8.elementsEqual(draft.branch.utf8) {
            applyInspection(candidate)
        }
    }

    private func invalidate() {
        preview = nil
        initialization = nil
        inspected = nil
        branchProblem = nil
        confirmPublic = false
        confirmDuplicate = false
        inspectionID = UUID()
    }

    private var choices: Binding<SyncOptions> {
        Binding(get: { options }, set: { value in
            options = value
            if let selected, model.binding == nil {
                drafts.save(value, for: selected, owner: owner, branch: branch)
            }
        })
    }

    private func applyInspection(_ row: CloudCandidate) {
        selected = row.repository
        inspected = row
        branchProblem = nil
        guard let manifest = row.manifest else { return }
        let access = CloudPersonalAccess(repository: row.repository, manifest: manifest)
        if access != .available {
            var restricted = options
            restricted.personal = .none
            choices.wrappedValue = restricted
        }
    }

    private func inspectBranch() async {
        let request = branchRequest
        guard request.context.authorized, let repo = request.repo, !branch.isEmpty, inspected == nil else { return }
        do {
            // Debounce branch editing, including marked text. Never overwrite
            // a newer choice with the result of an earlier request.
            try await Task.sleep(for: .milliseconds(400))
            guard request == branchRequest else { return }
            let row = try await model.coordinator().inspect(repo, branch: branch)
            try Task.checkCancellation()
            guard request == branchRequest else { return }
            applyInspection(row)
            directory = directory?.refreshing(row)
        } catch is CancellationError {} catch {
            guard !Task.isCancelled, request == branchRequest else { return }
            branchProblem = error.localizedDescription
            if error as? CloudTransportError == .unauthorized { model.needsLogin = true }
        }
    }

    private func initialize(_ plan: CloudInitialization) {
        let context = selectionContext
        let approved = confirmPublic
        model.run("正在核对初始版本并添加资料库清单") { service in
            do {
                try await service.initializeExisting(plan, confirmPublic: approved)
                let repo = plan.repository
                let row = try await service.inspect(repo, branch: repo.defaultBranch)
                try Task.checkCancellation()
                guard selectionContext == context else { throw CancellationError() }
                guard row.manifest == plan.manifest else { throw SyncIssue.stalePreview }
                directory = directory?.refreshing(row)
                select(row.repository, candidate: row)
                model.feedback = "已添加清单。请核对同步范围，预览后再连接。"
            } catch {
                if selectionContext == context { invalidate() }
                throw error
            }
        }
    }

    private func connect(_ value: CloudPreview, rebuild: Bool) {
        let context = selectionContext
        let approved = confirmPublic
        let duplicate = confirmDuplicate
        model.run(value.rechecking ? "正在核对同步范围" : "正在建立连接并核对首次合并") { coordinator in
            do {
                let status = try await model.confirmConnection(
                    value, using: coordinator, confirmPublic: approved,
                    confirmDuplicate: duplicate, confirmNewBaseline: rebuild,
                    connected: { page = .status })
                if !status.conflicts.isEmpty { page = .conflicts }
            } catch {
                if selectionContext == context { invalidate() }
                throw error
            }
        }
    }

    private func previewButton(_ repository: GitHubVaultRepository) -> some View {
        Button("预览合并…") {
            guard let reviewed = inspected, reviewed.eligible else { return }
            let context = selectionContext
            let requestedBranch = branch
            let requestedOptions = options
            model.run("读取固定版本并检查本机资料", initialPreview: model.binding == nil) { service in
                let discovered = directory?.repositories.compactMap { CloudVaultReference($0) } ?? []
                let active = CloudCenter.shared.models.values.compactMap(\.binding).map(CloudVaultReference.init)
                let saved = await Task.detached(priority: .userInitiated) {
                    LibraryLocation.saved.compactMap { CloudVaultReference.saved(in: $0.privateDirectory) }
                }.value
                try Task.checkCancellation()
                guard selectionContext == context else { throw CancellationError() }
                confirmDuplicate = false
                confirmPublic = false
                do {
                    let value = try await service.preview(
                        repository, branch: requestedBranch, options: requestedOptions,
                        resetBaseline: model.binding != nil, knownVaults: discovered + active + saved,
                        reviewed: reviewed)
                    try Task.checkCancellation()
                    guard selectionContext == context else { throw CancellationError() }
                    preview = value
                } catch {
                    if selectionContext == context, !Task.isCancelled { invalidate() }
                    throw error
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(branch.isEmpty || inspected?.eligible != true)
        .accessibilityIdentifier("cloud.preview")
    }

    private func review(_ repository: GitHubVaultRepository) -> some View {
        Section {
            LabeledContent("所选仓库", value: repository.fullName)
            TextField("同步分支", text: Binding(
                get: { branch }, set: { next in
                    if !branch.utf8.elementsEqual(next.utf8) { select(repository, requested: next) }
                }))
                .disabled(model.binding != nil)
                .accessibilityIdentifier("cloud.branch")
                .id("selected-sync-branch")
            if !repository.canWrite {
                Label("只读。你可以读取现有资料库，本机修改会保留，授权写入后才能上传。", systemImage: "lock")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if branch.isEmpty {
                Text("请输入同步分支。").foregroundStyle(.secondary)
            } else if let problem = branchProblem {
                Text(problem).fixedSize(horizontal: false, vertical: true)
                Button("重新核对分支") { invalidate() }
            } else if let inspected, !inspected.eligible {
                if model.binding != nil, inspected.initialization != nil {
                    Text("当前分支缺少已连接的资料库清单。请先核对原始版本，原队列已保留。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("重新核对分支") { invalidate() }
                } else if let explanation = inspected.explanation {
                    Text(explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if inspected.ordinary {
                    Text("不会改动这个仓库。可切换分支，或新建私有仓库后从只读来源导入资料。")
                        .fixedSize(horizontal: false, vertical: true)
                    if model.binding == nil {
                        Button("新建私有仓库…") { createPrivate = true; creating = true }
                    }
                } else if inspected.initialization == nil {
                    Button("重新核对分支") { invalidate() }
                }
            } else if inspected == nil {
                ProgressView("正在核对分支清单…").controlSize(.small)
                    .accessibilityIdentifier("cloud.scope.checking")
            } else {
                sharingOptions(repository)
            }
        } header: {
            Text("选择范围")
        }
    }

    @ViewBuilder private func sharingOptions(_ repository: GitHubVaultRepository) -> some View {
        switch CloudPersonalAccess(repository: repository, manifest: inspected?.manifest) {
        case .available:
            Toggle("私人备注、收藏、掌握状态和复习记录", isOn: choices.personal.progress)
                .accessibilityIdentifier("cloud.scope.progress")
            Toggle("个人画布及其保留版本", isOn: choices.personal.boards)
                .accessibilityIdentifier("cloud.scope.boards")
            Toggle("个人指定时间", isOn: choices.personal.times)
                .accessibilityIdentifier("cloud.scope.times")
            Toggle("按设备共享续读位置", isOn: choices.personal.reading)
                .accessibilityIdentifier("cloud.scope.reading")
        case .publicRepository:
            Text("公开仓库不上传任何私人学习记录。").foregroundStyle(.secondary)
        case .disabledByManifest:
            Text("当前分支的资料库清单禁止共享私人学习记录。这些记录只保存在本机。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("cloud.scope.disabled")
        case .checking:
            Text("正在核对分支清单…").foregroundStyle(.secondary)
        }
        Toggle("自动同步", isOn: choices.automatic).accessibilityIdentifier("cloud.scope.automatic")
        Toggle("下载全部原件并保持离线", isOn: choices.keepOffline).accessibilityIdentifier("cloud.scope.offline")
    }
}

private struct CloudInitializationReview: View {
    let plan: CloudInitialization
    @Binding var publicAccepted: Bool
    let busy: Bool
    let back: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("确认初始化资料库").font(.title2.weight(.semibold))
            Form {
                Section("目标") {
                    LabeledContent("仓库", value: plan.repository.fullName)
                    LabeledContent("初始分支", value: plan.repository.defaultBranch)
                    LabeledContent("当前版本", value: plan.initialCommit.map { String($0.prefix(12)) } ?? "尚无分支")
                }
                Section("将添加一个文件") {
                    Text(VaultManifest.path).font(.body.monospaced()).textSelection(.enabled)
                    Text(plan.keepsReadme ? "保留初始 README 及其历史，添加独立的资料库清单。" : "在空仓库添加独立的资料库清单。")
                    Text("现在不会上传课程、原件或私人学习记录。初始化后仍需核对同步范围并确认首次合并。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !plan.repository.isPrivate {
                        Toggle("我确认在公开仓库添加资料库清单。", isOn: $publicAccepted)
                            .accessibilityIdentifier("cloud.initialize.public")
                    }
                }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("返回", action: back).accessibilityIdentifier("cloud.initialize.back")
                Button("初始化资料库", action: confirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(!plan.repository.isPrivate && !publicAccepted)
                    .accessibilityIdentifier("cloud.initialize.confirm")
            }
        }.padding(22).disabled(busy)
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

    private var scope: String {
        let shared = value.binding.personal
        var items = ["课程与附件"]
        if shared.progress { items.append("备注、收藏、掌握状态与复习记录") }
        if shared.boards { items.append("个人画布与保留版本") }
        if shared.times { items.append("个人指定时间") }
        if shared.reading { items.append("各设备的续读位置") }
        return items.joined(separator: "、")
    }

    private var transfer: String {
        let upload = value.reviewOnly || !value.binding.repository.canWrite
            ? "本次不会上传。" : "预计新增上传 \(cloudBytes(value.uploadEstimate))。"
        return upload + (value.binding.options.keepOffline ? "将下载所有原件。" : "附件在打开时下载。")
    }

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
                Section("允许持续同步的类别") {
                    Text(scope).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cloud.preview.scope")
                    if value.binding.personalAccess == .disabledByManifest {
                        Text("当前分支的清单禁止共享私人学习记录。").foregroundStyle(.secondary)
                    } else if value.binding.personalAccess == .publicRepository {
                        Text("公开仓库不上传任何私人学习记录。").foregroundStyle(.secondary)
                    }
                }
                Section("本次预计上传") {
                    LabeledContent("私人记录变更", value: "\(value.privateUploadCount) 条")
                        .accessibilityIdentifier("cloud.preview.privateCount")
                    if !value.binding.repository.canWrite, value.changedPrivateRecords > 0 {
                        Text("当前只读，\(value.changedPrivateRecords) 条私人记录变更留在本机等待写入授权。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
            Text(transfer).fixedSize(horizontal: false, vertical: true)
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
                Button("返回", action: back).accessibilityIdentifier("cloud.preview.back")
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
