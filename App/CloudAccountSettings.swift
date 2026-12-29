import AppKit
import StudyStore
import SwiftUI

/// Shared by the app's Settings scene and the current window's connector.
/// This form never accepts passwords, personal tokens or the App secret.
@MainActor
struct CloudAccountSettings: View {
    let didChange: @MainActor (CloudAccount?) -> Void
    let chooseRepository: (@MainActor () -> Void)?

    init(
        chooseRepository: (@MainActor () -> Void)? = nil,
        didChange: @escaping @MainActor (CloudAccount?) -> Void
    ) {
        self.chooseRepository = chooseRepository
        self.didChange = didChange
    }

    private enum Activity: String {
        case signIn = "正在等待 GitHub 授权…"
        case refresh = "正在核对账号和安装范围…"
        case signOut = "正在退出本机账号…"
        case save = "正在保存设置…"
    }

    private static let changed = Notification.Name("ReviewPlan.CloudAccountChanged")
    @State private var origin = UUID()
    @State private var saved: CloudAuthConfiguration?
    @State private var account: CloudAccount?
    @State private var installations: [CloudInstallation]?
    @State private var stale = false
    @State private var service = ""
    @State private var client = ""
    @State private var slug = ""
    @State private var editingService = false
    @State private var advanced = false
    @State private var devicePrompt: CloudDevicePrompt?
    @State private var useService = false
    @State private var confirmExit = false
    @State private var exitSessionID: String?
    @State private var confirmSwitch = false
    @State private var feedback: String?
    @State private var error: String?
    @State private var operation: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var activity: Activity?

    var body: some View {
        Form {
            identity
            if let saved, let account, !account.requiresReauthorization, !stale, activity != .signIn {
                permissions(saved)
            }
            Section {
                Button {
                    advanced.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: advanced ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).frame(width: 12).foregroundStyle(.secondary)
                        Text("高级设置")
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("高级设置")
                .accessibilityValue(advanced ? "已展开" : "已折叠")
                .accessibilityIdentifier("cloud.account.advanced")
                if advanced {
                    configuration
                    if let saved, !saved.usesDeviceFlow, !editingService { events(saved) }
                }
            }
        }
        .formStyle(.grouped)
        .task { await load() }
        .onChange(of: advanced) { _, expanded in
            if !expanded && editingService && activity == nil { adopt(saved) }
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.changed)) { note in
            guard (note.object as? UUID) != origin else { return }
            confirmExit = false
            confirmSwitch = false
            Task { await load(keepDraft: editingService) }
        }
        .onDisappear {
            if activity == .signIn || activity == .refresh { operation?.cancel() }
            devicePrompt = nil
        }
    }

    private var identity: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: account == nil ? "person.crop.circle" : "person.crop.circle.fill")
                    .font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.map { "@\($0.login)" } ?? "GitHub")
                        .font(.headline).textSelection(.enabled)
                    Text(status).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cloud.account.status")
                }
                Spacer(minLength: 8)
                if saved != nil, !stale, activity != .signIn {
                    if let account, !account.requiresReauthorization {
                        Button("刷新授权") { refresh(account) }
                            .accessibilityIdentifier("cloud.account.refresh")
                            .help("向 GitHub 核对账号和应用安装范围")
                            .disabled(activity != nil)
                    } else {
                        Button(account == nil ? "登录 GitHub…" : "重新登录…") { signIn(expected: account?.userID) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("cloud.account.signin")
                            .disabled(activity != nil || editingService)
                    }
                }
            }
            if let devicePrompt, activity == .signIn {
                DeviceAuthorizationView(prompt: devicePrompt)
            }
            if account != nil || stale {
                HStack {
                    if account != nil {
                        Button("切换账号…") { confirmSwitch = true }
                            .accessibilityIdentifier("cloud.account.switch")
                            .confirmationDialog(
                                "切换 GitHub 账号？", isPresented: $confirmSwitch, titleVisibility: .visible
                            ) {
                                Button("选择另一个账号") { signIn(expected: nil) }
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text("切换成功后，原账号的待传修改会留在这台 Mac。切回原账号才能继续上传。取消登录会保留当前账号。")
                            }
                    }
                    Spacer()
                    Button("退出本机账号…", role: .destructive) {
                        exitSessionID = account?.sessionID
                        confirmExit = true
                    }
                    .accessibilityIdentifier("cloud.account.logout")
                    .confirmationDialog(
                        "退出这台 Mac 上的 GitHub 账号？", isPresented: $confirmExit, titleVisibility: .visible
                    ) {
                        Button("退出本机账号", role: .destructive) { signOut() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("本机登录和更新提示将停用。课程、私人记录和待传修改会保留。其他设备和 GitHub 上的仓库不受影响。")
                    }
                }.disabled(activity != nil)
            }
            if let activity {
                HStack {
                    ProgressView().controlSize(.small).accessibilityLabel(activity.rawValue)
                    Text(activity.rawValue).font(.callout)
                    Spacer()
                    if activity == .signIn || activity == .refresh {
                        Button("取消") { operation?.cancel() }
                            .accessibilityLabel(activity == .signIn ? "取消 GitHub 登录" : "取消刷新授权")
                    }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cloud.account.error")
            } else if let feedback {
                Text(feedback).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("账号")
        }
    }

    private var status: String {
        if stale { return "认证配置已更改，请先退出旧账号。" }
        guard let saved else { return "认证设置不可用" }
        if activity == .signIn && devicePrompt != nil { return "等待浏览器确认" }
        guard let account else { return saved.usesDeviceFlow ? "尚未登录" : "自定义服务 · 尚未登录" }
        if account.requiresReauthorization { return "需要重新登录" }
        return saved.usesDeviceFlow ? "已连接 GitHub" : "已连接自定义服务"
    }

    private func permissions(_ config: CloudAuthConfiguration) -> some View {
        Section {
            if let installations {
                if installations.isEmpty {
                    Text("已登录，尚未发现 GitHub App 安装。安装后请选择资料仓库，再刷新授权。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(installations) { installation in
                    LabeledContent(installation.account) {
                        Text(permission(installation))
                            .foregroundStyle(.secondary)
                    }
                }
                if !installations.isEmpty {
                    LabeledContent("个人建库权限", value: creationPermission(installations))
                        .accessibilityIdentifier("cloud.account.creation")
                }
            } else {
                Text("刷新授权可核对 GitHub App 安装和仓库权限。")
                    .foregroundStyle(.secondary)
            }
            if let chooseRepository, installations?.isEmpty != true {
                Button("选择仓库…", action: chooseRepository)
                    .accessibilityIdentifier("cloud.account.chooseRepository")
                    .disabled(activity != nil)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { permissionLinks(config) }
                VStack(alignment: .leading, spacing: 10) { permissionLinks(config) }
            }
            Text("建议只授权用来学习的私有仓库。连接已有资料库无需建库权限。实际读写权限还取决于账号对所选仓库的访问范围。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("仓库授权")
        }
    }

    private func creationPermission(_ installations: [CloudInstallation]) -> String {
        guard let installation = installations.first(where: { $0.accountID == account?.userID }) else {
            return "尚未安装到个人账号"
        }
        if installation.suspended { return "安装已暂停" }
        if installation.contents != "write" { return "缺少初始化所需的内容写入权限" }
        switch installation.canCreate {
        case .some(true): return "已授权"
        case .some(false): return "未授权"
        case nil: return "提交时由 GitHub 核对"
        }
    }

    private func permission(_ installation: CloudInstallation) -> String {
        if installation.suspended { return "已暂停" }
        let scope = installation.selection == "all" ? "所有仓库" : "选定仓库"
        let access = installation.contents == "write" ? "内容可读写" : installation.contents == "read" ? "内容只读" : "无内容权限"
        return "已安装 · " + scope + " · " + access
    }

    @ViewBuilder private func permissionLinks(_ config: CloudAuthConfiguration) -> some View {
        Link("安装并选择仓库", destination: config.installationURL)
            .accessibilityIdentifier("cloud.account.install")
        Link("管理仓库范围", destination: URL(string: "https://github.com/settings/installations")!)
        Link("管理账号授权", destination: URL(string: "https://github.com/settings/applications")!)
    }

    @ViewBuilder private func events(_ config: CloudAuthConfiguration) -> some View {
        if let brokerURL = config.brokerURL {
            Toggle(
                "接收 GitHub 更新提示",
                isOn: Binding(
                    get: { config.eventsEnabled },
                    set: { enabled in
                        save(
                            service: brokerURL.absoluteString, client: config.clientID,
                            slug: config.appSlug, events: enabled)
                    })
            )
            .disabled(activity != nil || CloudAuthConfiguration.environmentControlled || stale)
            .accessibilityIdentifier("cloud.account.events")
        }
    }

    @ViewBuilder private var configuration: some View {
        let managed = CloudAuthConfiguration.environmentControlled
        let locked = activity != nil || account != nil || stale || managed
        Toggle(
            "使用自定义认证服务",
            isOn: Binding(
                get: { useService },
                set: { enabled in
                    if enabled {
                        useService = true
                        editingService = true
                    } else if saved?.usesDeviceFlow == true {
                        adopt(saved)
                    } else {
                        switchToGitHub()
                    }
                })
        )
        .toggleStyle(.switch)
        .accessibilityIdentifier("cloud.account.custom")
        .disabled(locked)
        if useService {
            if let saved, let url = saved.brokerURL, !editingService {
                LabeledContent("服务地址") {
                    Text(url.absoluteString).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                LabeledContent("GitHub App") { Text(saved.appSlug).textSelection(.enabled) }
                if !managed {
                    Button("编辑服务配置…") { editingService = true }
                        .disabled(locked).accessibilityIdentifier("cloud.account.edit")
                }
            } else if !managed {
                Group {
                    TextField("服务地址", text: $service, prompt: Text("https://"))
                        .accessibilityHint("部署方提供的 HTTPS 域名，不含路径")
                        .accessibilityIdentifier("cloud.account.service")
                    TextField("客户端 ID", text: $client, prompt: Text("Client ID"))
                        .accessibilityHint("GitHub App 的公开客户端 ID")
                        .accessibilityIdentifier("cloud.account.client")
                    TextField("应用标识", text: $slug, prompt: Text("App slug"))
                        .accessibilityHint("GitHub 应用主页网址中 apps 后面的名称")
                        .accessibilityIdentifier("cloud.account.slug")
                    HStack {
                        Button("取消") { adopt(saved) }
                        Spacer()
                        Button("保存配置") {
                            save(
                                service: service, client: client, slug: slug,
                                events: saved?.brokerURL == nil
                                    ? CloudAuthConfiguration.savedService?.eventsEnabled ?? true
                                    : saved?.eventsEnabled ?? true)
                        }
                        .keyboardShortcut(.return, modifiers: [.command])
                        .accessibilityIdentifier("cloud.account.save")
                        .disabled(service.isEmpty || client.isEmpty || slug.isEmpty)
                    }
                }.disabled(locked)
            }
        }
        if account != nil || stale {
            Text("切换服务前请先退出本机账号。").font(.callout).foregroundStyle(.secondary)
        } else if managed {
            Text("由启动配置管理").foregroundStyle(.secondary)
        }
    }

    private func switchToGitHub() {
        let previous = saved
        perform(.save) {
            try await CloudAuth.shared.saveConfiguration(.github, replacing: previous)
            adopt(.github)
            notify()
        }
    }

    private func adopt(_ config: CloudAuthConfiguration?) {
        saved = config
        let custom = config?.brokerURL == nil ? CloudAuthConfiguration.savedService : config
        service = custom?.brokerURL?.absoluteString ?? ""
        client = custom?.clientID ?? ""
        slug = custom?.appSlug ?? ""
        useService = config?.usesDeviceFlow != true
        editingService = config == nil && !CloudAuthConfiguration.environmentControlled
    }

    private func load(keepDraft: Bool = false) async {
        let config = CloudAuthConfiguration.load()
        if !keepDraft { adopt(config) }
        installations = nil
        feedback = nil
        error = nil
        do {
            account = try await CloudAuth.shared.account()
            stale = false
            if keepDraft, account != nil { adopt(config) }
        } catch let issue as CloudAuthError {
            account = nil
            stale = issue == .configurationChanged
            error = issue.localizedDescription
        } catch {
            self.error = CloudAuthError.keychain.localizedDescription
        }
    }

    private func perform(_ action: Activity, work: @escaping @MainActor () async throws -> Void) {
        guard activity == nil else { return }
        feedback = nil
        error = nil
        activity = action
        let id = UUID()
        operationID = id
        operation = Task {
            defer {
                if operationID == id {
                    devicePrompt = nil
                    operation = nil
                    activity = nil
                    operationID = nil
                }
            }
            do { try await work() } catch is CancellationError {
                if operationID == id { feedback = "已取消，原有资料未更改。" }
            } catch {
                guard operationID == id else { return }
                if let issue = error as? CloudAuthError {
                    if issue == .logoutUnconfirmed, account != nil { return }
                    if issue == .configurationChanged || issue == .reauthorizationRequired {
                        await load()
                        notify()
                    }
                    self.error = issue.localizedDescription
                } else if let issue = error as? CloudTransportError {
                    self.error = issue.localizedDescription
                } else {
                    self.error = "暂时无法完成操作。请检查网络后重试，本机资料已保留。"
                }
            }
        }
    }

    private func notify() {
        didChange(account)
        NotificationCenter.default.post(name: Self.changed, object: origin)
    }

    private func save(service: String, client: String, slug: String, events: Bool) {
        perform(.save) {
            let config = try CloudAuthConfiguration(
                brokerURL: service.trimmingCharacters(in: .whitespacesAndNewlines),
                clientID: client.trimmingCharacters(in: .whitespacesAndNewlines),
                appSlug: slug.trimmingCharacters(in: .whitespacesAndNewlines), eventsEnabled: events)
            let previous = saved
            try await CloudAuth.shared.saveConfiguration(config, replacing: previous)
            adopt(config)
            feedback = previous?.context == config.context ? "更新提示设置已保存。" : "配置已保存，可以登录 GitHub。"
            notify()
        }
    }

    private func signIn(expected: Int64?) {
        perform(.signIn) {
            guard let saved else { throw CloudAuthError.notConfigured }
            let signedIn = try await CloudSignIn.signIn(using: saved, expectedUserID: expected) { prompt in
                try Task.checkCancellation()
                devicePrompt = prompt
            }
            devicePrompt = nil
            activity = .refresh
            account = signedIn
            stale = false
            installations = nil
            feedback = nil
            notify()
            try await loadInstallations(signedIn)
        }
    }

    private func refresh(_ current: CloudAccount) {
        perform(.refresh) { try await loadInstallations(current) }
    }

    private func loadInstallations(_ current: CloudAccount) async throws {
        let cloud = GitHubCloud(
            userID: current.userID,
            validateSession: {
                try await CloudAuth.shared.validateSession(
                    userID: current.userID, expectedContext: current.credentialContext,
                    expectedSessionID: current.sessionID)
            }
        ) { rejected in
            try await CloudAuth.shared.accessToken(
                userID: current.userID, rejectedToken: rejected,
                expectedContext: current.credentialContext, expectedSessionID: current.sessionID)
        }
        let scopes = try await cloud.authorizedInstallations()
        try Task.checkCancellation()
        guard let latest = try await CloudAuth.shared.account(), latest.userID == current.userID,
            latest.credentialContext == current.credentialContext, latest.sessionID == current.sessionID
        else { throw CancellationError() }
        account = latest
        installations = scopes
        feedback = nil
    }

    private func signOut() {
        let expected = exitSessionID
        perform(.signOut) {
            try await CloudAuth.shared.signOut(expectedSessionID: expected) {
                account = nil
                stale = false
                installations = nil
                feedback = "已退出这台 Mac，课程和待传修改均已保留。"
                // The local record has gone. Other windows can cancel work and
                // a new login can start before the old broker replies.
                operation = nil
                activity = nil
                notify()
            }
        }
    }
}
