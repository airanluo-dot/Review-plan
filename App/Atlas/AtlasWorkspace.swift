import StudyAtlas
import StudyStore
import SwiftUI

struct AtlasWorkspace: View {
    @Bindable var model: AtlasSession
    @FocusState private var searchFocus: Bool
    @State private var showUndated = false

    var body: some View {
        VStack(spacing: 0) {
            if let owner = model.owner { LibraryNotices(session: owner) }
            AtlasControlBar(model: model)
            Divider()
            ZStack {
                if !model.empty && model.problem == nil {
                    GeometryReader { geometry in
                        AtlasDrawing(model: model)
                            .disabled(model.pending)
                            .onChange(of: geometry.size, initial: true) { _, newSize in model.resize(to: newSize) }
                    }
                }
                if model.pending && model.projection == nil {
                    ProgressView("正在整理分支…")
                } else if let message = model.problem {
                    ContentUnavailableView {
                        Label("暂时无法显示", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("重新扫描") { model.owner?.rescan() }
                    }
                } else if model.empty, model.mode == .timeline, let projection = model.projection,
                    !projection.undated.isEmpty
                {
                    UndatedFiles(model: model, projection: projection).frame(maxWidth: 540)
                } else if model.empty {
                    ContentUnavailableView {
                        Label("这里还没有文件", systemImage: "folder")
                    } actions: {
                        Button("导入资料…") { model.owner?.chooseFiles() }
                            .accessibilityIdentifier("atlas.emptyImport")
                        if model.scope != AtlasTree.root { Button("显示全部") { model.isolate(AtlasTree.root) } }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.empty && model.problem == nil {
                Divider()
                AtlasStatus(model: model).disabled(!model.ready)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    model.close()
                } label: {
                    Label("返回学习", systemImage: "chevron.backward")
                }
                .help("返回学习 ⌘1").accessibilityIdentifier("atlas.back")
            }
            ToolbarItem(placement: .principal) {
                Picker("资料视图", selection: Binding(get: { model.mode ?? .tree }, set: model.activate)) {
                    Text(AtlasMode.tree.title).tag(AtlasMode.tree)
                    Text(AtlasMode.timeline.title).tag(AtlasMode.timeline)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if let graph = model.projection, !graph.undated.isEmpty {
                    Button {
                        showUndated.toggle()
                    } label: {
                        Label("时间待补 \(graph.undated.count)", systemImage: "calendar.badge.exclamationmark")
                    }
                    .help("查看 \(graph.undated.count) 份没有原始时间的资料")
                    .accessibilityIdentifier("atlas.undated")
                    .popover(isPresented: $showUndated) {
                        UndatedFiles(model: model, projection: graph) { showUndated = false }
                            .frame(width: 420, height: 365)
                    }
                }
                Button {
                    model.showsNavigator.toggle()
                } label: {
                    Label("浏览全部节点", systemImage: "list.bullet")
                }.disabled(!model.ready).help("浏览全部节点").accessibilityIdentifier("atlas.browse")
                    .popover(isPresented: $model.showsNavigator) { AtlasNavigator(model: model) }
                Button {
                    model.showsHelp.toggle()
                } label: {
                    Label("操作说明", systemImage: "questionmark.circle")
                }
                .help("操作说明").accessibilityIdentifier("atlas.help")
                .popover(isPresented: $model.showsHelp) { MapHelp(mode: model.mode ?? .tree) }
            }
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "查找资料")
        .searchFocused($searchFocus)
        .onChange(of: model.wantsSearchFocus) { _, value in
            if value { searchFocus = true; model.wantsSearchFocus = false }
        }
        .onChange(of: model.searchText) { _, _ in model.search() }
        .onSubmit(of: .search) { model.nextMatch(1) }
        .sheet(item: $model.timeDraft) { draft in
            TimeEditor(model: model, item: draft.item, original: draft.original, generation: draft.generation)
        }
        .onAppear {
            if model.projection == nil, let snapshot = model.owner?.snapshot, !model.pending {
                model.reload(snapshot, fit: false)
            }
        }
    }
}

private struct AtlasControlBar: View {
    @Bindable var model: AtlasSession

    private var scopeLabel: String {
        let title =
            model.scope == AtlasTree.root ? "全部资料" : (model.projection?.tree.nodes[model.scope]?.title ?? "资料范围")
        guard let graph = model.projection else { return title }
        let count = graph.timeline.events.count + graph.undated.count
        return title + " · \(count) 个文件"
    }

    var body: some View {
        HStack(spacing: 12) {
            Menu {
                Button("整个资料库") { model.isolate(AtlasTree.root) }
                Divider()
                if let tree = model.projection?.tree {
                    ForEach(tree.nodes[AtlasTree.root]?.children ?? [], id: \.self) { key in
                        if let item = tree.nodes[key], !item.isFile {
                            Button(item.title) { model.isolate(key) }
                        }
                    }
                }
            } label: {
                Label(scopeLabel, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle)
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: 206, alignment: .leading)
                .menuStyle(.borderlessButton)
                .help(scopeLabel).accessibilityLabel("选择资料范围，" + scopeLabel)
                .accessibilityIdentifier("atlas.scope")
            if model.scope != AtlasTree.root {
                Button {
                    model.isolate(AtlasTree.root)
                } label: {
                    Label("返回全库", systemImage: "arrow.uturn.backward")
                }
                .labelStyle(.iconOnly).help("返回全库").accessibilityIdentifier("atlas.root")
            }
            if model.pending || model.searching {
                ProgressView().controlSize(.small)
            } else if !model.searchText.isEmpty {
                HStack(spacing: 6) {
                    Text(
                        model.matches.isEmpty
                            ? "没有匹配项"
                            : "\(model.currentIndex.map { String($0 + 1) } ?? "–") / \(model.matches.count)"
                    )
                    .monospacedDigit()
                    if !model.matches.isEmpty {
                        Button {
                            model.nextMatch(-1)
                        } label: {
                            Image(systemName: "chevron.up")
                        }.help("上一个结果")
                        Button {
                            model.nextMatch(1)
                        } label: {
                            Image(systemName: "chevron.down")
                        }.help("下一个结果")
                            .accessibilityIdentifier("atlas.nextMatch")
                    }
                }.fixedSize()
            }
            Spacer(minLength: 0)
            if model.mode == .timeline {
                Button {
                    model.reverse()
                } label: {
                    Label(
                        model.time.reversed ? "从新到旧" : "从旧到新",
                        systemImage: model.time.reversed ? "arrow.up" : "arrow.down")
                }.fixedSize().help("反转时间顺序").accessibilityIdentifier("atlas.reverse")
            } else if !model.folded.isEmpty {
                Button("全部展开") { model.expandAll() }.fixedSize().accessibilityIdentifier("atlas.unfold")
            }
            Divider().frame(height: 16)
            HStack(spacing: 7) {
                Button {
                    model.zoom(stops: -0.35)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .help("缩小视图 ⌘−").accessibilityLabel("缩小视图").accessibilityIdentifier("atlas.zoomOut")
                Menu {
                    ForEach([0.25, 0.5, 1.0, 2.0, 4.0], id: \.self) { factor in
                        Button("\(Int(factor*100))%") {
                            model.zoom(stops: log2(factor) - model.camera.exponent, absolute: true)
                        }
                    }
                    Divider()
                    Button("适合窗口") { model.fit() }
                } label: {
                    Text(AtlasNumber.label(model.camera.exponent, percent: true)).monospacedDigit()
                }.fixedSize().menuStyle(.borderlessButton).accessibilityLabel("视图缩放比例")
                    .accessibilityValue(AtlasNumber.label(model.camera.exponent, percent: true))
                    .accessibilityIdentifier("atlas.zoom")
                Button {
                    model.zoom(stops: 0.35)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .help("放大视图 ⌘+").accessibilityLabel("放大视图").accessibilityIdentifier("atlas.zoomIn")
                Button {
                    model.fit()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .help("适合窗口 ⌘0").accessibilityLabel("适合窗口").accessibilityIdentifier("atlas.fit")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18).frame(height: 42)
        .disabled(!model.ready)
    }
}

enum AtlasNumber {
    static func label(_ stops: Double, percent: Bool) -> String {
        let value = exp2(stops) * (percent ? 100 : 1)
        let suffix = percent ? "%" : "×"
        if value >= 100000 || value < 0.01 { return String(format: "%.1e", value) + suffix }
        if percent && value >= 10 { return String(format: "%.0f", value) + suffix }
        return value.formatted(.number.precision(.fractionLength(0...2))) + suffix
    }
}

private struct AtlasStatus: View {
    @Bindable var model: AtlasSession

    var body: some View {
        VStack(spacing: 0) {
            if model.mode == .timeline {
                HStack(spacing: 12) {
                    Text("时间轴长度").font(.body.weight(.medium)).foregroundStyle(.primary)
                    Button {
                        model.stepTime(by: -0.5)
                    } label: {
                        Image(systemName: "minus")
                    }
                    .accessibilityLabel("缩短时间轴").help("缩短时间轴").disabled(model.time.expansion <= 0)
                    .accessibilityIdentifier("atlas.shorten")
                    Slider(
                        value: Binding(
                            get: { TimeViewport.slider(for: model.time.expansion) },
                            set: { model.scrubTime(to: TimeViewport.expansion(for: $0)) }), in: 0...1
                    ) { Text("时间轴长度") }
                    .labelsHidden().accessibilityElement(children: .combine)
                    .accessibilityLabel("时间轴长度")
                    .accessibilityValue(AtlasNumber.label(model.time.expansion, percent: false))
                    .accessibilityIdentifier("atlas.length")
                    Button {
                        model.stepTime(by: 0.5)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("拉长时间轴").accessibilityLabel("拉长时间轴").accessibilityIdentifier("atlas.lengthen")
                    .disabled(model.time.expansion >= 600)
                    Text(AtlasNumber.label(model.time.expansion, percent: false))
                        .font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .monospacedDigit().lineLimit(1).frame(width: 90, alignment: .trailing)
                        .accessibilityIdentifier("atlas.lengthValue")
                    Button("收至全程") { model.fit() }.accessibilityIdentifier("atlas.compact")
                }.buttonStyle(.borderless).padding(.horizontal, 22).frame(height: 40)
            }
            HStack(spacing: 10) {
                if let item = model.selectedNode, let projection = model.projection {
                    Image(systemName: item.symbol).foregroundStyle(.tint).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            .accessibilityIdentifier("atlas.selection")
                        Text(
                            projection.tree.chain(to: item.id).dropLast().compactMap {
                                projection.tree.nodes[$0]?.title
                            }.joined(separator: " › ")
                        )
                        .font(.caption).lineLimit(1).truncationMode(.head)
                    }.help(item.path)
                    Spacer(minLength: 4)
                    if let time = model.event {
                        if time.canOverride {
                            Button {
                                model.editTime()
                            } label: {
                                Label(
                                    time.date.formatted(date: .numeric, time: .shortened),
                                    systemImage: time.source == .personal ? "calendar.badge.clock" : "calendar")
                            }.help(time.source.label + " · 设置个人时间")
                                .accessibilityLabel(
                                    time.source.label + "，" + time.date.formatted(date: .numeric, time: .standard)
                                )
                                .accessibilityHint("设置个人时间").accessibilityIdentifier("atlas.date")
                        } else {
                            Label(time.date.formatted(date: .numeric, time: .shortened), systemImage: "clock")
                                .font(.callout.weight(.medium)).lineLimit(1)
                                .help("文件修改时间").accessibilityIdentifier("atlas.modified")
                            Button("导入副本…") { model.importSelectedCopy() }
                                .disabled(model.owner?.writable != true)
                                .help("导入待整理后可以指定个人时间，保留原件。")
                                .accessibilityIdentifier("atlas.adopt")
                        }
                    } else if item.isFile, projection.undatedIDs.contains(item.id) {
                        Button("补充时间…") { model.editTime() }
                            .help("云端没有提供原始时间，可指定个人时间。")
                            .accessibilityIdentifier("atlas.assignMissingDate")
                    }
                    Button {
                        model.reveal(item.id)
                    } label: {
                        Label("定位", systemImage: "scope").labelStyle(.iconOnly)
                    }
                    .help("定位到所选项").accessibilityIdentifier("atlas.reveal")
                    if !item.isFile && !item.children.isEmpty {
                        Button(model.folded.contains(item.id) ? "展开" : "折叠") { model.toggleFold(item.id) }
                            .accessibilityIdentifier("atlas.fold")
                    }
                    if item.isFile {
                        Button {
                            model.learnFromSelection()
                        } label: {
                            Label("在课堂资料中整理", systemImage: "doc.text.magnifyingglass").labelStyle(.iconOnly)
                        }.help("在课堂资料中整理所选文件").accessibilityIdentifier("atlas.classroom")
                    }
                    if item.id != AtlasTree.root {
                        Button(item.isFile ? "打开" : "只看此分支") { model.open(item.id) }
                            .accessibilityIdentifier("atlas.open")
                    }
                } else {
                    Text(model.mode == .timeline ? "拖动中轴改变长度，拖动空白处平移。" : "点选节点查看路径，双击打开文件或进入分支。")
                        .foregroundStyle(.primary).font(.body.weight(.medium)).lineLimit(1)
                    Spacer()
                    if let projection = model.projection, model.mode == .timeline,
                        let first = projection.timeline.events.first, let last = projection.timeline.events.last
                    {
                        Text(
                            first.date.formatted(date: .numeric, time: .omitted) + " – "
                                + last.date.formatted(date: .numeric, time: .omitted)
                        )
                        .font(.body.weight(.medium)).foregroundStyle(.primary).monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 18).frame(height: 50)
        }
    }
}

private struct AtlasNavigator: View {
    @Bindable var model: AtlasSession
    @State private var term = ""
    private var keys: [String] {
        guard let graph = model.projection else { return [] }
        let ids = model.mode == .timeline ? model.ordered : graph.tree.subtree(model.scope)
        guard !term.isEmpty else { return ids }
        return ids.filter { graph.tree.nodes[$0]?.title.localizedStandardContains(term) == true }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("定位资料").font(.headline)
            TextField("按名称查找", text: $term)
            List(keys, id: \.self) { id in
                if let item = model.projection?.tree.nodes[id] {
                    Button {
                        model.showsNavigator = false
                        model.reveal(id)
                    } label: {
                        HStack {
                            Image(systemName: item.symbol).foregroundStyle(.tint).frame(width: 18)
                            VStack(alignment: .leading) {
                                Text(item.title).lineLimit(1)
                                if !item.path.isEmpty {
                                    Text(item.path).lineLimit(1).truncationMode(.middle).font(.caption)
                                }
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("atlas.jump." + id)
                }
            }.listStyle(.inset).accessibilityLabel("资料导航")
        }.padding(16).frame(width: 342, height: 366)
    }
}

extension FileTime.Source {
    var label: String {
        switch self {
        case .personal: return "个人指定"
        case .document: return "文档时间"
        case .lesson: return "课次时间"
        case .file: return "文件修改时间"
        }
    }
}

private struct TimeEditor: View {
    let model: AtlasSession
    let item: AtlasNode
    let original: FileTime?
    let generation: UUID
    @State private var value: Date
    @Environment(\.dismiss) private var dismiss

    init(model: AtlasSession, item: AtlasNode, original: FileTime?, generation: UUID) {
        self.model = model
        self.item = item
        self.original = original
        self.generation = generation
        _value = State(initialValue: original?.date ?? .now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("资料时间").font(.title2.bold())
            Text(item.title).font(.headline)
            if let original {
                Text(original.source.label + " · " + original.date.formatted(date: .complete, time: .standard))
                    .foregroundStyle(.secondary)
            } else {
                Text("这份资料没有原始时间。请选择实际日期和时间，保存后才会加入时间线。")
                    .foregroundStyle(.secondary)
            }
            DatePicker("日期与时间", selection: $value, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.field).accessibilityIdentifier("atlas.dateInput")
            Text(
                model.owner?.cloud?.binding?.personal.times == true
                    ? "个人时间会同步到已连接的私有仓库，资料文件保持原样。"
                    : "个人时间保存在本机和私人备份中，资料文件保持原样。"
            ).font(.callout)
            HStack {
                if original?.source == .personal {
                    Button("恢复自动时间") { save(nil) }.accessibilityIdentifier("atlas.dateReset")
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    // An unedited instant keeps sub-minute precision. A new value
                    // must not inherit invisible seconds from a file's mtime.
                    let edited = Calendar.current.dateInterval(of: .minute, for: value)?.start ?? value
                    save(value == original?.date ? value : edited)
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier(
                    "atlas.dateSave")
            }
        }.padding(24).frame(width: 438)
    }

    private func save(_ date: Date?) {
        guard let owner = model.owner, let library = owner.library else { return }
        dismiss()
        owner.perform("保存个人时间") {
            let next: Snapshot
            if let original {
                next = try await library.setEventTime(path: item.path, expected: original, to: date)
            } else if let date {
                next = try await library.assignMissingTime(path: item.path, generation: generation, to: date)
            } else {
                return
            }
            owner.accept(next, revealAtlasID: next.undated.contains(item.path) ? nil : item.id)
        }
    }
}

private struct MapHelp: View {
    let mode: AtlasMode
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(mode.title).font(.headline)
            if mode == .tree {
                Text("每个文件夹是一个分支。点击箭头折叠，双击文件夹只看该分支。")
            } else {
                Text("垂直拖动时间轴或捏合可无级调整时间间距。拥挤时文件向左右分枝，圆点始终对应原始时间。")
                Text("按住 ⌘ 捏合或滚动可以单独缩放整个视图。")
            }
            Text("拖动空白处或双指滚动平移。用方向键浏览，回车打开，⇧ 加方向键平移。")
            Text("点数量标记逐级放大。选中文件后可在下栏查看日期，散件可先导入副本。")
            Text("⌘0 适合窗口 · ⌘F 搜索 · ⌘1 返回学习")
        }.padding(18).frame(width: 300).fixedSize(horizontal: false, vertical: true)
    }
}
