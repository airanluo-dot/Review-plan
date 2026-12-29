import StudyCore
import StudyStore
import SwiftUI

struct LessonList: View {
    @Bindable var session: Session
    @State private var sort: Sort = .custom
    // Keep the initial accessibility tree small, even with thousands of
    // unadopted originals. The two maps and their search cover the entire set.
    private static let batch = 48
    @State private var looseLimit = LessonList.batch
    enum Sort: String, CaseIterable { case custom = "手动排序", title = "按名称排序" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.isSearching ? "搜索结果" : session.scopeTitle)
                    .font(.headline).lineLimit(1)
                Spacer()
                if session.scope != .trash && !session.isSearching {
                    Button {
                        session.cards.toggle()
                    } label: {
                        Image(systemName: session.cards ? "list.bullet" : "square.grid.2x2")
                    }.help(session.cards ? "列表" : "卡片").accessibilityIdentifier("cards")
                    Menu {
                        Picker("排序", selection: $sort) {
                            ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        if session.writable, let course = session.activeFolder, let catalog = session.catalog {
                            Divider()
                            Button("新建单元…") { session.panel = .name(.create(.unit(course: course.id), "单元")) }
                            ForEach(catalog.units(in: course)) { unit in
                                Button("在「\(unit.title)」新建课次…") { createLesson(unit) }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }.menuIndicator(.hidden).fixedSize().help("排序与新建")
                }
            }
            .buttonStyle(.borderless).padding(.horizontal, 13).padding(.vertical, 10)
            if session.isSearching { searchResults } else if session.scope == .trash { trash } else { lessons }
        }
    }

    @ViewBuilder private var searchResults: some View {
        if session.searching {
            Spacer(); ProgressView().controlSize(.small); Spacer()
        } else if session.results.isEmpty && session.learningResults.isEmpty {
            ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass", description: Text("尝试更短的关键词或公式片段。"))
        } else {
            List(selection: Binding(get: { session.selectedHit }, set: session.chooseHit)) {
                ForEach(session.results) { hit in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.title).font(.headline)
                        Text(hit.excerpt).lineLimit(3)
                        Text(hit.context).lineLimit(2).font(.caption).foregroundStyle(Color.primary.opacity(0.82))
                    }.padding(.vertical, 5).tag(hit.id)
                }
                if !session.learningResults.isEmpty {
                    Section("私人学习记录") {
                        ForEach(session.learningResults) { item in
                            Button {
                                session.openLearningHit(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.headline).lineLimit(2)
                                    Text(item.detail).lineLimit(2)
                                    Label(item.locationName, systemImage: item.symbol).font(.caption)
                                        .foregroundStyle(.secondary)
                                }.padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).selectionDisabled()
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private var trash: some View {
        List {
            ForEach(session.personal.trash.reversed()) { item in RecycleRow(session: session, item: item) }
        }.overlay {
            if session.personal.trash.isEmpty { ContentUnavailableView("回收站为空", systemImage: "trash") }
        }
    }

    private var lessons: some View {
        let visible = session.filtered
        let groups = Dictionary(grouping: visible, by: { $0.unit.id })
        let selection = Binding<Set<UUID>>(get: { session.selection }, set: { session.select($0) })
        return List(selection: selection) {
            if session.scope == .inbox, let loose = session.snapshot?.loose {
                ForEach(loose.prefix(looseLimit), id: \.self) { path in
                    VStack(alignment: .leading) {
                        Text((path as NSString).lastPathComponent).font(.headline).lineLimit(1).truncationMode(
                            .middle)
                        if path.contains("/") {
                            Text((path as NSString).deletingLastPathComponent).font(.caption)
                                .lineLimit(1).truncationMode(.head)
                        }
                        HStack {
                            Button("预览") { session.showAttachment(path) }
                            Button("提取") { session.importClassroomOriginal(path) }
                                .help("在课堂资料中提取文字或转录录音")
                            Button("导入副本") {
                                if let root = session.library?.root {
                                    session.importFiles([root.appendingPathComponent(path)])
                                }
                            }
                        }.buttonStyle(.borderless)
                    }.padding(.vertical, 6).selectionDisabled()
                }
                if loose.count > looseLimit {
                    let limit = looseLimit
                    Button("继续显示原件（还有 \(loose.count-limit) 份）") {
                        looseLimit = limit + Self.batch
                    }
                    .buttonStyle(.link)
                    .selectionDisabled()
                    .accessibilityIdentifier("inbox.more")
                    .id(limit)
                    .onScrollVisibilityChange(threshold: 0.2) { visible in
                        guard visible else { return }
                        Task { @MainActor in
                            if limit == looseLimit { looseLimit = limit + Self.batch }
                        }
                    }
                }
            }
            if session.scope == .recent {
                ForEach(visible) { item in row(item, siblings: []) }
            } else {
                ForEach(units(for: groups)) { unit in
                    let items = ordered(groups[unit.id] ?? [])
                    HStack {
                        Text(unitTitle(unit)).font(.subheadline.weight(.medium)).lineLimit(2).help(unit.path)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button {
                            createLesson(unit)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.plain).accessibilityLabel("新建课次").help("新建课次").disabled(!session.writable)
                    }
                    .selectionDisabled()
                    .contextMenu {
                        Button("新建课次…") { createLesson(unit) }.disabled(!session.writable)
                        Button("重命名单元…") { session.panel = .name(.rename([unit.id], unit.title)) }
                            .disabled(!session.writable || unit.id == Catalog.unfiledID)
                        if unit.id != Catalog.unfiledID {
                            Button("复制为独立单元") { session.duplicateFolder(unit.id) }.disabled(!session.writable)
                            Menu("将单元移动到") {
                                ForEach(
                                    session.catalog?.courses.filter {
                                        $0.id != Catalog.inboxID
                                            && $0.path != (unit.path as NSString).deletingLastPathComponent
                                    } ?? []
                                ) { course in
                                    Button(course.title) {
                                        session.change("移动单元") { try await $0.moveUnit(unit.id, to: course.id) }
                                    }
                                }
                            }.disabled(!session.writable)
                            Divider()
                            Button("将单元移入回收站", role: .destructive) { session.askTrash([unit.id]) }
                                .disabled(!session.writable)
                        }
                    }
                    ForEach(items) { item in row(item, siblings: items) }
                    if items.isEmpty {
                        Button("新建课次…") { createLesson(unit) }.buttonStyle(.link).disabled(!session.writable)
                    }
                }
            }
        }
        .listStyle(.inset)
        .accessibilityLabel("当前课次")
        .environment(\.defaultMinListRowHeight, 28)
        .overlay {
            if visible.isEmpty && units(for: groups).isEmpty
                && !(session.scope == .inbox && session.snapshot?.loose.isEmpty == false)
            {
                VStack(spacing: 10) {
                    Text("这里还没有课次").foregroundStyle(Color.primary.opacity(0.82))
                    if let course = session.activeFolder {
                        Button("新建单元…") { session.panel = .name(.create(.unit(course: course.id), "单元")) }
                            .disabled(!session.writable)
                    } else if session.scope == .all || session.scope == .inbox {
                        Button("导入资料…") { session.chooseFiles() }
                    }
                }
            }
        }
        .onChange(of: session.scope) { _, _ in looseLimit = Self.batch }
        .onChange(of: session.access?.location.id) { _, _ in looseLimit = Self.batch }
        .onDeleteCommand { if session.writable { session.askTrash(session.selection) } }
        .onKeyPress(.return) {
            guard session.writable, !session.selection.isEmpty else { return .ignored }
            session.renameSelection()
            return .handled
        }
        .onKeyPress(.space) {
            guard let path = session.lesson?.attachments.first else { return .ignored }
            session.showAttachment(path)
            return .handled
        }
    }

    private func createLesson(_ unit: Folder) { session.panel = .name(.create(.lesson(unit: unit.id), "课次")) }

    private func unitTitle(_ unit: Folder) -> String {
        if case .course = session.scope { return unit.title }
        return unit.path.replacingOccurrences(of: "/", with: " › ")
    }

    private func ordered(_ items: [Lesson]) -> [Lesson] {
        sort == .custom ? items : items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func units(for groups: [UUID: [Lesson]]) -> [Folder] {
        guard let catalog = session.catalog else { return [] }
        if case .course(let id) = session.scope, let course = catalog.courses.first(where: { $0.id == id }) {
            return catalog.units(in: course)
        }
        return catalog.courses.flatMap { catalog.units(in: $0) }.filter { groups[$0.id] != nil }
    }

    private func row(_ item: Lesson, siblings: [Lesson]) -> some View {
        let favorite = session.personal.entry(item.id).favorite
        let ids: Set<UUID> = session.selection.contains(item.id) ? session.selection : [item.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.title).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                if favorite { Image(systemName: "star.fill").accessibilityLabel("已收藏") }
            }
            if session.cards, let excerpt = item.modules.first?.blocks.first?.summary {
                Text(excerpt).font(.callout).lineLimit(4).foregroundStyle(Color.primary.opacity(0.82))
            }
            HStack(spacing: 4) {
                Text("\(item.modules.count) 个模块")
                if !item.attachments.isEmpty { Image(systemName: "paperclip"); Text("\(item.attachments.count)") }
                if session.personal.positions[item.id] != nil {
                    Spacer()
                    Image(systemName: "bookmark").accessibilityLabel("有阅读位置")
                }
            }.font(.caption).foregroundStyle(Color.primary.opacity(0.82))
        }
        .padding(session.cards ? 10 : 4)
        .frame(minHeight: session.cards ? 88 : 46)
        .background {
            if session.cards && !session.selection.contains(item.id) {
                RoundedRectangle(cornerRadius: 9).fill(.quaternary.opacity(0.6))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
        .accessibilityValue("\(item.modules.count) 个模块，\(item.attachments.count) 个附件" + (favorite ? "，已收藏" : ""))
        .contentShape(Rectangle()).tag(item.id)
        .accessibilityIdentifier("lesson." + item.id.uuidString)
        .contextMenu {
            Button("在访达中显示课次") {
                if let root = session.library?.root {
                    NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(item.path)])
                }
            }
            Button(favorite ? "取消收藏课次" : "收藏课次") { session.update(item.id) { $0.favorite.toggle() } }
            BatchLearningMenu(session: session, ids: ids)
            if let path = item.attachments.first {
                Button("预览附件") {
                    session.select([item.id]); session.showAttachment(path)
                }
            }
            Divider()
            if session.writable {
                Button("重命名…") {
                    session.select(ids); session.renameSelection()
                }
                Button("复制为独立课次") {
                    session.duplicateFolder(item.id)
                }
                .disabled(ids.count != 1)
                Menu("移动到") {
                    ForEach(session.catalog?.units ?? []) { unit in
                        Button(unit.path) { session.move(ids, to: unit) }
                    }
                }
                if sort == .custom, let index = siblings.firstIndex(where: { $0.id == item.id }), siblings.count > 1
                {
                    Button("上移") { reorder(siblings, index, -1) }.disabled(index == 0)
                    Button("下移") { reorder(siblings, index, 1) }.disabled(index + 1 == siblings.count)
                }
                Divider()
                Button("移入回收站", role: .destructive) { session.askTrash(ids) }
            }
        }
    }

    private func reorder(_ items: [Lesson], _ index: Int, _ delta: Int) {
        var ids = items.map(\.id)
        ids.swapAt(index, index + delta)
        session.change("排列课次") { try await $0.order(ids) }
    }
}
