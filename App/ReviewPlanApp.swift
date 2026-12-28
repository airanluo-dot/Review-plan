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
                if !saved { canQuit = false }
            }
            if !canQuit && !update.restartRequested {
                let alert = NSAlert()
                alert.messageText = "还有未保存的更改"
                alert.informativeText = "请先处理窗口中提示的冲突或权限问题。"
                alert.runModal()
            }
            var failure: Error?
            if canQuit && update.restartRequested {
                do { try await update.completeInstallation() } catch {
                    failure = error
                    canQuit = false
                }
            }
            if canQuit {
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

struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspace) var session
    private var hasTarget: Bool { session != nil && session?.busy == nil }
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("打开资料库…") { session?.openFolder() }.keyboardShortcut("o").disabled(!hasTarget)
            Button("导入资料…") { session?.chooseFiles() }.keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!hasTarget)
            Button("我的资料库") { session?.open(.personal) }.disabled(!hasTarget)
            Button("试用示例") { session?.open(.example) }.disabled(!hasTarget)
            Divider()
            Button("GitHub 与同步…") { session?.showCloud() }
                .keyboardShortcut("g", modifiers: [.command, .option]).disabled(!hasTarget)
            Button("立即同步") { session?.cloud?.synchronize() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(session?.cloud?.binding == nil || session?.cloud?.binding?.paused == true)
            Button("资料库位置…") { session?.showCloud(.locations) }.disabled(!hasTarget)
            Button("下载管理…") { session?.showCloud(.downloads) }
                .keyboardShortcut("j", modifiers: [.command, .option]).disabled(!hasTarget)
            Button("检查资料更新…") { session?.panel = .github }
                .disabled(session?.ready != true || session?.sample == true)
            Button("重新扫描") { session?.rescan() }.keyboardShortcut("r")
                .disabled(session?.ready != true)
            Divider()
            Button("分享资料包…") { session?.export(full: false) }.disabled(session?.ready != true)
            Button("完整私人备份…") { session?.export(full: true) }.disabled(session?.ready != true)
            Button("恢复私人备份…") { session?.previewRestore() }.disabled(!hasTarget)
            Button("查看恢复点…") { session?.showHistory() }.disabled(session?.ready != true)
        }
        CommandMenu("学习") {
            Button("搜索所有资料") {
                if let atlas = session?.activeAtlas {
                    atlas.wantsSearchFocus = true
                } else {
                    session?.focusSearch = true
                }
            }.keyboardShortcut("f")
                .disabled(session?.ready != true)
            if session?.activeAtlas == nil {
                Button("专注阅读或恢复分栏") { session?.hideColumns() }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(session?.ready != true || session?.lesson == nil)
                if let session, session.mode == .read, session.lesson != nil {
                    ReadingZoomItems(session: session, keyCommands: true).disabled(!hasTarget)
                }
                Divider()
                Button("新建课程…") { session?.panel = .name(.create(.course, "课程")) }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(session?.writable != true)
                Button("重命名课次…") { session?.renameSelection() }
                    .disabled(session?.selection.isEmpty != false || session?.writable != true)
                Button("移入回收站…") { if let session { session.askTrash(session.selection) } }
                    .disabled(session?.selection.isEmpty != false || session?.writable != true)
                Divider()
                Button("切换阅读与画布") {
                    if let session { session.changeMode(session.mode == .read ? .board : .read) }
                }.keyboardShortcut("b", modifiers: [.command, .option]).disabled(
                    session?.lesson == nil || !hasTarget)
                Button("编辑课程内容…") { session?.edit(note: false) }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                    .disabled(
                        session?.block == nil || session?.writable != true
                            || session?.module?.header.isReadOnly == true
                    )
                Button("写个人备注…") { session?.edit(note: true) }.keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(session?.block == nil || !hasTarget)
                Button("收藏或取消收藏") {
                    if let id = session?.block?.id { session?.update(id) { $0.favorite.toggle() } }
                }.keyboardShortcut("d").disabled(session?.block == nil || !hasTarget)
                Button("标记已掌握") {
                    if let id = session?.block?.id { session?.update(id) { $0.mastery = .mastered } }
                }.keyboardShortcut("k").disabled(session?.block == nil || !hasTarget)
                Button("添加附件…") { session?.chooseFiles(attachment: true) }
                    .disabled(session?.lesson == nil || session?.writable != true)
            }
        }
    }
}
