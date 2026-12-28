import AppKit
import Network
import Observation
import StudyStore

@MainActor @Observable
final class CloudCenter {
    static let shared = CloudCenter()
    private(set) var models = [String: CloudModel]()
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var terminating = false
    private var online = true

    func attach(_ access: Access) -> CloudModel {
        let id = access.location.id
        if let existing = models[id], existing.library.root == access.library.root { return existing }
        models[id]?.shutdown()
        let model = CloudModel(access: access)
        models[id] = model
        model.online = online
        if terminating { model.suspendForSleep() }
        Task { await model.accountChanged() }
        return model
    }

    func start() {
        guard !started else { return }
        started = true
        Task { try? await DownloadBudget.shared.configure(DownloadPreferences.current) }
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.online != available else { return }
                self.online = available
                for value in self.models.values {
                    value.online = available
                    if available { value.signal(.online) }
                    Task { await value.refresh() }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "ReviewPlan.sync.path"))
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.suspendForSleep() }
            })
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.wake() }
            })
        for notification in [NSApplication.didResignActiveNotification, .NSProcessInfoPowerStateDidChange] {
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: notification, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.reschedule() }
                })
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.signal(.foreground) }
            })
        // Resume all previously connected libraries, including libraries not
        // currently frontmost. Never enumerate unrelated filesystem locations.
        Task {
            let saved = await Task.detached { LibraryLocation.saved }.value
            for location in saved where models[location.id] == nil && location.kind != .example {
                if let access = await Task.detached(operation: { () -> Access? in
                    let file = location.privateDirectory.appendingPathComponent("Cloud/binding.json")
                    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
                    return try? location.open()
                }).value {
                    _ = attach(access)
                }
            }
        }
    }

    private func suspendForSleep() {
        for model in models.values { model.suspendForSleep() }
    }
    private func wake() {
        guard !terminating else { return }
        for model in models.values { model.wake() }
    }
    private func reschedule() {
        for model in models.values { model.powerOrActivityChanged() }
    }
    func signal(_ signal: CloudSchedule.Signal) {
        for model in models.values { model.signal(signal) }
    }
    func reloadAccount() {
        for model in models.values { Task { await model.accountChanged() } }
    }
    func prepareToQuit() {
        terminating = true
        // A paused pre-export or trash download may otherwise keep the
        // document operation waiting forever while AppKit is trying to quit.
        suspendForSleep()
    }

    func cancelQuit() {
        terminating = false
        wake()
    }

    func shutdown() async {
        terminating = true
        monitor.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
        var owners: Set<DownloadOwner> = [.local(profile: LibraryLocation.profile)]
        for model in models.values {
            owners.insert(model.downloadOwner)
            owners.insert(model.unboundDownloadOwner)
            model.shutdown()
        }
        for owner in owners { await PublicDownloads.shared.freeze(owner, forgetRemembered: false) }
    }
}

enum DownloadPreferences {
    static var key: String { "ReviewPlan.\(LibraryLocation.profile).DownloadLimits" }
    static var current: DownloadSettings {
        guard let bytes = UserDefaults.standard.data(forKey: key),
            let value = try? JSONDecoder().decode(DownloadSettings.self, from: bytes),
            (1...3).contains(value.files), (1...256).contains(value.connections),
            (0...1024).contains(value.speedMiB)
        else { return .init() }
        return value
    }
    static func save(_ value: DownloadSettings) async throws {
        try await DownloadBudget.shared.configure(value)
        UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: key)
    }
}
