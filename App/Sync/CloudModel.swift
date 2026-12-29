import AppKit
import Network
import Observation
import StudyCore
import StudyStore
import SwiftUI

/// A single model per private library serves all of its windows. Windows still
/// own the selection, TextKit editor, input method and their undo manager.
@MainActor @Observable
final class CloudModel {
    let access: Access
    var library: Library { access.library }
    var summary: CloudSummary?
    var account: CloudAccount?
    var progress: CloudProgress?
    var eventConnected = false
    var online = true
    var busy = false
    var operationTitle: String?
    private(set) var preparingConnection = false
    var problem: String?
    var remedy: CloudPage?
    var lastRequestOffline = false
    var feedback: String?
    var needsLogin = false
    private(set) var usesGitHub = false
    private(set) var supportsEvents = false
    var manualQueued = false
    @ObservationIgnored private var schedule = CloudSchedule()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var stream: Task<Void, Never>?
    @ObservationIgnored private var currentSubscription: CloudSubscription?
    @ObservationIgnored private var events: CloudDirectoryMonitor?
    @ObservationIgnored private var fileProblem: String?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var displayedRevision = 0
    @ObservationIgnored private var accountRevision = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var operationID: UUID?
    @ObservationIgnored var client: GitHubCloud?
    @ObservationIgnored private var clientSession: String?
    @ObservationIgnored private var transferEpoch = UUID()
    @ObservationIgnored private var dependents = [UUID: () -> Void]()
    private(set) var dependentCount = 0
    private(set) var nextAutomaticCheck: Date?

    init(access: Access) { self.access = access }
    var binding: CloudBinding? { summary?.binding }
    var canUseAccount: Bool {
        #if DEBUG && REVIEWPLAN_SYNC_UI
        if CloudFixture.mode != nil { return true }
        #endif
        guard let account, !account.requiresReauthorization else { return false }
        return binding.map {
            account.userID == $0.key.userID && account.credentialContext == $0.credentialContext
        } ?? true
    }
    var canRequestSync: Bool {
        guard let binding else { return false }
        return !closed && !binding.paused && !binding.disconnected && !manualQueued && online
            && canUseAccount && !needsLogin && (binding.retryAfter ?? .distantPast) <= Date()
    }

    var phase: CloudPhase {
        if let progress, busy { return progress.phase }
        guard let binding else { return .local }
        if binding.disconnected { return .disconnected }
        if binding.paused { return .paused }
        if !canUseAccount || needsLogin { return .authorization }
        if !online || lastRequestOffline { return .offline }
        if let until = binding.retryAfter, until > Date() { return .rateLimited(until) }
        if summary?.conflicts.isEmpty == false { return .conflict }
        if problem != nil { return .blocked }
        return summary?.phase ?? .local
    }

    var label: String {
        switch phase {
        case .local: return "仅在本机"
        case .pending: return "已在本机保存，等待同步"
        case .checking: return "正在检查更新"
        case .downloading: return "正在下载"
        case .uploading: return "正在上传"
        case .publishing: return "正在确认云端版本"
        case .applying: return "正在合并到本机"
        case .synced: return "已同步"
        case .paused: return "同步已暂停"
        case .disconnected: return "已断开连接"
        case .offline: return "已在本机保存，等待联网"
        case .authorization: return "请重新连接 GitHub"
        case .conflict: return "\(summary?.conflicts.count ?? 0) 处修改需要选择"
        case .blocked: return "同步需要处理"
        case .rateLimited: return "GitHub 限流，稍后继续"
        }
    }
    var icon: String {
        switch phase {
        case .local: return "internaldrive"
        case .synced: return "checkmark.icloud"
        case .pending, .uploading: return "icloud.and.arrow.up"
        case .downloading: return "icloud.and.arrow.down"
        case .paused, .rateLimited: return "pause.circle"
        case .offline, .disconnected: return "icloud.slash"
        case .authorization: return "person.crop.circle.badge.exclamationmark"
        case .blocked, .conflict: return "exclamationmark.icloud"
        default: return "arrow.triangle.2.circlepath.icloud"
        }
    }

    func refresh() async {
        guard !closed else { return }
        revision += 1
        let version = revision
        do {
            let next = try await library.cloudSummary()
            // An explicit refresh may overlap a save notification. A newer
            // request that has only started is not proof of newer results.
            guard version > displayedRevision, !closed else { return }
            let priorOwner = downloadOwner
            displayedRevision = version
            summary = next
            if priorOwner != downloadOwner {
                invalidateDependentTransfers()
                await PublicDownloads.shared.freeze(priorOwner)
                guard !closed, displayedRevision == version else { return }
            }
        } catch {
            guard version > displayedRevision, !closed else { return }
            displayedRevision = version
            problem = error.localizedDescription
            timer?.cancel()
            return
        }
        if events == nil, binding != nil, !sleeping {
            events = CloudDirectoryMonitor(library: library) { [weak self] result in
                guard let self, !closed, !sleeping else { return }
                switch result {
                case .success(let changed):
                    if let fileProblem, self.problem == fileProblem { problem = nil }
                    fileProblem = nil
                    if changed { saved() }
                case .failure(let error):
                    fileProblem = error.localizedDescription
                    problem = fileProblem
                }
            }
        }
        observeEvents()
        arm()
    }

    func accountChanged() async {
        guard !closed else { return }
        accountRevision += 1
        let version = accountRevision
        #if DEBUG && REVIEWPLAN_SYNC_UI
        if let fixture = CloudFixture.mode {
            // Exercise the device-login defaults in the isolated selection flow.
            usesGitHub = fixture == "connect"
            await refresh()
            signal(.launch)
            return
        }
        #endif
        let original = account
        let previousDownloads = downloadOwner
        let earlierDownloads = unboundDownloadOwner
        let configuration = CloudAuthConfiguration.load()
        usesGitHub = configuration?.usesDeviceFlow == true
        supportsEvents = configuration?.eventsEnabled == true && !usesGitHub
        do {
            let updated = try await CloudAuth.shared.account()
            guard !closed, version == accountRevision else { return }
            account = updated
            needsLogin = account?.requiresReauthorization == true
        } catch {
            guard !closed, version == accountRevision else { return }
            account = nil
            needsLogin = true
            if binding != nil { problem = error.localizedDescription }
        }
        let replaced =
            original?.userID != account?.userID
            || original?.credentialContext != account?.credentialContext
            || original?.sessionID != account?.sessionID
        if replaced || client?.userID != account?.userID || clientSession != account?.sessionID {
            client = nil
            clientSession = nil
        }
        if replaced {
            cancel()
            invalidateDependentTransfers()
        }
        stream?.cancel()
        currentSubscription = nil
        eventConnected = false
        if replaced || previousDownloads != downloadOwner {
            await PublicDownloads.shared.freeze(previousDownloads)
            if earlierDownloads != previousDownloads { await PublicDownloads.shared.freeze(earlierDownloads) }
        }
        await refresh()
        if canUseAccount { signal(.launch) }
    }

    func coordinator() throws -> CloudCoordinator {
        let operation = operationID
        let update: CloudProgressHandler = { [weak self] value in
            Task { @MainActor in
                guard let self, let operation, self.operationID == operation else { return }
                self.progress = value
            }
        }
        #if DEBUG && REVIEWPLAN_SYNC_UI
        if CloudFixture.mode != nil { return CloudFixture.service(library, progress: update) }
        #endif
        guard let config = CloudAuthConfiguration.load() else { throw CloudAuthError.notConfigured }
        guard let account, !account.requiresReauthorization else { throw CloudAuthError.reauthorizationRequired }
        if let binding {
            guard binding.key.userID == account.userID else { throw CloudAuthError.accountMismatch }
            guard binding.credentialContext == config.context else { throw CloudAuthError.configurationChanged }
        }
        let user = account.userID, context = account.credentialContext, sessionID = account.sessionID
        guard context == config.context else { throw CloudAuthError.configurationChanged }
        if client?.userID != user || clientSession != sessionID {
            clientSession = sessionID
            client = GitHubCloud(
                userID: user,
                validateSession: {
                    try await CloudAuth.shared.validateSession(
                        userID: user, expectedContext: context,
                        expectedSessionID: sessionID)
                }
            ) { rejected in
                try await CloudAuth.shared.accessToken(
                    userID: user, rejectedToken: rejected,
                    expectedContext: context, expectedSessionID: sessionID)
            }
        }
        guard let client else { throw CloudAuthError.reauthorizationRequired }
        // Remains opt-in until a deployment has verified both the provider
        // permission and lost-response recovery on an isolated repository.
        let fast = ProcessInfo.processInfo.environment["REVIEWPLAN_VERIFIED_FAST_PATH"] == "1"
        return CloudCoordinator(
            library: library, transport: client, userID: user, credentialContext: config.context,
            enableVerifiedFastPath: fast, progress: update)
    }

    /// Initial inspection belongs to the connector. Once the binding has
    /// been committed, use its new owner for every subsequent object request.
    func confirmConnection(
        _ preview: CloudPreview, using coordinator: CloudCoordinator,
        confirmPublic: Bool, confirmDuplicate: Bool, confirmNewBaseline: Bool = false,
        connected: @MainActor () -> Void
    ) async throws -> CloudSummary {
        try await coordinator.connect(
            preview, confirmPublic: confirmPublic, confirmDuplicate: confirmDuplicate,
            confirmNewBaseline: confirmNewBaseline)
        await refresh()
        try Task.checkCancellation()
        let owner = downloadOwner
        guard binding?.id == preview.binding.id, owner.bindingID == preview.binding.id else {
            throw SyncIssue.changed
        }
        connected()
        return try await DownloadOwner.$current.withValue(owner) {
            let status = try await coordinator.synchronize()
            if status.conflicts.isEmpty { try await coordinator.downloadPinned() }
            guard self.downloadOwner == owner else { throw CancellationError() }
            return status
        }
    }

    func run(
        _ title: String, initialPreview: Bool = false,
        action: @escaping @MainActor (CloudCoordinator) async throws -> Void
    ) {
        perform(title, initialPreview: initialPreview) {
            try await action(self.coordinator())
        }
    }

    func perform(
        _ title: String, synchronization: Bool = false, initialPreview: Bool = false,
        action: @escaping @MainActor () async throws -> Void
    ) {
        guard !busy, !closed, !sleeping else { return }
        busy = true
        feedback = nil
        problem = nil
        remedy = nil
        operationTitle = title
        preparingConnection = initialPreview
        operationID = UUID()
        progress = .init(.checking)
        timer?.cancel()
        if synchronization { schedule.started(time: Date()) }
        task = Task {
            var failed = false
            var offline = false
            do {
                try await DownloadOwner.$current.withValue(self.downloadOwner) { try await action() }
                if synchronization {
                    needsLogin = false
                    lastRequestOffline = false
                }
            } catch is CancellationError {
                feedback =
                    initialPreview
                    ? "已暂停拉取。重新选择同一仓库和分支并点“预览合并”，会复用已核对的文件。"
                    : "已停止。本机修改和未确认的传输记录已保留。"
            } catch {
                failed = true
                if let auth = error as? CloudAuthError {
                    if [.accountMismatch, .configurationChanged, .reauthorizationRequired, .keychain].contains(auth)
                    {
                        needsLogin = true
                    }
                }
                if (error as? CloudTransportError) == .unauthorized { needsLogin = true }
                if let issue = error as? CloudTransportError {
                    offline = issue == .offline
                    lastRequestOffline = offline
                    switch issue {
                    case .forbidden, .unauthorized, .organizationPolicy, .installationRequired, .notFound:
                        remedy = .account
                    case .visibilityChanged, .identityChanged, .rulesRejected: remedy = .connect
                    case .disk, .capacity, .lfsQuota, .lfsUnavailable, .invalidPointer, .invalidObject:
                        remedy = .assets
                    case .historyUnknown, .publicationFailed: remedy = .status
                    default: break
                    }
                } else if error is CloudAuthError {
                    remedy = .account
                } else if let issue = error as? SyncIssue {
                    switch issue {
                    case .unresolved: remedy = .conflicts
                    case .readOnly: remedy = .account
                    case .transferBudget, .originalLimit, .waitingForDownload, .missing, .protected,
                        .lfsAccessDenied:
                        remedy = .assets
                    case .historyRewritten, .reviewRequired, .unbound: remedy = .connect
                    case .incompleteMigration: remedy = .locations
                    default: break
                    }
                }
                problem = error.localizedDescription
            }
            guard !closed else { task = nil; return }
            if synchronization {
                schedule.finished(time: Date(), failed: failed, jitter: .random(in: 0.9...1.1), offline: offline)
            }
            operationID = nil
            await refresh()
            operationTitle = nil
            preparingConnection = false
            progress = nil
            task = nil
            busy = false
            guard !closed else { return }
            arm()
            Self.refreshWindows(library.root)
            if manualQueued {
                manualQueued = false
                if binding?.paused == false { synchronize() }
            }
        }
    }

    /// Preview sheets, the legacy read-only source and the main document
    /// window can own tasks outside perform(). Keep their original scope
    /// through every suspension. Logout, relocation and sleep cancel them too.
    func withDependentTransfer<T: Sendable>(
        owner: DownloadOwner, _ action: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        guard !closed, !sleeping, owner == downloadOwner else { throw CancellationError() }
        let epoch = transferEpoch, ticket = UUID()
        let request = Task { @MainActor in
            try Task.checkCancellation()
            guard self.transferEpoch == epoch, self.downloadOwner == owner else { throw CancellationError() }
            return try await DownloadOwner.$current.withValue(owner) { try await action() }
        }
        dependents[ticket] = { request.cancel() }
        dependentCount = dependents.count
        defer {
            dependents[ticket] = nil
            dependentCount = dependents.count
        }
        return try await withTaskCancellationHandler {
            let result = try await request.value
            try Task.checkCancellation()
            guard !closed, !sleeping, transferEpoch == epoch, downloadOwner == owner else {
                throw CancellationError()
            }
            return result
        } onCancel: {
            request.cancel()
        }
    }

    private func invalidateDependentTransfers() {
        transferEpoch = UUID()
        for cancel in dependents.values { cancel() }
    }

    func cancel() {
        manualQueued = false
        task?.cancel()
    }

    static func refreshWindows(_ root: URL) {
        for window in AppDelegate.windows.allObjects where window.library?.root == root {
            window.scheduleRefresh()
        }
    }

    func synchronize(manual: Bool = true) {
        guard !sleeping, !manual || canRequestSync else { return }
        if busy { if manual { manualQueued = true }; return }
        if manual { schedule.receive(.manual, time: .now) }
        perform("正在同步", synchronization: true) {
            let coordinator = try self.coordinator()
            let status = try await coordinator.synchronize()
            self.revision += 1
            self.displayedRevision = self.revision
            self.summary = status
            if status.conflicts.isEmpty {
                try await coordinator.downloadPinned()
                if status.phase == .synced { self.feedback = "已核对 GitHub 和本机版本。" }
            }
        }
    }

    func pause(disconnect: Bool = false) {
        cancel()
        invalidateDependentTransfers()
        let owner = downloadOwner
        Task {
            do {
                try await library.pauseCloud(true, disconnect: disconnect)
                if disconnect { await PublicDownloads.shared.freeze(owner) }
                await refresh()
                feedback = disconnect ? "已停止连接。本机资料和原账号的待传修改已保留。" : "已暂停同步。"
            } catch { problem = error.localizedDescription }
        }
    }

    func resume() {
        run("正在核对仓库和历史") { service in
            try await service.reconnect()
            try await service.synchronize()
            try await service.downloadPinned()
        }
    }

    func saved() {
        guard !closed else { return }
        schedule.receive(.edit, time: Date())
        Task { await refresh() }
    }

    func suspendForSleep() {
        guard !closed, !sleeping else { return }
        sleeping = true
        nextAutomaticCheck = nil
        timer?.cancel()
        stream?.cancel()
        currentSubscription = nil
        eventConnected = false
        events?.suspend()
        invalidateDependentTransfers()
        cancel()
    }

    /// Timers and event subscriptions stay suspended throughout termination.
    /// Do not reconnect, start another poll, or hydrate unrelated pinned files.
    func sendBeforeQuit(expected: UUID) async throws {
        if let task { await task.value }
        try Task.checkCancellation()
        let state = try await library.cloudSummary()
        guard state.hasPendingChanges else { return }
        guard sleeping, !closed, state.binding?.id == expected, binding?.id == expected,
            state.binding?.paused == false, state.binding?.disconnected == false,
            state.binding?.repository.canWrite == true, canRequestSync
        else { throw SyncIssue.changed }
        let service = try coordinator()
        let status = try await DownloadOwner.$current.withValue(downloadOwner) {
            try await service.synchronize()
        }
        guard !status.hasPendingChanges, status.conflicts.isEmpty else { throw SyncIssue.unresolved }
    }

    func wake() {
        guard !closed else { return }
        sleeping = false
        events?.resume()
        observeEvents()
        signal(.wake)
    }

    func powerOrActivityChanged() { arm() }

    func signal(_ event: CloudSchedule.Signal) {
        if event == .online { lastRequestOffline = false }
        schedule.receive(event, time: Date())
        arm()
    }

    private var automatic: Bool {
        guard let binding else { return false }
        return !closed && !sleeping && !binding.paused && !binding.disconnected && binding.options.automatic
            && online && canUseAccount && !needsLogin
    }

    private func arm() {
        timer?.cancel()
        nextAutomaticCheck = nil
        guard automatic, !busy else { return }
        if schedule.lastCheck == nil && schedule.urgent == nil {
            // A first connection can complete after the launch signal.
            schedule.receive(.launch, time: Date())
        }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard
            let date = schedule.next(
                lowPower: lowPower, active: NSApp.isActive, serverDeadline: binding?.retryAfter)
        else { return }
        nextAutomaticCheck = date
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, min(86400, date.timeIntervalSinceNow)))) } catch {
                return
            }
            guard !Task.isCancelled, let self, automatic, !busy else { return }
            if date.timeIntervalSinceNow > 0.25 { arm(); return }
            synchronize(manual: false)
        }
    }

    private func observeEvents() {
        let target: CloudSubscription?
        if automatic, supportsEvents, let binding, binding.options.events,
            let config = CloudAuthConfiguration.load(), config.eventsEnabled,
            config.context == binding.credentialContext, account?.credentialContext == binding.credentialContext
        {
            target = .init(
                installationID: binding.repository.installationID,
                repositoryID: binding.key.repositoryID, branch: binding.key.branch)
        } else {
            target = nil
        }
        guard target != currentSubscription else { return }
        stream?.cancel()
        currentSubscription = target
        eventConnected = false
        guard let target, let account else { return }
        let userID = account.userID, context = account.credentialContext, sessionID = account.sessionID
        stream = Task { [weak self] in
            do {
                let events = await CloudAuth.shared.events(
                    userID: userID, subscriptions: [target],
                    expectedContext: context, expectedSessionID: sessionID)
                for try await event in events {
                    guard !Task.isCancelled, let self, currentSubscription == target else { break }
                    switch event.kind {
                    case "connected": eventConnected = true
                    case "offline": eventConnected = false
                    case "changed", "resync-required": signal(.event)
                    default: break
                    }
                }
            } catch { /* The independent conditional poll stays armed. */  }
            if !Task.isCancelled, let self, self.currentSubscription == target {
                self.eventConnected = false
                self.currentSubscription = nil
            }
        }
    }

    func shutdown() {
        closed = true
        invalidateDependentTransfers()
        operationID = nil
        cancel()
        timer?.cancel()
        stream?.cancel()
        events?.stop()
        events = nil
    }
}
