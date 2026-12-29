import AppKit
import Observation
import StudyCore
import StudyStore

struct BackupPreferences: Codable, Sendable {
    var version = 1
    var enabled = false
    var folder: BackupFolder?
    var frequency = BackupFrequency.daily
    var retaining = 7
    var encrypted = false
    var useKeychain = false
    var protectionID = UUID()
    var status: BackupStatus?
    var requiresCheck: Bool?

    /// Resolve the chosen protection before opening a destination. A failed
    /// Keychain request must never fall back to memory or an unencrypted job.
    func protection(sessionPassword: String?, readPassword: (UUID) throws -> String = BackupKeychain.read)
        throws -> BackupProtection
    {
        guard encrypted else {
            guard !useKeychain else { throw ContentError("加密备份", "备份设置不一致，请重新核对保护方式。") }
            return .unencrypted
        }
        let password = useKeychain ? try readPassword(protectionID) : sessionPassword
        guard let password, !password.isEmpty else {
            throw ContentError("加密备份", "请重新设置本次打开期间的备份口令。未写入明文副本。")
        }
        return .password(password)
    }

    var next: Date? {
        guard enabled else { return nil }
        if requiresCheck == true { return .now }
        return status.map { frequency.next(after: $0.checked) } ?? .now
    }
}

/// One local scheduler per process. It can service a registered library even
/// when its window is closed, but never opens a remote source or downloads data.
@MainActor @Observable
final class BackupCenter {
    static let shared = BackupCenter()
    private(set) var settings = [String: BackupPreferences]()
    private(set) var running = Set<String>()
    private(set) var unreadable = Set<String>()
    private(set) var issue = [String: String]()
    private(set) var message = [String: String]()
    private(set) var libraries = [LibraryLocation]()
    var busy: Bool { !running.isEmpty }

    @ObservationIgnored private var passwords = [String: String]()
    @ObservationIgnored private var retry = [String: Date]()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var jobs = [String: Task<Void, Never>]()

    private func key(_ id: String) -> String { "ReviewPlan.\(LibraryLocation.profile).backups.\(id)" }

    func refresh() {
        libraries = LibraryLocation.saved
        for location in libraries where settings[location.id] == nil {
            let id = location.id
            guard let raw = UserDefaults.standard.object(forKey: key(id)) else {
                settings[id] = BackupPreferences()
                continue
            }
            guard let data = raw as? Data,
                let value = try? PropertyListDecoder().decode(BackupPreferences.self, from: data),
                value.version == 1, (1...90).contains(value.retaining),
                !value.enabled || value.folder != nil, !value.useKeychain || value.encrypted
            else {
                unreadable.insert(id)
                issue[id] = "无法读取原备份设置。已停止自动备份并保留原设置，请检查应用版本。"
                continue
            }
            settings[id] = value
        }
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        Task.detached(priority: .utility) { BackupVerification.removeInterruptedPreviews() }
        timer = Task {
            while !Task.isCancelled {
                for location in libraries {
                    let id = location.id
                    if let next = settings[id]?.next, next <= .now, (retry[id] ?? .distantPast) <= .now {
                        backup(location, force: false)
                    }
                }
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
    }

    func shutdown() async {
        timer?.cancel()
        timer = nil
        let work = Array(jobs.values)
        for job in work { job.cancel() }
        for job in work { await job.value }
        passwords.removeAll()
    }

    func cancel(_ id: String) { jobs[id]?.cancel() }

    func nextCheck(_ id: String) -> Date? {
        guard let next = settings[id]?.next else { return nil }
        return max(next, retry[id] ?? .distantPast)
    }

    func update(_ id: String, changing: (inout BackupPreferences) throws -> Void) {
        guard !running.contains(id), var value = settings[id] else { return }
        do {
            try changing(&value)
            try save(value, id: id)
            issue[id] = nil
            message[id] = nil
            retry[id] = nil
        } catch { issue[id] = error.localizedDescription }
    }

    private func save(_ value: BackupPreferences, id: String) throws {
        guard !unreadable.contains(id) else { throw ContentError("备份", "备份设置不可用") }
        let data = try PropertyListEncoder().encode(value)
        UserDefaults.standard.set(data, forKey: key(id))
        settings[id] = value
    }

    func chooseFolder(_ id: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择备份文件夹"
        panel.message = "选择独立的受保护目录。请勿选用资料库、网盘、同步目录或源码仓库。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update(id) {
            $0.folder = try BackupFolder(url)
            $0.status = nil
        }
    }

    func setEncryption(_ id: String, password: String?, keychain: Bool) {
        guard let old = settings[id] else { return }
        run(id) {
            var next = old
            next.protectionID = UUID()
            next.encrypted = password != nil
            next.useKeychain = keychain && password != nil
            next.requiresCheck = true
            let key = next.protectionID
            if let password, next.useKeychain {
                try await Task.detached { try BackupKeychain.save(password, id: key) }.value
            }
            do {
                try Task.checkCancellation()
                try self.save(next, id: id)
            } catch {
                if next.useKeychain { try? await Task.detached { try BackupKeychain.remove(key) }.value }
                throw error
            }
            self.passwords[id] = next.useKeychain ? nil : password
            if old.useKeychain {
                do { try await Task.detached { try BackupKeychain.remove(old.protectionID) }.value } catch {
                    throw ContentError("钥匙串", "新设置已生效，但无法移除旧口令。请在“钥匙串访问”中核对 ReviewPlan 自动备份项目。")
                }
            }
        }
    }

    func backup(_ location: LibraryLocation, force: Bool) {
        let id = location.id
        guard let value = settings[id], let folder = value.folder, force || value.enabled else { return }
        run(id) {
            let password = self.passwords[id]
            let protection = try await Task.detached {
                try value.protection(sessionPassword: password)
            }.value
            for session in AppDelegate.windows.allObjects where session.access?.location.id == id {
                guard session.operation == nil, await session.flush() else {
                    throw ContentError("备份", "还有未保存的更改，请完成当前编辑或处理冲突后重试。")
                }
            }
            let url = try await Task.detached { try folder.resolve() }.value
            defer { url.stopAccessingSecurityScopedResource() }
            let access = try await Task.detached { try location.open() }.value
            defer { withExtendedLifetime(access) {} }
            try Task.checkCancellation()
            let inventory = try await access.library.offlineInventory()
            guard inventory.missing.isEmpty else { throw SyncIssue.waitingForDownload(inventory.missing.sorted()) }
            let result = try await access.library.automaticBackup(
                in: url, retaining: value.retaining, protection: protection, protectionID: value.protectionID,
                force: force, validateBoard: BackupPanel.validateBoard)
            var next = value
            next.status = result
            next.requiresCheck = nil
            try self.save(next, id: id)
            self.message[id] = result.unchanged ? "资料没有变化，沿用上次备份。" : "已备份并校验。"
            if result.retainedModifiedCopies > 0 {
                self.message[id] = "备份已完成。另有 \(result.retainedModifiedCopies) 份旧副本已变动或不可访问，未清理。"
            }
        }
    }

    func verify(_ id: String) {
        guard let selection = BackupPanel.choose() else { return }
        run(id) {
            let result = try await BackupVerification.check(
                selection.url, password: selection.password, validateBoard: BackupPanel.validateBoard)
            self.message[id] =
                "已验证 \(result.date.formatted()) 的备份。含 \(result.lessons) 个课次、\(result.originals) 份原件、\(result.records) 条个人记录、\(result.reviews) 次复习和 \(result.boards) 张画布。现用资料库未更改。"
        }
    }

    private func run(_ id: String, operation: @escaping @MainActor () async throws -> Void) {
        guard running.insert(id).inserted else { return }
        issue[id] = nil
        message[id] = nil
        jobs[id] = Task {
            defer {
                running.remove(id)
                jobs[id] = nil
            }
            do {
                try await operation()
                retry[id] = nil
            } catch {
                retry[id] = .now.addingTimeInterval(15 * 60)
                if Task.isCancelled {
                    message[id] = "已停止。现有备份已保留。"
                } else {
                    issue[id] = error.localizedDescription
                    for session in AppDelegate.windows.allObjects
                    where session.access?.location.id == id && session.notice == nil {
                        session.notice = "备份未完成。请在“备份与恢复”中查看详情。"
                    }
                }
            }
        }
    }
}
