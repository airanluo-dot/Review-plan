import StudyCore
import StudyStore
import SwiftUI

struct LibrarySidebar: View {
    @Bindable var session: Session
    @Environment(\.colorSchemeContrast) private var contrast

    private var symbolColor: Color {
        contrast == .increased ? .primary : Color.accentColor.mix(with: .primary, by: 0.30)
    }

    private func scopeRow(_ title: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(symbolColor)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
        }
    }

    var body: some View {
        List(
            selection: Binding<Scope?>(
                get: { session.studyArea.map(Scope.workspace) ?? session.scope }, set: session.setScope)
        ) {
            scopeRow("全部资料", symbol: "books.vertical").tag(Scope.all)
            scopeRow("待整理", symbol: "tray").tag(Scope.inbox)
            scopeRow("最近使用", symbol: "clock").tag(Scope.recent)
            scopeRow("收藏", symbol: "star").tag(Scope.favorites)
            Button {
                session.panel = .review(nil)
            } label: {
                scopeRow("今日复习", symbol: "calendar.badge.checkmark")
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).selectionDisabled().disabled(!session.ready)
            .accessibilityIdentifier("library.review")
            ForEach(AtlasMode.allCases, id: \.self) { mode in
                Button {
                    session.atlas?.activate(mode)
                } label: {
                    scopeRow(mode.title, symbol: mode.symbol).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .selectionDisabled()
                .accessibilityLabel(mode.title)
                .accessibilityIdentifier(mode == .tree ? "library.tree" : "library.timeline")
                .help(mode == .tree ? "世界树 ⌘3" : "超级时间线 ⌘4")
            }
            // A SwiftUI sidebar Section creates an unnamed AX group on macOS 27.
            // Use the same native header row as the course heading below, with
            // the header trait and no selectable phantom item.
            Text("学习工作区")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.top, 10)
                .selectionDisabled()
                .accessibilityAddTraits(.isHeader)
            ForEach(LearningArea.allCases) { area in
                scopeRow(area.workspaceName, symbol: area.symbol)
                    .tag(Scope.workspace(area)).lineLimit(1)
                    .accessibilityIdentifier("workspace." + area.rawValue)
                    .help(area.workspaceName + " ⌘" + String(area.shortcut))
            }
            Text("课程")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.top, 10)
                .selectionDisabled()
                .accessibilityAddTraits(.isHeader)
            ForEach(session.catalog?.courses.filter { $0.id != Catalog.inboxID } ?? []) { course in
                scopeRow(course.title, symbol: "folder")
                    .lineLimit(1).help(course.title)
                    .tag(Scope.course(course.id)).accessibilityIdentifier("course." + course.id.uuidString)
                    .contextMenu {
                        Button("新建单元…") { session.panel = .name(.create(.unit(course: course.id), "单元")) }
                            .disabled(!session.writable)
                        Button("重命名课程…") { session.panel = .name(.rename([course.id], course.title)) }
                            .disabled(!session.writable)
                        Button("复制为独立课程") { session.duplicateFolder(course.id) }
                            .disabled(!session.writable)
                        Divider()
                        Button("将课程移入回收站", role: .destructive) { session.askTrash([course.id]) }
                            .disabled(!session.writable)
                    }.disabled(session.busy != nil)
            }
            scopeRow("回收站", symbol: "trash").tag(Scope.trash)

        }
        .listStyle(.sidebar)
        .accessibilityLabel("课程与资料范围")
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                UpdateAvailabilityButton().padding(.horizontal, 12)
                if let model = session.cloud { CloudStatusButton(session: session, model: model) }
                if session.sample {
                    Text("示例资料库")
                        .font(.body.weight(.semibold)).padding(.horizontal, 12).foregroundStyle(.primary)
                }
                HStack {
                    Menu {
                        Button("新建课程…") { session.panel = .name(.create(.course, "课程")) }
                        if let course = session.activeFolder {
                            Button("新建单元…") { session.panel = .name(.create(.unit(course: course.id), "单元")) }
                            if let catalog = session.catalog {
                                ForEach(catalog.units(in: course)) { unit in
                                    Button("在「\(unit.title)」新建课次…") {
                                        session.panel = .name(.create(.lesson(unit: unit.id), "课次"))
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("新建", systemImage: "plus")
                    }
                    .menuStyle(.borderlessButton).fixedSize().disabled(!session.writable)
                    Spacer()
                    Button {
                        session.chooseFiles()
                    } label: {
                        Label("导入资料", systemImage: "square.and.arrow.down").labelStyle(.iconOnly)
                    }.buttonStyle(.borderless).help("导入资料 ⇧⌘I")
                }.padding(12)
            }
        }
    }
}
