import StudyCanvas
import StudyCore
import StudyMath
import StudyStore
import SwiftUI

struct Reader: View {
    @Bindable var session: Session

    var body: some View {
        if let lesson = session.lesson {
            if session.mode == .board {
                LessonBoard(session: session, lesson: lesson).id(lesson.id)
            } else {
                VStack(spacing: 0) {
                    moduleBar(lesson)
                    Divider()
                    if let module = session.module {
                        BlockReader(session: session, module: module).id(module.id)
                    } else {
                        ContentUnavailableView {
                            Label("此课次没有模块", systemImage: "doc")
                        } actions: {
                            Button("新建模块…") { createModule(lesson) }.disabled(!session.writable)
                        }
                    }
                }
            }
        } else if session.selection.count > 1 {
            VStack(spacing: 15) {
                Text("已选 \(session.selection.count) 个课次").font(.title2)
                BatchLearningMenu(session: session, ids: session.selection).fixedSize()
                HStack {
                    Button("重命名…") { session.renameSelection() }
                    Menu("移动到") {
                        ForEach(session.catalog?.units ?? []) { unit in
                            Button(unit.path) { session.move(session.selection, to: unit) }
                        }
                    }.fixedSize()
                    Button("移入回收站") { session.askTrash(session.selection) }
                }.disabled(!session.writable)
            }
        } else if session.scope == .trash {
            ContentUnavailableView("回收站", systemImage: "trash")
        } else {
            ContentUnavailableView {
                Label(session.isSearching ? "选择搜索结果" : "选择一个课次", systemImage: "book")
            } actions: {
                if session.sample {
                    Button("返回我的资料库") { session.open(.personal) }
                } else {
                    Button("导入资料…") { session.chooseFiles() }
                }
            }
        }
    }

    private func createModule(_ lesson: Lesson) {
        session.panel = .name(.create(.module(lesson: lesson.id, kind: "text"), "模块"))
    }

    private func moduleBar(_ lesson: Lesson) -> some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(lesson.modules) { module in
                        let selected = session.module?.id == module.id
                        Button {
                            session.selectModule(module.id)
                        } label: {
                            Text(module.title).fontWeight(selected ? .semibold : .regular)
                                .padding(.vertical, 5).padding(.horizontal, 10)
                                .background(.tint.opacity(selected ? 0.14 : 0), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .accessibilityIdentifier("module." + module.id.uuidString)
                        .contextMenu {
                            Button("移动或复制模块…") { session.panel = .transferModule(module.id) }
                                .disabled(module.header.isReadOnly || !session.writable)
                            Button("重命名模块…") { session.panel = .name(.rename([module.id], module.title)) }
                                .disabled(module.header.isReadOnly || !session.writable)
                            Button("新建内容块…") { session.panel = .name(.create(.block(module: module.id), "内容块")) }
                                .disabled(module.header.isReadOnly || !session.writable)
                            Divider()
                            Button("将模块移入回收站", role: .destructive) { session.askTrash([module.id]) }
                                .disabled(module.header.isReadOnly || !session.writable)
                        }
                    }
                }.padding(.leading, 14)
            }
            if !lesson.attachments.isEmpty {
                Menu {
                    ForEach(lesson.attachments, id: \.self) { path in
                        let offline = session.snapshot?.onlineAttachments.contains(path) == true
                        Button((path as NSString).lastPathComponent + (offline ? "  ·  下载后打开" : "")) {
                            session.showAttachment(path)
                        }
                    }
                    Divider()
                    Menu("提取文字或转录录音") {
                        ForEach(lesson.attachments, id: \.self) { path in
                            Button((path as NSString).lastPathComponent) { session.importClassroomOriginal(path) }
                        }
                    }
                    if session.cloud != nil {
                        Divider()
                        Button(session.cloud?.binding == nil ? "管理本机附件…" : "管理附件与离线副本…") {
                            session.showCloud(.assets)
                        }
                    }
                } label: {
                    Label("查看附件", systemImage: "paperclip").labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden).fixedSize().help("查看附件").accessibilityIdentifier("attachments")
            }
            Menu {
                Button("新建模块…") { createModule(lesson) }.disabled(!session.writable)
                if let module = session.module {
                    Button("移动或复制模块…") { session.panel = .transferModule(module.id) }
                        .disabled(module.header.isReadOnly || !session.writable)
                        .accessibilityIdentifier("module.transfer")
                    Button("新建内容块…") { session.panel = .name(.create(.block(module: module.id), "内容块")) }
                        .disabled(!session.writable || module.header.isReadOnly)
                }
                Button("添加附件…") { session.chooseFiles(attachment: true) }.disabled(!session.writable)
                Divider()
                ReadingZoomItems(session: session, keyCommands: false)
            } label: {
                Label("模块和阅读设置", systemImage: "textformat.size").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden).fixedSize().help("模块和阅读设置").padding(.trailing, 14)
        }
        .buttonStyle(.borderless).padding(.vertical, 8)
    }
}

struct ReadingZoomItems: View {
    let session: Session?
    let keyCommands: Bool

    var body: some View {
        let enabled = session?.mode == .read && session?.lesson != nil && session?.ready == true
        let keys = keyCommands && enabled
        Group {
            Button("放大文字") { if let session { session.zoom = min(36, session.zoom + 2) } }
                .keyboardShortcut(keys ? KeyboardShortcut("+") : nil)
                .disabled((session?.zoom ?? 36) >= 36)
            Button("缩小文字") { if let session { session.zoom = max(13, session.zoom - 2) } }
                .keyboardShortcut(keys ? KeyboardShortcut("-") : nil)
                .disabled((session?.zoom ?? 13) <= 13)
            Button("实际大小") { session?.zoom = 17 }
                .keyboardShortcut(keys ? KeyboardShortcut("0") : nil)
        }.disabled(!enabled)
    }
}

private struct BlockReader: View {
    @Bindable var session: Session
    let module: StudyModule
    // Sample geometry while scrolling, but only publish the position when a gesture ends.
    private final class OversizedAnchor {
        var id: UUID?
        var fraction: Double?
    }
    @State private var oversized = OversizedAnchor()
    @State private var topVisible: UUID?
    @State private var restoring = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(module.title).font(.system(size: session.zoom * 1.65, weight: .bold))
                            .textSelection(.enabled)
                        if let source = module.header.source {
                            Text(source).font(.body).foregroundStyle(.primary).textSelection(
                                .enabled)
                        }
                        if module.header.isReadOnly {
                            Label("未知模块，已保留原文。", systemImage: "lock").foregroundStyle(.secondary)
                        }
                    }.padding(.horizontal, 17)
                    if module.blocks.count <= 20 {
                        VStack(alignment: .leading, spacing: 14) { rows }.scrollTargetLayout()
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) { rows }.scrollTargetLayout()
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 90)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: session.windowID)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.05) { ids in
                let visible = Set(ids)
                topVisible = module.blocks.first(where: { visible.contains($0.id) })?.id
            }
            .onScrollPhaseChange { _, phase in
                if phase == .idle, !restoring, let first = oversized.id ?? topVisible {
                    session.anchor = first
                    session.anchorFraction = oversized.fraction
                    session.remember()
                }
            }
            .task(id: session.scrollRequest) {
                restoring = true
                let target = session.anchor ?? session.blockID
                if let target, let fraction = session.anchorFraction, (0...1).contains(fraction) {
                    let point = UnitPoint(x: 0, y: CGFloat(fraction))
                    proxy.scrollTo(target, anchor: point)
                    // A paged transcript reports its final height after its first section is ready.
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(target, anchor: point)
                } else if let target, target != module.blocks.first?.id {
                    await Task.yield()
                    proxy.scrollTo(target, anchor: .top)
                } else if let first = module.blocks.first, topVisible != nil && topVisible != first.id {
                    proxy.scrollTo(first.id, anchor: .top)
                }
                try? await Task.sleep(for: .milliseconds(220))
                if !Task.isCancelled { restoring = false }
            }
        }
    }

    private var rows: some View {
        ForEach(module.blocks) { block in
            let space = session.windowID
            BlockRow(session: session, module: module, block: block).id(block.id)
                .onGeometryChange(for: Double?.self) { geometry in
                    guard let bounds = geometry.bounds(of: .named(space)),
                        geometry.size.height > bounds.height, bounds.minY >= 0, bounds.minY < geometry.size.height
                    else { return nil }
                    return min(1, Double(bounds.minY / (geometry.size.height - bounds.height)))
                } action: { fraction in
                    if fraction != nil || oversized.id == block.id {
                        oversized.id = fraction == nil ? nil : block.id
                        oversized.fraction = fraction
                    }
                }
                .onDisappear {
                    if oversized.id == block.id { oversized.id = nil; oversized.fraction = nil }
                }
        }
    }
}

private struct BlockRow: View {
    @Bindable var session: Session
    let module: StudyModule
    let block: StudyBlock
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        let progress = session.personal.entry(block.id)
        let selected = session.blockID == block.id
        VStack(alignment: .leading, spacing: 12) {
            if block.text.isEmpty {
                Button("开始编辑课程内容…") { act { session.edit(note: false) } }
                    .buttonStyle(.link).disabled(!session.writable || module.header.isReadOnly)
            } else if module.header.isReadOnly {
                Text(block.text).textSelection(.enabled)
            } else {
                MathText(block.text, size: session.zoom, highlight: session.query) { link in
                    session.link(link, in: module)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !progress.note.isEmpty {
                HStack(alignment: .top) {
                    Image(systemName: "note.text").foregroundStyle(.secondary).accessibilityLabel("个人备注")
                    if progress.note.contains("$") || progress.note.contains("\\(") || progress.note.contains("\\[")
                    {
                        MathText(progress.note, size: session.zoom)
                    } else {
                        Text(progress.note).textSelection(.enabled)
                    }
                }.font(.body).padding(.vertical, 3).accessibilityIdentifier("private.note.text")
            }
            HStack(spacing: 12) {
                Button {
                    act { session.update(block.id) { $0.favorite.toggle() } }
                } label: {
                    Image(systemName: progress.favorite ? "star.fill" : "star")
                }
                .foregroundStyle(progress.favorite ? Color.orange : Color.secondary)
                .accessibilityLabel(progress.favorite ? "取消收藏" : "收藏")
                .help(progress.favorite ? "取消收藏" : "收藏").accessibilityIdentifier("favorite." + block.id.uuidString)
                Menu {
                    ForEach(Mastery.allCases, id: \.self) { status in
                        Button(status.rawValue) { act { session.update(block.id) { $0.mastery = status } } }
                    }
                } label: {
                    Label(
                        progress.mastery.rawValue,
                        systemImage: progress.mastery == .mastered ? "checkmark.circle.fill" : "circle")
                }
                .fixedSize().help("标记掌握状态")
                .accessibilityIdentifier("mastery." + block.id.uuidString)
                ReviewAction(session: session, block: block.id)
                Spacer()
                Button {
                    act { session.edit(note: true) }
                } label: {
                    Image(systemName: "note.text")
                }
                .help("个人备注").accessibilityLabel("个人备注")
                Button {
                    act { session.edit(note: false) }
                } label: {
                    Image(systemName: "pencil")
                }
                .disabled(!session.writable || module.header.isReadOnly)
                .help("编辑课程内容").accessibilityLabel("编辑课程内容")
                .accessibilityIdentifier("edit." + block.id.uuidString)
                Image(systemName: "circle.grid.3x3.fill")
                    .draggable("review-plan:block:" + block.id.uuidString)
                    .help("将此内容块拖入画布").accessibilityLabel("拖入画布")
            }.buttonStyle(.borderless).foregroundStyle(.secondary).font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 17).padding(.vertical, 13)
        .background {
            RoundedRectangle(cornerRadius: 9).fill(
                selected ? Color.accentColor.opacity(0.055) : Color.secondary.opacity(hovered ? 0.055 : 0))
        }
        .overlay(alignment: .leading) {
            if selected { Capsule().fill(Color.accentColor).frame(width: 3).padding(.vertical, 10) }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .simultaneousGesture(
            TapGesture().onEnded {
                session.blockID = block.id; session.remember()
            }
        )
        .focusable().focused($focused)
        .onChange(of: focused) { _, value in if value { session.showBlock(block.id) } }
        .onKeyPress(.return) {
            guard session.writable, !module.header.isReadOnly else { return .ignored }
            act { session.edit(note: false) }
            return .handled
        }
        .contextMenu {
            Button("在画布中查看") { act { session.changeMode(.board) } }
            Menu("使用此内容学习") {
                ForEach(LearningArea.allCases) { area in
                    Button {
                        act { session.showStudy(area, target: block.id) }
                    } label: {
                        Label(area.workspaceName, systemImage: area.symbol)
                    }
                }
            }
            Button("写个人备注…") { act { session.edit(note: true) } }
            Button("编辑课程内容…") { act { session.edit(note: false) } }
                .disabled(!session.writable || module.header.isReadOnly)
            Button("复制 Markdown 源码") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(block.text, forType: .string)
            }
        }
    }
    private func act(_ action: () -> Void) {
        session.showBlock(block.id)
        action()
    }
}

private struct LessonBoard: View {
    @Bindable var session: Session
    let lesson: Lesson

    var body: some View {
        if let draft = session.boardDraft(for: lesson) {
            if let problem = draft.problem {
                ContentUnavailableView {
                    Label("画布尚未保存", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(problem)
                } actions: {
                    if !draft.unreadable {
                        Button("另存我的布局副本…") { saveCopy(draft) }
                        Button("重试") { Task { await draft.flush() } }
                    }
                    Button("返回阅读") { session.changeMode(.read) }
                }
            } else {
                let copies = session.personal.boardCopies.filter { $0.lesson == lesson.id }
                if !copies.isEmpty {
                    HStack {
                        Label("此课有其他窗口保存的画布版本", systemImage: "square.stack.3d.up")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Menu("切换版本") {
                            ForEach(copies) { copy in
                                Button(copy.saved.formatted(date: .abbreviated, time: .standard)) {
                                    draft.exchange(copy)
                                }
                            }
                        }.fixedSize().help("切换时会保留当前版本")
                    }.padding(8)
                }
                StudyBoard(
                    items: items,
                    layout: Binding(get: { draft.layout }, set: draft.change),
                    selection: Binding(
                        get: { session.boardSelection },
                        set: {
                            session.boardSelection = $0
                            if let id = $0 { session.showBlock(id) }
                        })
                )
                .id(ObjectIdentifier(draft))
            }
        }
    }

    var items: [CanvasItem] {
        lesson.modules.flatMap { module in
            module.blocks.map { block in
                let url = block.attachments.first.flatMap(session.resolve)
                return CanvasItem(
                    id: block.id, title: module.title, text: block.text, attachment: url,
                    revision: session.snapshot?.assetRevisions[block.attachments.first ?? ""] ?? "",
                    libraryRoot: session.library?.root)
            }
        }
    }

    func saveCopy(_ draft: BoardDraft) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = lesson.title + "-私人画布.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let layout = draft.layout
        session.perform("另存布局") {
            try await Task.detached {
                try JSONEncoder().encode(layout).write(to: url, options: .withoutOverwriting)
            }.value
            draft.dirty = false
            draft.problem = nil
            if let state = try await session.library?.scan() {
                session.accept(state, register: false)
                draft.reload(state.personal.boards[lesson.id])
            }
        }
    }
}
