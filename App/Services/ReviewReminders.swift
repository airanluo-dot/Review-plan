import AppKit
import Observation
import StudyStore
import SwiftUI
import UserNotifications

/// Device-local only. Pending requests contain no course names, terms, event
/// IDs or account details. All libraries share one notification per civil day.
@MainActor @Observable
final class ReviewReminders {
    static let shared = ReviewReminders()

    private struct Preferences: Codable {
        var enabled = false
        var minuteOfDay = 9 * 60
        var firstDue = [String: Date]()
        var scheduled = [String: Date]()
    }

    private struct Version: Equatable {
        let generation: UUID
        let events: Int
        let learning: UUID?
    }

    private let key = "ReviewPlan.\(LibraryLocation.profile).ReviewReminders"
    private var preferences: Preferences
    private(set) var message: String?
    private(set) var requesting = false
    private(set) var next: Date?
    var enabled: Bool { preferences.enabled }

    @ObservationIgnored private var versions = [String: Version]()
    @ObservationIgnored private var observers = [NSObjectProtocol]()
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var worker: Task<Void, Never>?

    private init() {
        preferences =
            UserDefaults.standard.data(forKey: key).flatMap {
                try? JSONDecoder().decode(Preferences.self, from: $0)
            } ?? Preferences()
        for notification in [
            NSApplication.didBecomeActiveNotification, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
            .NSSystemClockDidChange,
        ] {
            observers.append(
                NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) {
                    [weak self] _ in Task { @MainActor in self?.resume() }
                })
        }
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.resume() } })
    }

    private func save() {
        if let data = try? JSONEncoder().encode(preferences) { UserDefaults.standard.set(data, forKey: key) }
    }

    var time: Date {
        get {
            // A fixed neutral day avoids resetting a chosen time in a local DST gap.
            let calendar = Calendar.current
            let base = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
            return calendar.date(byAdding: .minute, value: preferences.minuteOfDay, to: base) ?? base
        }
        set {
            let calendar = Calendar.current
            preferences.minuteOfDay =
                calendar.component(.hour, from: newValue) * 60
                + calendar.component(.minute, from: newValue)
            save()
            if enabled { reschedule() }
        }
    }

    func setEnabled(_ value: Bool) {
        guard !requesting else { return }
        message = nil
        guard !LibraryLocation.profile.hasPrefix("Tests-") else {
            message = "隔离测试不会申请系统通知权限。"
            return
        }
        if !value {
            preferences.enabled = false
            preferences.firstDue.removeAll()
            versions.removeAll()
            next = nil
            save()
            reschedule()
            return
        }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                let accepted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                guard accepted else { message = Self.denied; return }
                preferences.enabled = true
                save()
                resume()
            } catch {
                message = "无法开启通知。\(error.localizedDescription) 仍可使用今日复习。"
            }
        }
    }

    private static let denied = "macOS 未允许通知。可在系统设置的“通知”中允许 ReviewPlan。今日复习仍然可用。"

    func resume() {
        guard enabled else { return }
        for window in AppDelegate.windows.allObjects where !window.closing { refresh(window) }
        reschedule()
    }

    func refresh(_ session: Session) {
        guard enabled, !session.sample, let id = session.access?.location.id, let snapshot = session.snapshot
        else { return }
        let personal = session.personal
        let learning = session.learning
        let version = Version(
            generation: snapshot.generation, events: personal.reviewEvents.count, learning: session.learningRevision
        )
        guard versions[id] != version else { return }
        versions[id] = version
        let catalog = snapshot.catalog
        Task {
            do {
                let first = try await Task.detached(priority: .utility) {
                    let reviews = try ReviewReminderPlan.firstDue(
                        catalog: catalog, personal: personal, english: learning.english)
                    return try [reviews, learning.firstCardDue()].compactMap { $0 }.min()
                }.value
                guard enabled, versions[id] == version else { return }
                preferences.firstDue[id] = first
                save()
                reschedule()
            } catch {
                guard versions[id] == version else { return }
                versions[id] = nil
                message = "未能重新计算提醒，请重新扫描资料库。"
            }
        }
    }

    private func reschedule() {
        guard !LibraryLocation.profile.hasPrefix("Tests-") else { return }
        pendingRefresh = true
        guard worker == nil else { return }
        worker = Task {
            while pendingRefresh {
                pendingRefresh = false
                await reconcile()
            }
            worker = nil
        }
    }

    private func reconcile() async {
        let center = UNUserNotificationCenter.current()
        let prefix = key + "."
        let existing = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }
        let delivered = await center.deliveredNotifications().filter { $0.request.identifier.hasPrefix(prefix) }
        let authorization = await center.notificationSettings().authorizationStatus
        guard !pendingRefresh else { return }

        let now = Date(), calendar = Calendar.current
        let allowed = authorization == .authorized || authorization == .provisional
        let first = enabled && allowed ? preferences.firstDue.values.min() : nil
        message = enabled && !allowed ? Self.denied : nil
        // A notification may already have been dismissed. Keep recent elapsed
        // slots so changing the time or reopening the app cannot send it twice.
        var records = preferences.scheduled.filter { $0.value <= now && now.timeIntervalSince($0.value) < 172800 }
        for item in delivered where calendar.isDate(item.date, inSameDayAs: now) {
            records[ReviewReminderPlan.key(item.date, calendar: calendar)] = item.date
        }
        let dates = ReviewReminderPlan.dates(
            firstDue: first, minuteOfDay: preferences.minuteOfDay, now: now, calendar: calendar,
            attempted: Set(records.keys))
        let target = Dictionary(
            uniqueKeysWithValues: dates.map {
                (prefix + ReviewReminderPlan.key($0, calendar: calendar), $0)
            })
        let obsolete = existing.compactMap { target[$0.identifier] == nil ? $0.identifier : nil }
        if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: obsolete) }
        if first == nil || calendar.startOfDay(for: first ?? now) > now {
            center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier })
        }
        next = nil
        for date in dates {
            guard !pendingRefresh else { return }
            let day = ReviewReminderPlan.key(date, calendar: calendar)
            let identifier = prefix + day
            let old = existing.first { $0.identifier == identifier }?.trigger as? UNCalendarNotificationTrigger
            if old?.nextTriggerDate() != date {
                let content = UNMutableNotificationContent()
                content.title = "今日复习"
                content.body = "今天有待复习的内容。打开 ReviewPlan 查看。"
                let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                do {
                    try await center.add(.init(identifier: identifier, content: content, trigger: trigger))
                } catch {
                    message = "有提醒未能安排。\(error.localizedDescription)"
                    continue
                }
            }
            records[day] = date
            if next == nil { next = date }
        }
        preferences.scheduled = records
        save()
    }
}

struct ReviewReminderSettings: View {
    private let reminders = ReviewReminders.shared

    var body: some View {
        Form {
            Section {
                Toggle(
                    "在这台 Mac 上提醒复习",
                    isOn: Binding(get: { reminders.enabled }, set: reminders.setEnabled)
                )
                .disabled(reminders.requesting)
                .accessibilityIdentifier("reviewReminder.enabled")
                DatePicker(
                    "每日提醒时间",
                    selection: Binding(get: { reminders.time }, set: { reminders.time = $0 }),
                    displayedComponents: .hourAndMinute
                )
                .disabled(!reminders.enabled)
                if let next = reminders.next {
                    LabeledContent("下次提醒", value: next.formatted(date: .abbreviated, time: .shortened))
                }
                if let message = reminders.message { Text(message).foregroundStyle(.secondary) }
            } header: {
                Text("复习与提醒")
            } footer: {
                Text("有到期或逾期内容时，按本机时间每天最多提醒一次。所有资料库共用一条通知，示例资料除外。通知不含课程和词条内容。")
            }
            Section("今日复习") {
                Text("从资料库边栏或“学习”菜单进入今日复习。记录反馈后，ReviewPlan 会建议下次复习时间。手动标记掌握不会增加复习次数。")
                Text("复习记录保存在本机。课程反馈可通过“GitHub 与同步”中的学习进度选项同步到私有仓库。英语练习与私人卡片仅在本机参与提醒。")
            }
        }
        .formStyle(.grouped)
        .onAppear { reminders.resume() }
    }
}
