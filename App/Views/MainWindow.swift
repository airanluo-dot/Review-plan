import AppKit
import StudyCore
import StudyStore
import SwiftUI

struct MainWindow: View {
    @State private var session = Session()
    @SceneStorage("reviewPlan.atlas") private var atlasRestoration: Data?
    @SceneStorage("reviewPlan.study.area") private var workspaceRestoration: String?
    @Environment(\.undoManager) private var undoManager
    @Environment(\.scenePhase) private var phase
    @State private var dragging = false

    var body: some View {
        @Bindable var session = session
        Group {
            if session.snapshot == nil {
                Welcome(session: session)
            } else if let atlas = session.activeAtlas {
                AtlasWorkspace(model: atlas).id(ObjectIdentifier(atlas)).disabled(session.busy != nil)
            } else if let area = session.studyArea {
                StudyWorkspace(session: session, area: area).disabled(session.busy != nil)
            } else {
                Workspace(session: session).disabled(session.busy != nil)
            }
        }
        .navigationTitle(session.title)
        .onChange(of: session.access?.location.id) { old, id in
            guard old == nil, let id, session.activeAtlas == nil, let route = workspaceRestoration,
                let area = LearningArea.allCases.first(where: { route == id + "/" + $0.rawValue })
            else { return }
            session.showStudy(area)
        }
        .onChange(of: session.studyArea) { _, next in
            guard let id = session.access?.location.id else { return }
            workspaceRestoration = next.map { id + "/" + $0.rawValue }
        }
        .modifier(SaveProtection(session: session))
        .focusedSceneValue(\.workspace, session.panel == nil && session.atlas?.timeDraft == nil ? session : nil)
        .overlay {
            if dragging {
                RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 3).padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dragging) { providers in
            guard session.busy == nil, session.panel == nil, session.atlas?.timeDraft == nil else { return false }
            Task {
                do {
                    var urls = [URL]()
                    for provider in providers {
                        let data: Data = try await withCheckedThrowingContinuation { continuation in
                            _ = provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") {
                                bytes, error in
                                if let bytes {
                                    continuation.resume(returning: bytes)
                                } else {
                                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                                }
                            }
                        }
                        guard let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL else {
                            throw CocoaError(.fileReadUnsupportedScheme)
                        }
                        urls.append(url)
                    }
                    if session.studyArea != nil || Session.prefersPrivateImport(urls) {
                        session.startClassroomImport(urls)
                    } else {
                        session.importFiles(urls)
                    }
                } catch { session.error = error.localizedDescription }
            }
            return true
        }
        .overlay(alignment: .topTrailing) {
            if session.studyArea != .classroom, session.classroom.hasUnfinishedWork, session.panel == nil {
                Button {
                    session.showStudy(.classroom)
                } label: {
                    Label(session.classroom.activity ?? "核对课堂结果", systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(.glass).padding()
                .accessibilityIdentifier("classroom.return")
            }
        }
        .overlay(alignment: .bottom) {
            if let busy = session.busy {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(busy).lineLimit(2)
                    if let cloud = session.cloud, cloud.dependentCount > 0 { TransferMonitor(model: cloud) }
                    Button("取消") { session.operation?.cancel() }.buttonStyle(.borderless)
                }
                .padding(12).glassEffect(.regular, in: .capsule).padding()
            }
        }
        .sheet(item: $session.panel) { panel in WorkspacePanel(session: session, panel: panel) }
        .alert(
            "未完成操作",
            isPresented: Binding(
                get: { session.error != nil && session.panel == nil },
                set: { if !$0 { session.error = nil } })
        ) {
            if session.snapshot == nil {
                Button("重新选择资料库…") { session.openFolder() }
            } else {
                Button("重新扫描") { session.rescan() }
            }
            Button("关闭", role: .cancel) {}
        } message: {
            Text(session.error ?? "")
        }
        .onAppear {
            session.closing = false
            session.undoManager = undoManager
            AppDelegate.windows.add(session)
            session.atlasRestoration = $atlasRestoration
        }
        .task {
            await AppDelegate.awaitPreviousInstance()
            if !Task.isCancelled && !session.closing { session.bootstrap() }
        }
        .onChange(of: undoManager) { _, value in session.undoManager = value }
        .onChange(of: phase) { _, state in
            if state == .active { session.scheduleRefresh() } else { Task { _ = await session.flush() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidCommit)) { note in
            if note.object as? UUID != session.windowID,
                note.userInfo?["root"] as? String == session.library?.root.path
            {
                session.scheduleRefresh()
            }
        }
        .onDisappear {
            session.closing = true
            session.classroom.cancelAll()
            session.stopObserving()
            session.atlas?.persist()
            Task {
                await session.finishClosing()
                AppDelegate.windows.remove(session)
            }
        }
    }
}

private struct Welcome: View {
    let session: Session

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 102, height: 102)
                .accessibilityHidden(true)
            Text("ReviewPlan").font(.system(size: 34, weight: .bold)).padding(.top, 12)
            VStack(spacing: 10) {
                Button {
                    session.chooseFiles()
                } label: {
                    Label("导入资料…", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).accessibilityIdentifier(
                    "welcome.import")
                Button {
                    session.openFolder()
                } label: {
                    Label("打开资料库…", systemImage: "folder").frame(maxWidth: .infinity)
                }.buttonStyle(.glass).accessibilityIdentifier("welcome.open")
                Button("打开我的资料库") { session.open(.personal) }
                    .buttonStyle(.link).padding(.top, 6).accessibilityIdentifier("welcome.personal")
                    .help("使用本机私人空间，无需登录")
                Button("从 GitHub 连接资料库…") { session.showCloud(.connect) }
                    .buttonStyle(.link).padding(.top, 7).accessibilityIdentifier("welcome.cloud")
                Button("试用示例") { session.open(.example) }
                    .buttonStyle(.link).padding(.top, 7).accessibilityIdentifier("welcome.example")
            }
            .controlSize(.large).frame(width: 236).padding(.top, 30)
            UpdateAvailabilityButton().padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(session.busy != nil)
    }
}

private struct Workspace: View {
    @Bindable var session: Session
    @FocusState private var searchFocused: Bool
    @State private var autoCollapsed = false

    var body: some View {
        Group {
            if session.isFocused {
                detail
            } else {
                NavigationSplitView(columnVisibility: $session.columns) {
                    LibrarySidebar(session: session)
                        .background(PaneDescription(label: "资料库边栏"))
                        .navigationSplitViewColumnWidth(min: 145, ideal: 188, max: 280)
                } content: {
                    LessonList(session: session)
                        .background(PaneDescription(label: "课次与搜索结果"))
                        .navigationSplitViewColumnWidth(min: 185, ideal: 246, max: 390)
                } detail: {
                    detail
                }
                .navigationSplitViewStyle(.balanced)
            }
        }
        .background(PaneDescription(label: "ReviewPlan 学习工作台"))
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    session.hideColumns()
                } label: {
                    Label(
                        session.focusCommand,
                        systemImage: session.isFocused
                            ? "rectangle.split.3x1" : "rectangle.center.inset.filled")
                }.disabled(session.lesson == nil && !session.isFocused).help(session.focusCommand + " ⌥⌘F")
                    .accessibilityIdentifier("toggle.focus")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if session.lesson != nil {
                    Picker("显示方式", selection: Binding(get: { session.mode }, set: session.changeMode)) {
                        Text("阅读").tag(ReaderMode.read).accessibilityIdentifier("mode.read")
                        Text("画布").tag(ReaderMode.board).accessibilityIdentifier("mode.board")
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Button {
                        session.edit(note: true)
                    } label: {
                        Label("个人备注", systemImage: "note.text.badge.plus")
                    }
                    .help("写个人备注 ⇧⌘M").disabled(session.block == nil).accessibilityIdentifier("note")
                }
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("导入资料…") { session.chooseFiles() }
                    Button("导入私人课堂资料…") { session.chooseClassroomFiles() }
                    Button("GitHub 与同步…") { session.showCloud() }
                    Button("资料库位置…") { session.showCloud(.locations) }
                    if !session.sample { Button("检查资料更新…") { session.panel = .github } }
                    Button("重新扫描") { session.rescan() }
                    Divider()
                    Button("分享资料包…") { session.export(full: false) }
                    Button("完整私人备份…") { session.export(full: true) }
                    Button("恢复私人备份…") { session.previewRestore() }
                    Button("恢复点…") { session.showHistory() }
                    Divider()
                    Button("打开资料库…") { session.openFolder() }
                    Button("我的资料库") { session.open(.personal) }
                } label: {
                    Label("资料库操作", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden).help("资料库操作").accessibilityIdentifier("library.actions").disabled(
                    !session.ready)
            }
        }
        .searchable(text: $session.query, placement: .toolbar, prompt: "搜索所有资料")
        .searchFocused($searchFocused)
        .onSubmit(of: .search) { session.submitSearch() }
        .onChange(of: session.focusSearch) { _, requested in
            if requested { searchFocused = true; session.focusSearch = false }
        }
        .onChange(of: session.query) { _, _ in session.search() }
        .background(
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in
                    if width < 810, session.columns == .all {
                        autoCollapsed = true
                        session.columns = .doubleColumn
                    } else if width >= 900, autoCollapsed {
                        autoCollapsed = false
                        session.columns = .all
                    }
                }
            })
    }

    private var detail: some View {
        VStack(spacing: 0) {
            LibraryNotices(session: session)
            Reader(session: session)
        }
        .background(PaneDescription(label: session.mode == .read ? "学习正文" : "自由画布"))
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LibraryNotices: View {
    @Bindable var session: Session

    var body: some View {
        if session.snapshot?.readOnly == true {
            Label("课程只读，仍可写个人备注", systemImage: "lock").foregroundStyle(.secondary).padding(8)
        }
        if let message = session.notice {
            HStack {
                Text(message).lineLimit(3).textSelection(.enabled).help(message)
                if let warnings = session.snapshot?.warnings, warnings.count > 1 {
                    Button("查看全部提示（\(warnings.count)）") { session.showsLibraryWarnings = true }
                        .fixedSize().buttonStyle(.link)
                        .accessibilityIdentifier("library.warnings")
                        .popover(isPresented: $session.showsLibraryWarnings) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("资料库提示").font(.headline)
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 12) {
                                        ForEach(warnings.indices, id: \.self) { i in
                                            Text(warnings[i]).fixedSize(horizontal: false, vertical: true)
                                                .textSelection(.enabled).accessibilityIdentifier(
                                                    "library.warning.\(i)")
                                        }
                                    }
                                }
                            }.padding(18).frame(width: 380, height: 280)
                                .onExitCommand { session.showsLibraryWarnings = false }
                        }
                        .onDisappear { session.showsLibraryWarnings = false }
                }
                if session.offersHistory {
                    Button("查看恢复点") { session.showHistory() }.buttonStyle(.link)
                }
                Spacer()
                Button {
                    session.notice = nil
                    Task { try? await session.library?.acknowledgeRecovery(message) }
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain).help("关闭提示")
            }
            .font(.callout).padding(10).background(.quaternary)
        }
    }
}
