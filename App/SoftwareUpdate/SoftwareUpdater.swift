import AppKit
import Observation
import StudyStore
import SwiftUI

/// The three preferences describe increasing levels of automation. Turning
/// off an earlier level immediately turns off its dependent levels.
struct UpdatePreferences: Equatable, Codable {
    var checks = true
    var downloads = true
    var idleInstallation = false

    mutating func setChecks(_ value: Bool) {
        checks = value
        if !value { downloads = false; idleInstallation = false }
    }
    mutating func setDownloads(_ value: Bool) {
        downloads = value && checks
        if !downloads { idleInstallation = false }
    }
    mutating func setIdle(_ value: Bool) { idleInstallation = value && checks && downloads }

    var normalized: Self {
        .init(
            checks: checks, downloads: checks && downloads,
            idleInstallation: checks && downloads && idleInstallation)
    }
}

struct UpdateTiming {
    static let interval: TimeInterval = 12 * 60 * 60
    static let idle: TimeInterval = 5 * 60
    static func shouldCheck(_ last: Date?, retry: Date?, now: Date) -> Bool {
        if let retry, retry > now && retry.timeIntervalSince(now) <= 86_400 { return false }
        guard let last else { return true }
        return now < last || now.timeIntervalSince(last) >= interval
    }
    static func canInstall(
        _ preferences: UpdatePreferences, inactive: Date?, now: Date,
        ready: Bool, occupied: Bool
    ) -> Bool {
        guard preferences.normalized.idleInstallation, ready, !occupied, let inactive else { return false }
        return now.timeIntervalSince(inactive) >= idle
    }
}

@MainActor @Observable final class SoftwareUpdater {
    static let shared = SoftwareUpdater()
    enum State: Equatable { case unknown, checking, current, available, downloading, ready, installing, failed }
    private(set) var state = State.unknown
    private(set) var release: SoftwareRelease?
    private(set) var lastCheck: Date?
    private(set) var issue: String?
    private(set) var progress: Double = 0
    private(set) var preferences: UpdatePreferences
    private(set) var retryAfter: Date?
    private(set) var serverLimit: Date?
    private(set) var restartRequested = false
    var selectedSettings = 0
    static let settingsTab = 3
    let version: SoftwareVersion?
    private(set) var selection: SoftwareChannel

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let prefix: String
    @ObservationIgnored private let store: SoftwareUpdateStore
    @ObservationIgnored private var inactiveSince: Date?
    @ObservationIgnored private var loop: Task<Void, Never>?
    private var work: Task<Void, Never>?
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var automaticRun = false
    @ObservationIgnored private var installingInBackground = false
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var observations = [NSObjectProtocol]()
    @ObservationIgnored private var installPayload: ReadySoftwareUpdate?

    init(
        defaults: UserDefaults = .standard, store: SoftwareUpdateStore = .shared,
        version: SoftwareVersion? = SoftwareVersion(bundleInfo: Bundle.main.infoDictionary ?? [:])
    ) {
        self.defaults = defaults
        self.store = store
        let key = "ReviewPlan." + LibraryLocation.profile + ".SoftwareUpdate."
        prefix = key
        self.version = version
        selection = defaults.string(forKey: key + "channel").flatMap(SoftwareChannel.init(rawValue:)) ?? .stable
        if let version, defaults.string(forKey: key + "seenVersion") != version.description {
            defaults.removeObject(forKey: key + "lastCheck")
            defaults.removeObject(forKey: key + "retry")
            defaults.set(version.description, forKey: key + "seenVersion")
        }
        lastCheck = defaults.object(forKey: key + "lastCheck") as? Date
        retryAfter = defaults.object(forKey: key + "retry") as? Date
        serverLimit = defaults.object(forKey: key + "serverLimit") as? Date
        preferences =
            defaults.data(forKey: key + "preferences")
            .flatMap { try? JSONDecoder().decode(UpdatePreferences.self, from: $0) }?.normalized ?? .init()
    }

    var busy: Bool { work != nil || state == .installing }
    var ready: Bool { state == .ready }
    var pending: Bool { release != nil && (state == .ready || state == .available || state == .failed) }
    var allowsCancellation: Bool { state == .checking || state == .downloading }
    var action: String {
        switch state {
        case .installing: "正在安装…"
        case .checking: "正在检查…"
        case .downloading: "正在下载…"
        case .available, .ready: "立即更新"
        case .failed: release == nil ? "重新检查" : "重试更新"
        default: "检查更新"
        }
    }

    var heading: String {
        switch state {
        case .unknown: "检查是否有新版本"
        case .checking: "正在检查新版本…"
        case .current: selection == .stable && version?.beta != nil ? "暂无可升级的正式版" : "ReviewPlan 已是最新版本"
        case .available: "有新版本可用"
        case .downloading: "正在下载更新"
        case .ready: "更新已就绪"
        case .installing: "正在安装更新…"
        case .failed: "暂时无法完成更新"
        }
    }

    func start() {
        guard Bundle.main.bundleIdentifier == SoftwareRelease.bundleID, loop == nil, version != nil,
            !LibraryLocation.profile.hasPrefix("Tests-")
        else { return }
        inactiveSince = NSApp.isActive ? nil : Date()
        let center = NotificationCenter.default
        observations.append(
            center.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.inactiveSince = Date() }
            })
        observations.append(
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.inactiveSince = nil }
            })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            observations.append(
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: name, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.suspended = name == NSWorkspace.willSleepNotification
                        self.inactiveSince = NSApp.isActive ? nil : Date()
                        if self.suspended && self.automaticRun { self.work?.cancel() }
                    }
                })
        }
        loop = Task { [weak self] in
            await self?.recover()
            while !Task.isCancelled {
                await self?.tick()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private func recover() async {
        let channel = selection
        guard let version, let item = try? await store.cached(after: version, selection: channel) else { return }
        let cached = await store.isReady(item, selection: channel)
        guard selection == channel, state == .unknown, work == nil else { return }
        release = item
        state = cached ? .ready : .available
        if !cached && preferences.downloads && (retryAfter ?? .distantPast) <= Date()
            && !UpdateTiming.shouldCheck(lastCheck, retry: retryAfter, now: Date())
        {
            download(item, install: false, automatic: true)
        }
    }

    private func tick() async {
        guard preferences.checks, !suspended, work == nil, !restartRequested else { return }
        let now = Date()
        if state == .failed, let retryAfter, retryAfter <= now {
            check(automatic: true)
            return
        }
        if UpdateTiming.shouldCheck(lastCheck, retry: retryAfter, now: now) {
            check(automatic: true)
            return
        }
        if UpdateTiming.canInstall(
            preferences, inactive: inactiveSince, now: now,
            ready: ready, occupied: occupied || NSApp.isActive), let release
        {
            download(release, install: true, automatic: true)
        }
    }

    var occupied: Bool {
        if NSApp.modalWindow != nil
            || NSApp.windows.contains(where: { $0.attachedSheet != nil || $0.isDocumentEdited })
        {
            return true
        }
        if AppDelegate.windows.allObjects.contains(where: {
            $0.panel != nil || $0.busy != nil || $0.operation != nil || $0.closing || $0.error != nil
                || $0.atlas?.timeDraft != nil || $0.needsCloseProtection
        }) {
            return true
        }
        if BackupCenter.shared.busy { return true }
        if CloudCenter.shared.models.values.contains(where: { $0.busy }) { return true }
        return NSApp.windows.contains { ($0.firstResponder as? NSTextView)?.hasMarkedText() == true }
    }

    func selectChannel(_ next: SoftwareChannel) {
        guard !busy, !restartRequested, selection != next else { return }
        selection = next
        defaults.set(next.rawValue, forKey: prefix + "channel")
        defaults.removeObject(forKey: prefix + "lastCheck")
        defaults.removeObject(forKey: prefix + "retry")
        lastCheck = nil
        retryAfter = nil
        release = nil
        state = .unknown
        progress = 0
        issue = nil
        if preferences.checks && !LibraryLocation.profile.hasPrefix("Tests-") { check(automatic: true) }
    }

    func setPreferences(_ next: UpdatePreferences) {
        let old = preferences
        preferences = next.normalized
        if let bytes = try? JSONEncoder().encode(preferences) {
            defaults.set(bytes, forKey: prefix + "preferences")
        }
        if automaticRun
            && ((!preferences.checks && state == .checking)
                || (!preferences.downloads && state == .downloading))
        {
            work?.cancel()
        }
        if !old.checks && preferences.checks {
            check(automatic: true)
        } else if !old.downloads && preferences.downloads, let release, state == .available {
            download(release, install: false, automatic: true)
        }
        if issue != nil && state == .ready && !preferences.idleInstallation { issue = nil }
    }

    private func mayRequest(automatic: Bool) -> Bool {
        guard !suspended, !restartRequested else { return false }
        let now = Date()
        if let serverLimit, serverLimit > now {
            if !automatic { issue = CloudTransportError.rateLimited(until: serverLimit).localizedDescription }
            return false
        }
        if automatic, let retryAfter, retryAfter > now, retryAfter.timeIntervalSince(now) <= 86_400 { return false }
        return true
    }

    func primaryAction() {
        guard !busy else { return }
        if let release, pending { download(release, install: true, automatic: false) } else { check() }
    }

    func check(automatic: Bool = false) {
        guard !busy, mayRequest(automatic: automatic) else { return }
        guard let version else {
            state = .failed; issue = SoftwareUpdateFailure.invalidApp.localizedDescription; return
        }
        state = .checking
        issue = nil
        run(automatic: automatic) {
            let next = try await self.store.check(after: version, selection: self.selection)
            try Task.checkCancellation()
            self.lastCheck = Date()
            self.defaults.set(self.lastCheck, forKey: self.prefix + "lastCheck")
            self.setRetry(nil)
            self.release = next
            guard let next else { self.state = .current; return }
            if await self.store.isReady(next, selection: self.selection) {
                self.state = .ready
            } else if self.preferences.downloads {
                try await self.retrieve(next)
            } else {
                self.state = .available
            }
        }
    }

    private func download(_ item: SoftwareRelease, install: Bool, automatic: Bool) {
        guard !busy, !suspended, !restartRequested, let version, selection.accepts(item.version) else { return }
        if install, Bundle.main.bundleIdentifier != SoftwareRelease.bundleID {
            issue = "开发与测试版本不支持原位安装。"
            return
        }
        issue = nil
        run(automatic: automatic) {
            if !(await self.store.isReady(item, selection: self.selection)) {
                guard self.mayRequest(automatic: automatic) else { self.state = .available; return }
                try await self.retrieve(item)
            }
            self.state = .ready
            guard install else { return }
            guard !self.occupied, await DownloadBudget.shared.transfers.activeCount == 0 else {
                if !automatic { self.issue = SoftwareUpdateFailure.busy.localizedDescription }
                return
            }
            let payload = try await self.store.prepared(item, after: version, selection: self.selection)
            try Task.checkCancellation()
            guard !self.occupied else { self.issue = SoftwareUpdateFailure.busy.localizedDescription; return }
            if automatic {
                guard !NSApp.isActive, !self.suspended,
                    UpdateTiming.canInstall(
                        self.preferences, inactive: self.inactiveSince, now: Date(),
                        ready: self.ready, occupied: false)
                else { return }
            }
            self.installPayload = payload
            self.installingInBackground = automatic
            self.restartRequested = true
            self.state = .installing
            // AppKit runs a nested event loop for .terminateLater. Enter it
            // from a run-loop source, after this main-actor task has yielded.
            // Otherwise the queued save/install task cannot run on the
            // already occupied main dispatch queue.
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    guard self.restartRequested else { return }
                    guard !self.suspended, !self.occupied,
                        !self.installingInBackground || !NSApp.isActive
                    else {
                        let wasSuspended = self.suspended
                        self.terminationCancelled(SoftwareUpdateFailure.busy)
                        self.suspended = wasSuspended
                        return
                    }
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func retrieve(_ item: SoftwareRelease) async throws {
        state = .downloading
        progress = 0
        let id = runID
        guard let version, selection.accepts(item.version) else { throw SoftwareUpdateFailure.invalidApp }
        try await store.download(item, after: version, selection: selection) { [weak self] count, total in
            Task { @MainActor in
                guard let self, self.runID == id, self.state == .downloading, total > 0 else { return }
                self.progress = min(1, max(0, Double(count) / Double(total)))
            }
        }
        try Task.checkCancellation()
        state = .ready
        setRetry(nil)
    }

    func cancel() { if allowsCancellation { work?.cancel() } }

    private func setRetry(_ date: Date?) {
        retryAfter = date
        defaults.set(date, forKey: prefix + "retry")
        if date == nil {
            serverLimit = nil
            defaults.removeObject(forKey: prefix + "serverLimit")
        }
    }

    private func run(automatic: Bool, action: @escaping @MainActor () async throws -> Void) {
        let previous = release
        automaticRun = automatic
        runID = UUID()
        work = Task {
            defer { self.runID = nil; self.work = nil; self.automaticRun = false }
            do { try await action() } catch is CancellationError {
                if let item = self.release ?? previous {
                    self.release = item
                    self.state = await self.store.isReady(item, selection: self.selection) ? .ready : .available
                } else {
                    self.state = .unknown
                }
                self.issue = "已停止，本机资料保持不变。"
                self.setRetry(Date().addingTimeInterval(3600))
            } catch {
                // Never offer an older cached version after the channel failed
                // an integrity or rollback check.
                if let failure = error as? SoftwareUpdateFailure,
                    [.signature, .manifest, .system, .notNewer, .source].contains(failure)
                {
                    self.release = nil
                }
                self.state = .failed
                let delay = Date().addingTimeInterval(3600)
                if case CloudTransportError.rateLimited(let until) = error {
                    self.serverLimit = until
                    self.defaults.set(until, forKey: self.prefix + "serverLimit")
                    self.issue = error.localizedDescription
                    self.setRetry(max(until, delay))
                } else {
                    switch error {
                    case CloudTransportError.invalidObject:
                        self.issue = SoftwareUpdateFailure.archive.localizedDescription
                    case CloudTransportError.unsafeRoute:
                        self.issue = SoftwareUpdateFailure.source.localizedDescription
                    default:
                        self.issue =
                            (error as? SoftwareUpdateFailure)?.localizedDescription
                            ?? SoftwareUpdateFailure.network.localizedDescription
                    }
                    self.setRetry(delay)
                }
            }
        }
    }

    func beforeTermination() {
        suspended = true
        if !restartRequested { work?.cancel() }
    }

    /// Called only from AppKit's normal terminate-later path, after every
    /// window's text, board and reading position have reached durable storage.
    func completeInstallation() async throws {
        guard restartRequested, let request = installPayload else { throw SoftwareUpdateFailure.interrupted }
        if installingInBackground && (NSApp.isActive || !preferences.idleInstallation) {
            throw SoftwareUpdateFailure.busy
        }
        guard !BackupCenter.shared.busy, await DownloadBudget.shared.transfers.activeCount == 0,
            !AppDelegate.windows.allObjects.contains(where: {
                $0.needsCloseProtection || $0.atlas?.timeDraft != nil || $0.operation != nil || $0.panel != nil
            })
        else { throw SoftwareUpdateFailure.busy }
        try await InstallerConnection().install(
            envelope: request.envelope,
            archive: request.archive, background: installingInBackground, allowBeta: selection == .beta)
    }

    func terminationCancelled(_ error: Error?) {
        suspended = false
        guard restartRequested else { return }
        restartRequested = false
        installPayload = nil
        issue =
            (error as? SoftwareUpdateFailure)?.localizedDescription
            ?? SoftwareUpdateFailure.unsaved.localizedDescription
        state = .ready
        if installingInBackground { inactiveSince = Date().addingTimeInterval(3600) }
        installingInBackground = false
    }
}
