import StudyStore
import SwiftUI

/// Keep the course selection in the window while giving each workspace the
/// entire detail area. Opening another window creates a separate navigation state.
struct StudyWorkspace: View {
    let session: Session
    let area: LearningArea
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var automaticallyHidden = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar(session: session)
                .navigationSplitViewColumnWidth(min: 160, ideal: 188, max: 265)
        } detail: {
            VStack(spacing: 0) {
                if let issue = session.snapshot?.learningIssue {
                    ContentUnavailableView {
                        Label("暂时无法打开学习记录", systemImage: "exclamationmark.lock")
                    } description: {
                        Text(issue)
                    } actions: {
                        Button("重新扫描") { session.rescan() }
                        Button("返回资料库") { session.showReading() }
                    }
                } else {
                    if session.notice != nil { LibraryNotices(session: session) }
                    workspace.id(area)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    session.showReading()
                } label: {
                    Label("返回资料库", systemImage: "chevron.backward")
                }
                .accessibilityIdentifier("study.return").help("返回资料库 ⌘1")
                Menu {
                    ForEach(LearningArea.allCases) { item in
                        Button {
                            session.showStudy(item)
                        } label: {
                            Label(item.workspaceName, systemImage: item.symbol)
                        }
                    }
                    Divider()
                    Button("今日复习") { session.panel = .review(nil) }
                    Button("世界树") { session.atlas?.activate(.tree) }
                    Button("超级时间线") { session.atlas?.activate(.timeline) }
                } label: {
                    Label(area.workspaceName, systemImage: area.symbol)
                }
                .help("切换学习工作区").accessibilityIdentifier("study.switch")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    session.panel = .quickFind
                } label: {
                    Label("快速查找", systemImage: "magnifyingglass")
                }.help("快速查找 ⇧⌘O").accessibilityIdentifier("study.find")
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in
                    if width < 910 && columns != .detailOnly {
                        columns = .detailOnly
                        automaticallyHidden = true
                    } else if width >= 950 && automaticallyHidden {
                        columns = .all
                        automaticallyHidden = false
                    }
                }
            }
        }
    }

    @ViewBuilder private var workspace: some View {
        switch area {
        case .math: MathematicsWorkspace(session: session)
        case .english: EnglishWorkspace(session: session)
        case .academics: AcademicWorkspace(session: session)
        case .classroom: ClassroomWorkspace(session: session)
        }
    }
}
