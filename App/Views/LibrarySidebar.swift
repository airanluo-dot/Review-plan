import StudyCore
import SwiftUI

struct LibrarySidebar: View {
    @Bindable var session: Session

    var body: some View {
        List(selection: Binding(get: { session.scope }, set: session.setScope)) {
            Label("全部资料", systemImage: "books.vertical").tag(Scope.all)
            Label("待整理", systemImage: "tray").tag(Scope.inbox)
            Label("最近使用", systemImage: "clock").tag(Scope.recent)
            Label("收藏", systemImage: "star").tag(Scope.favorites)
            Section {
                ForEach(session.catalog?.courses.filter { $0.id != Catalog.inboxID } ?? []) { course in
                    Label(course.title, systemImage: "folder").accessibilityLabel(course.title)
                        .lineLimit(1).help(course.title)
                        .tag(Scope.course(course.id)).accessibilityIdentifier("course." + course.id.uuidString)
                        .contextMenu {
                            if session.writable {
                                Button("新建单元…") { session.panel = .name(.create(.unit(course: course.id), "单元")) }
                                Button("重命名课程…") { session.panel = .name(.rename([course.id], course.title)) }
                            }
                        }.disabled(session.busy != nil)
                }
            } header: {
                Text("课程").foregroundStyle(Color.primary.opacity(0.8))
                    .accessibilityLabel("课程")
            }
            Label("回收站", systemImage: "trash").tag(Scope.trash)

        }
        .listStyle(.sidebar)
        .labelStyle(SidebarLabel())
        .accessibilityLabel("课程与资料范围")
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if session.sample {
                    Label("示例资料库", systemImage: "book.closed")
                        .font(.callout).padding(.horizontal, 12).foregroundStyle(Color.primary.opacity(0.85))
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

private struct SidebarLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(Color.accentColor).frame(width: 18).accessibilityHidden(true)
            configuration.title.foregroundStyle(.primary)
        }
    }
}
