import AppKit
import StudyStore
import SwiftUI

struct CloudAssetManager: View {
    let session: Session
    let model: CloudModel
    @State private var renamed: CloudAsset?
    @State private var name = ""
    @State private var removing: CloudAsset?
    @State private var conversion: CloudAsset?
    @State private var preview: OriginalPreview?
    @State private var search = ""
    @State private var onlyWaiting = false
    @State private var options = SyncOptions()
    @State private var footprint: CloudStorageUsage?
    @State private var received: PreviewCacheSummary?
    @State private var onlyCurrentLesson = false
    @State private var local = [CloudAsset]()
    @State private var preparing = false
    @State private var visibleLimit = 80

    private struct InventoryRequest: Equatable {
        let library: UUID?
        let owner: DownloadOwner
        let busy: Bool
        let generation: UUID?
    }

    private struct OriginalPreview: Identifiable {
        let url: URL
        let lease: AssetReaderLease?
        var id: String { url.path }
    }

    private var items: [CloudAsset] {
        (model.binding == nil ? local : model.summary?.assets ?? []).filter {
            (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search))
                && (model.binding == nil || !onlyWaiting || !$0.isLocal)
                && (!onlyCurrentLesson || $0.lessonID == session.lesson?.id)
        }
    }

    var body: some View {
        Form {
            if let summary = model.summary, let binding = summary.binding {
                Section("本机与云端") {
                    LabeledContent("本机附件", value: cloudBytes(summary.localSize))
                    LabeledContent("其中下载的副本", value: cloudBytes(summary.cacheSize))
                    LabeledContent("待传文件估计", value: cloudBytes(summary.pendingSize))
                    HStack {
                        Text("GitHub 账户可用额度未知").foregroundStyle(.secondary)
                        Spacer()
                        Link("在 GitHub 查看用量", destination: URL(string: "https://github.com/settings/billing")!)
                    }
                    HStack {
                        Button("下载全部原件") {
                            model.run("正在下载原件") { service in
                                try await session.materialize(
                                    summary.assets.filter { !$0.isLocal }.map(\.path), with: service,
                                    protectingAll: true)
                            }
                        }.disabled(model.busy || !summary.assets.contains(where: { !$0.isLocal }))
                        Button("释放可回收副本") {
                            model.perform("正在核对本机副本") {
                                let count = try await model.library.clearVerifiedCache()
                                model.feedback = "已释放 \(cloudBytes(count))。"
                            }
                        }.disabled(model.busy)
                    }
                    DisclosureGroup("查看本机占用明细") {
                        if let usage = footprint {
                            LabeledContent("同步基线和文件对象", value: cloudBytes(usage.gitObjects))
                            LabeledContent("暂存的原件版本", value: cloudBytes(usage.originals))
                            LabeledContent("未完成的下载", value: cloudBytes(usage.staging))
                            LabeledContent("待传记录", value: cloudBytes(usage.privateState))
                            LabeledContent("临时预览", value: cloudBytes(usage.previews))
                            LabeledContent("回收站", value: cloudBytes(usage.trash))
                            LabeledContent("本机恢复点和原版本", value: cloudBytes(usage.journal))
                            Text("按本机文件分配空间估算。恢复点、回收站和待传原件不参与缓存清理。")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .task(id: model.busy) {
                        if !model.busy { footprint = try? await model.library.syncStorage() }
                    }
                    DisclosureGroup("原件保存与传输限制") { preferences(binding) }
                }.onChange(of: binding.options, initial: true) { _, value in options = value }
            } else {
                Section {
                    LabeledContent("本机原件", value: cloudBytes(local.reduce(0) { $0 + $1.size }))
                    Text("原件保存在各课次的附件目录。打开、改名、另存副本和回收站操作都在本机完成。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if session.lesson != nil {
                        Button("为当前课次添加附件…") {
                            session.panel = nil
                            Task {
                                await Task.yield(); session.chooseFiles(attachment: true)
                            }
                        }
                    }
                    Button("在访达中显示资料库") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: model.library.root.path)
                    }
                }
            }
            if let received, received.files > 0, model.canUseAccount {
                PreviewCacheSection(model: model, storage: received)
            }
            inventory
        }
        .formStyle(.grouped)
        .task(
            id: InventoryRequest(
                library: model.binding?.id, owner: model.downloadOwner,
                busy: model.busy, generation: nil)
        ) {
            let owner = model.downloadOwner
            guard !model.busy, model.canUseAccount, let coordinator = try? model.coordinator() else { return }
            let result = try? await coordinator.previewCache()
            guard !Task.isCancelled, model.downloadOwner == owner else { return }
            received = result
        }
        .task(
            id: InventoryRequest(
                library: model.binding?.id, owner: model.downloadOwner, busy: model.busy,
                generation: session.snapshot?.generation)
        ) {
            guard model.binding == nil, !model.busy else { return }
            preparing = true
            do {
                let result = try await model.library.localOriginals()
                try Task.checkCancellation()
                local = result
            } catch is CancellationError { return } catch {
                if !Task.isCancelled { model.problem = error.localizedDescription }
            }
            preparing = false
        }
        .onChange(of: model.downloadOwner) { _, _ in
            preview = nil; conversion = nil; removing = nil; renamed = nil; local = []; received = nil
        }
        .alert(
            "重命名附件", isPresented: Binding(get: { renamed != nil }, set: { if !$0 { renamed = nil } }),
            presenting: renamed
        ) { item in
            TextField("文件名", text: $name)
            Button("取消", role: .cancel) {}
            Button("重命名") { change(item, newName: name) }
        } message: { _ in
            Text("请保留扩展名。课次内指向本附件的链接会一起更新。")
        }
        .confirmationDialog(
            "将附件移入回收站？",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { item in
            if !item.isLocal {
                Button("先下载原件再移入回收站") { change(item, newName: nil, download: true) }
                    .accessibilityIdentifier("cloud.asset.archiveDownload")
            }
            Button(item.isLocal ? "移入回收站" : "不下载，保留历史版本信息", role: .destructive) {
                change(item, newName: nil)
            }.accessibilityIdentifier("cloud.asset.archive")
            Button("取消", role: .cancel) {}
        } message: { item in
            let detail =
                item.isLocal
                ? "原件会保存在这台 Mac 的回收站中。"
                : "若不先下载，恢复时可能需要连接 GitHub。如果云端原件不再可用，将无法取回。"
            let sync = model.binding == nil ? "" : "下次同步会提交删除记录。"
            Text("将移除「\((item.path as NSString).lastPathComponent)」和课次中的引用链接。\(detail)\(sync)")
        }
        .confirmationDialog(
            "更换原件存储方式？",
            isPresented: Binding(get: { conversion != nil }, set: { if !$0 { conversion = nil } }),
            titleVisibility: .visible, presenting: conversion
        ) { item in
            Button(item.isLFS ? "转换为普通 Git 文件" : "转换为 Git LFS") {
                model.perform("记录存储方式变更") {
                    try await model.library.convertOriginal(item.id, useLFS: !item.isLFS)
                    model.saved()
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("预计传输 \(cloudBytes(item.size))。会创建新提交，原有历史和文件编号不变。")
        }
        .sheet(item: $preview) { value in
            AttachmentPreview(url: value.url, root: model.library.root)
        }
    }

    @ViewBuilder private var inventory: some View {
        let matching = items
        Section {
            HStack {
                TextField("按附件名称搜索", text: $search).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("cloud.asset.search")
                if model.binding != nil { Toggle("未下载", isOn: $onlyWaiting).toggleStyle(.checkbox) }
                if session.lesson != nil { Toggle("当前课次", isOn: $onlyCurrentLesson).toggleStyle(.checkbox) }
            }
            if preparing && model.binding == nil {
                ProgressView("正在核对本机原件…").controlSize(.small)
            } else if matching.isEmpty {
                Text("没有符合条件的附件。").foregroundStyle(.secondary)
            }
            ForEach(matching.prefix(visibleLimit)) { item in assetRow(item) }
            if matching.count > visibleLimit {
                Button("继续显示（还有 \(matching.count - visibleLimit) 份）") { visibleLimit += 80 }
                    .accessibilityIdentifier("cloud.asset.more")
            }
        } header: {
            Text("附件 · \(matching.count)")
        }
        .onChange(of: search) { _, _ in visibleLimit = 80 }
        .onChange(of: onlyWaiting) { _, _ in visibleLimit = 80 }
        .onChange(of: onlyCurrentLesson) { _, _ in visibleLimit = 80 }
    }

    @ViewBuilder private func preferences(_ binding: CloudBinding) -> some View {
        Toggle("所有附件保持离线", isOn: $options.keepOffline)
        sizeField("下载副本上限", value: $options.cacheLimit, maximum: 1_048_576)
        sizeField("单次原件传输预算", value: $options.transferLimit, maximum: 1_048_576)
        sizeField("新附件转用 LFS 的阈值", value: $options.gitThreshold, maximum: 100)
        sizeField("单个 LFS 原件上限", value: $options.lfsObjectLimit, maximum: 5120)
        Text("这是本机策略。超出 GitHub 套餐或账户预算时仍会停止。更改阈值只影响新附件。")
            .font(.callout).foregroundStyle(.secondary)
        Button("保存限制") {
            model.perform("保存附件设置") {
                try await model.library.updateSyncOptions(options)
                if options.keepOffline { try await model.coordinator().downloadPinned() }
            }
        }.disabled(model.busy || options == binding.options)
    }

    private func sizeField(_ title: String, value: Binding<Int64>, maximum: Int64) -> some View {
        LabeledContent(title) {
            TextField(
                title,
                value: Binding(
                    get: { value.wrappedValue >> 20 },
                    set: { value.wrappedValue = min(max(1, $0), maximum) << 20 }), format: .number
            )
            .labelsHidden().multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder).frame(width: 110)
            Text("MiB").foregroundStyle(.secondary)
        }
    }

    private func assetRow(_ item: CloudAsset) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.isLocal ? "doc" : "icloud.and.arrow.down")
                .font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text((item.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                let storage = model.binding == nil ? "本机原件" : (item.isLFS ? "Git LFS" : "Git")
                Text("\(storage) · \(cloudBytes(item.size)) · \(label(item))")
                    .font(.callout).foregroundStyle(.secondary)
                Text(item.path).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                if let error = item.error {
                    Text(error).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button(item.isLocal ? "打开" : "下载") { open(item, show: item.isLocal) }
                .accessibilityLabel((item.isLocal ? "打开 " : "下载 ") + item.path)
            Menu {
                Button(item.isLocal ? "另存原件副本…" : "下载并另存原件副本…") { export(item) }
                    .accessibilityIdentifier("cloud.asset.export")
                if model.binding != nil {
                    Button(item.pinned ? "取消保持离线" : "保持离线") {
                        model.perform("更新离线设置") {
                            try await model.library.pinOriginal(item.id, pinned: !item.pinned)
                            if !item.pinned && !item.isLocal { try await model.coordinator().hydrate(item.id) }
                        }
                    }
                }
                if item.isLocal {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            model.library.root.appendingPathComponent(item.path)
                        ])
                    }
                    if model.binding != nil {
                        Button("释放下载副本") {
                            model.perform("核对缓存") { try await model.library.evictOriginal(item.id) }
                        }.disabled(!item.canEvict || model.binding?.options.keepOffline == true)
                        Button(item.isLFS ? "转换为普通 Git 文件…" : "转换为 Git LFS…") { conversion = item }
                            .disabled(item.isLFS && item.size > 100 << 20)
                    }
                }
                Divider()
                Button("重命名…") {
                    name = (item.path as NSString).lastPathComponent; renamed = item
                }
                Button("移入回收站…", role: .destructive) { removing = item }
                    .disabled(item.transferIsActive || item.availability == .missing)
                    .accessibilityIdentifier("cloud.asset.trash")
            } label: {
                Label("附件操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden).fixedSize().accessibilityLabel("管理 " + item.path)
            .accessibilityIdentifier("cloud.asset.actions." + item.id.uuidString)
        }.disabled(model.busy)
    }

    private func label(_ item: CloudAsset) -> String {
        switch item.availability {
        case .remoteOnly, .evicted: return "尚未下载"
        case .available: return item.pinned ? "已保持离线" : "可在本机打开"
        case .downloading: return "正在下载"
        case .locallyModified: return "原件待上传"
        case .uploading: return "正在上传"
        case .failed: return "下载失败，可重试"
        case .missing: return "本机原件需核对"
        }
    }

    private func export(_ item: CloudAsset) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选取位置"
        panel.message = "保存一份「\((item.path as NSString).lastPathComponent)」的独立副本。已有同名文件会保留。"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        model.perform("正在保存并核对原件副本") {
            if !item.isLocal { _ = try await model.coordinator().hydrate(item.id) }
            try Task.checkCancellation()
            var protected = CloudCenter.shared.models.values.flatMap { [$0.library.home, $0.library.root] }
            protected.append(URL.applicationSupportDirectory.appendingPathComponent("Review plan"))
            let file = try await model.library.exportOriginal(item, to: directory, excluding: protected)
            model.feedback = "已核对并保存到 " + file.path
        }
    }

    private func open(_ item: CloudAsset, show: Bool) {
        model.perform("检查原件") {
            if !item.isLocal { try await model.coordinator().hydrate(item.id) }
            if show {
                let lease = try await model.library.leaseOriginal(path: item.path)
                preview = .init(url: model.library.root.appendingPathComponent(item.path), lease: lease)
            }
        }
    }

    private func change(_ item: CloudAsset, newName: String?, download: Bool = false) {
        model.perform("更新课次附件") {
            guard await session.flush() else { throw SyncIssue.changed }
            if download { _ = try await model.coordinator().hydrate(item.id) }
            let value: Snapshot
            if let newName {
                value = try await model.library.renameOriginal(item.id, to: newName)
            } else {
                value = try await model.library.deleteOriginal(item.id)
            }
            session.accept(value)
            model.feedback = newName == nil ? "附件已移入本机回收站，可从侧边栏恢复。" : "附件名称和课次链接已一起更新。"
        }
    }
}
