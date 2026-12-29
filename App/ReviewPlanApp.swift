import AppKit
import StudyCanvas
import StudyCore
import StudyStore
import SwiftUI

@main
struct ReviewPlanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        WindowGroup("ReviewPlan") {
            MainWindow()
                .frame(minWidth: 640, minHeight: 450)
        }
        .defaultSize(width: 1170, height: 770)
        .commands {
            SidebarCommands()
            SoftwareUpdateCommands()
            WorkspaceCommands()
            AtlasCommands()
            StudyBoardCommands()
        }
        Settings { CloudSettings() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let windows = NSHashTable<Session>.weakObjects()

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if LibraryLocation.profile.hasPrefix("Tests-"),
            let appearance = ProcessInfo.processInfo.environment["REVIEW_PLAN_DARK"]
        {
            NSApp.appearance = NSAppearance(named: appearance == "1" ? .darkAqua : .aqua)
        }
        #endif
        Task {
            await Self.awaitPreviousInstance()
            ReviewReminders.shared.resume()
            BackupCenter.shared.start()
            SoftwareUpdater.shared.start()
        }
    }

    /// Launch Services may bring up the replacement before the previous
    /// process has closed. Keep its library actors and timers dormant.
    static func awaitPreviousInstance() async {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--reviewplan-upgrade-from"), index + 1 < args.count,
            let pid = Int32(args[index + 1]), pid > 1, pid != ProcessInfo.processInfo.processIdentifier,
            let old = NSRunningApplication(processIdentifier: pid),
            old.bundleIdentifier == Bundle.main.bundleIdentifier,
            old.bundleURL?.resolvingSymlinksInPath().path == Bundle.main.bundleURL.resolvingSymlinksInPath().path
        else { return }
        while !old.isTerminated && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let sessions = Self.windows.allObjects
        let update = SoftwareUpdater.shared
        update.beforeTermination()
        CloudCenter.shared.prepareToQuit()
        Task {
            var canQuit = true
            for session in sessions {
                if let work = session.operation { await work.value }
                let saved = await session.flush()
                if !saved || session.classroom.hasUnfinishedWork { canQuit = false }
            }
            if !canQuit && !update.restartRequested {
                let alert = NSAlert()
                alert.messageText = "还有未保存的更改"
                alert.informativeText = "请先完成或取消进行中的编辑、录音和课堂资料处理，并处理未保存的更改。"
                alert.runModal()
            }
            var failure: Error?
            // An update already has a durable local queue. It must never start
            // an upload in the background or present a modal during idle install.
            if canQuit && !update.restartRequested {
                canQuit = await QuitSyncDecision().confirm()
            }
            if canQuit && update.restartRequested {
                do { try await update.completeInstallation() } catch {
                    failure = error
                    canQuit = false
                }
            }
            if canQuit {
                await BackupCenter.shared.shutdown()
                await CloudCenter.shared.shutdown()
            } else {
                CloudCenter.shared.cancelQuit()
                update.terminationCancelled(failure)
            }
            sender.reply(toApplicationShouldTerminate: canQuit)
        }
        return .terminateLater
    }
}

private struct WorkspaceKey: FocusedValueKey { typealias Value = Session }
extension FocusedValues {
    var workspace: Session? {
        get { self[WorkspaceKey.self] }
        set { self[WorkspaceKey.self] = newValue }
    }
}

extension Session {
    var focusCommand: String {
        if isFocused { return "恢复分栏" }
        return mode == .board && lesson != nil ? "专注画布" : "专注阅读"
    }
}

@MainActor struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspace) var session
    private var hasTarget: Bool { session != nil && session?.busy == nil }
    private var study: Session? {
        guard let session, session.activeAtlas == nil, session.studyArea == nil, session.ready else { return nil }
        return session
    }
    private var progress: ProgressEntry? {
        guard let study, let id = study.block?.id else { return nil }
        return study.personal.entry(id)
    }
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("打开资料库…") { session?.openFolder() }.keyboardShortcut("o").disabled(!hasTarget)
            Button("导入资料…") { session?.chooseFiles() }.keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!hasTarget)
            Button("导入私人课堂资料…") { session?.chooseClassroomFiles() }
                .keyboardShortcut("i", modifiers: [.command, .option]).disabled(!hasTarget)
            Button("我的资料库") { session?.open(.personal) }.disabled(!hasTarget)
            Button("试用示例") { session?.open(.example) }.disabled(!hasTarget)
            Divider()
            Button("GitHub 与同步…") { session?.showCloud() }
                .keyboardShortcut("g", modifiers: [.command, .option]).disabled(!hasTarget)
            Button(session?.cloud?.busy == true ? "完成后再同步" : "立即同步") { session?.cloud?.synchronize() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!hasTarget || session?.cloud?.canRequestSync != true)
            Button("资料库位置…") { session?.showCloud(.locations) }.disabled(!hasTarget)
            Button("下载管理…") { session?.showCloud(.downloads) }
                .keyboardShortcut("j", modifiers: [.command, .option]).disabled(!hasTarget)
            Button("检查资料更新…") { session?.panel = .github }
                .disabled(session?.ready != true || session?.sample == true)
            Button("重新扫描") { session?.rescan() }.keyboardShortcut("r")
                .disabled(session?.ready != true)
            Divider()
            Button("导出课次 PDF…") { study?.exportLessonPDF() }.disabled(study?.lesson == nil)
            Button("分享资料包…") { session?.export(full: false) }.disabled(session?.ready != true)
            Button("完整私人备份…") { session?.export(full: true) }.disabled(session?.ready != true)
            Button("恢复私人备份…") { session?.previewRestore() }.disabled(!hasTarget)
            Button("查看恢复点…") { session?.showHistory() }.disabled(session?.ready != true)
        }
        CommandMenu("学习") {
            Button(session?.activeAtlas == nil ? "搜索所有资料" : "查找资料") {
                if let atlas = session?.activeAtlas {
                    atlas.wantsSearchFocus = true
                } else if session?.studyArea != nil {
                    session?.panel = .quickFind
                } else {
                    session?.focusSearch = true
                }
            }.keyboardShortcut("f")
                .disabled(session?.ready != true)
            Button("快速查找…") { session?.panel = .quickFind }
                .keyboardShortcut("o", modifiers: [.command, .shift]).disabled(session?.ready != true)
            Button("今日复习") { session?.panel = .review(nil) }
                .keyboardShortcut("2").disabled(session?.ready != true)
            ForEach(LearningArea.allCases) { area in
                Button(area.workspaceName) { session?.showStudy(area) }
                    .keyboardShortcut(KeyEquivalent(area.shortcut)).disabled(session?.ready != true)
            }
            Divider()
            Button(session?.focusCommand ?? "专注阅读") { study?.hideColumns() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(study?.lesson == nil && study?.isFocused != true)
            ReadingZoomItems(session: study, keyCommands: true)
            Divider()
            Button("新建课程…") { study?.panel = .name(.create(.course, "课程")) }
                .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(study?.writable != true)
            Button("重命名课次…") { study?.renameSelection() }
                .disabled(study?.selection.isEmpty != false || study?.writable != true)
            Button("移入回收站") { if let study { study.askTrash(study.selection) } }
                .disabled(study?.selection.isEmpty != false || study?.writable != true)
            Divider()
            Button(study?.mode == .board ? "切换到阅读" : "切换到画布") {
                if let study { study.changeMode(study.mode == .read ? .board : .read) }
            }.keyboardShortcut("b", modifiers: [.command, .option]).disabled(study?.lesson == nil)
            Button("编辑课程内容…") { study?.edit(note: false) }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(
                    study?.block == nil || study?.writable != true
                        || study?.module?.header.isReadOnly == true
                )
            Button("写个人备注…") { study?.edit(note: true) }.keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(study?.block == nil)
            Button(progress?.favorite == true ? "取消收藏" : "收藏") {
                if let id = study?.block?.id { study?.update(id) { $0.favorite.toggle() } }
            }.keyboardShortcut("d").disabled(study?.block == nil)
            Button("标记已掌握") {
                if let id = study?.block?.id { study?.update(id) { $0.mastery = .mastered } }
            }.keyboardShortcut("k").disabled(progress == nil || progress?.mastery == .mastered)
            Button("添加附件…") { study?.chooseFiles(attachment: true) }
                .disabled(study?.lesson == nil || study?.writable != true)
        }
    }
}
