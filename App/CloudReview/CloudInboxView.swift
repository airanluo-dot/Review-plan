import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct CloudInboxSource: Identifiable {
    let path: String
    let version: VaultBlob
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var ext: String { (path as NSString).pathExtension.lowercased() }
    var supported: Bool {
        version.size > 0 && ContentPath.attachmentTypes.contains(ext) && !ContentPath.ignored(name)
    }
}

@MainActor
struct CloudInboxView: View {
    let session: Session
    let model: CloudModel
    @State private var claimed = false
    @State private var selected = Set<String>()
    @State private var selectedClaim: UUID?
    @State private var preview: CloudVersionPreview?
    @State private var requestClaim = false
    @State private var search = ""
    @State private var feedback: String?

    private var raw: [CloudInboxSource] {
        (model.summary?.inbox ?? [:]).map { .init(path: $0.key, version: $0.value) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
    private var claims: [VaultIntake] {
        (model.summary?.claims ?? []).sorted {
            ($0.sourceEntries.first?.originalPath ?? "") < ($1.sourceEntries.first?.originalPath ?? "")
        }
    }
    private var active: VaultIntake? { claims.first { $0.id == selectedClaim } }
    private var selection: [CloudInboxSource] { raw.filter { selected.contains($0.path) } }
    private var blocked: String? { CloudReviewInfo.blocked(model.summary) }
    private var visible: [CloudInboxSource] {
        raw.filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Picker("收件箱范围", selection: $claimed) {
                    Text("待领取 \(raw.count)").tag(false)
                    Text("已领取 \(claims.count)").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityIdentifier("cloud.inbox.scope")
                Spacer()
                Button("检查更新", systemImage: "arrow.clockwise") { model.synchronize() }
                    .disabled(model.busy || model.summary?.binding?.paused != false)
                    .accessibilityIdentifier("cloud.inbox.refresh")
                    .help("同步资料库并检查 GitHub 上新到的文件")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if let message = blocked ?? feedback {
                CloudReviewNote(text: message, warning: blocked != nil)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .accessibilityIdentifier("cloud.inbox.notice")
            }
            if claimed { claimList } else { uploadList }
        }
        .onChange(of: model.summary?.binding?.id, initial: true) { _, _ in
            claimed = raw.isEmpty && !claims.isEmpty
            selected = []
            selectedClaim = claims.first?.id
            search = ""
            feedback = nil
        }
        .onChange(of: model.summary?.binding?.confirmedCommit) { _, _ in
            selected.formIntersection(raw.map(\.path))
            if active == nil { selectedClaim = claims.first?.id }
        }
        .onChange(of: model.downloadOwner) { _, _ in
            preview = nil; selected = []; feedback = nil
        }
        .sheet(item: $preview) { item in
            AttachmentPreview(
                url: item.url, root: model.library.home.appendingPathComponent("Cloud/Previews"),
                displayName: item.name)
        }
    }

    @ViewBuilder private var uploadList: some View {
        if raw.isEmpty {
            ContentUnavailableView {
                Label("没有待领取的文件", systemImage: "tray")
            } description: {
                let folder = model.summary?.binding?.manifest.inboxRoot ?? "inbox"
                Text("在 GitHub 网页将文档或原件上传到 \(folder)/，然后点“检查更新”。")
            }
            .accessibilityIdentifier("cloud.inbox.empty")
        } else {
            HSplitView {
                VStack(spacing: 4) {
                    TextField("查找上传文件", text: $search)
                        .textFieldStyle(.roundedBorder).padding(8)
                        .accessibilityIdentifier("cloud.inbox.search")
                    List(visible, selection: $selected) { item in
                        CloudReviewRow(
                            name: item.name,
                            subtitle: item.supported ? CloudReviewInfo.size(item.version.size) : "格式不支持",
                            symbol: CloudReviewInfo.symbol(item.path)
                        )
                        .tag(item.path).help(item.path)
                        .accessibilityIdentifier("cloud.inbox.raw." + item.version.oid)
                    }
                    .listStyle(.inset).accessibilityIdentifier("cloud.inbox.files")
                    HStack {
                        Button("全选显示项") { selected.formUnion(visible.filter(\.supported).map(\.path)) }
                            .accessibilityIdentifier("cloud.inbox.selectAll")
                        Spacer()
                        Button("清除") { selected.removeAll() }.disabled(selected.isEmpty)
                            .accessibilityIdentifier("cloud.inbox.clear")
                    }
                    .controlSize(.small).padding(10)
                }.frame(minWidth: 170, idealWidth: 205, maxWidth: 300)
                selectionDetails.frame(minWidth: 310)
            }
        }
    }

    private var selectionDetails: some View {
        let files = selection
        return VStack(alignment: .leading, spacing: 10) {
            Text(files.isEmpty ? "选择待整理的文件" : "已选 \(files.count) 个文件").font(.headline)
            Text("按住 ⌘ 键可多选。请把正文和它引用的图片、PDF 等原件一起领取。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(files) { item in
                HStack(spacing: 8) {
                    CloudReviewRow(name: item.name, subtitle: item.path, symbol: CloudReviewInfo.symbol(item.path))
                    if item.supported {
                        Button("预览") { showPreview(item) }
                            .disabled(model.busy).buttonStyle(.borderless)
                            .accessibilityLabel("预览 \(item.name)").accessibilityIdentifier("cloud.inbox.preview")
                    } else {
                        Label("不支持", systemImage: "exclamationmark.triangle").font(.caption)
                    }
                }
            }.listStyle(.inset)
            if !files.isEmpty {
                let size = CloudReviewInfo.size(files.reduce(0) { $0 + $1.version.size })
                Text("Git 文件共 \(size)。LFS 指针只计指针大小，预览时会下载原件。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("领取所选文件…") { requestClaim = true }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(
                        files.isEmpty || files.contains(where: { !$0.supported }) || blocked != nil || model.busy
                    )
                    .accessibilityIdentifier("cloud.inbox.claim")
                    .confirmationDialog(
                        "领取 \(files.count) 个文件？", isPresented: $requestClaim, titleVisibility: .visible
                    ) {
                        Button("确认领取") { claim(files) }.accessibilityIdentifier("cloud.inbox.claim.confirm")
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("将在 GitHub 上把所选版本移入已领取区域。原始字节会保留，选好课次后再导入正文。")
                    }
            }
        }.padding(14)
    }

    @ViewBuilder private var claimList: some View {
        if claims.isEmpty {
            ContentUnavailableView {
                Label("还没有已领取的文件", systemImage: "tray.and.arrow.down")
            } description: {
                Text("从“待领取”中选择上传文件，领取后再决定放入哪个课次。")
            }
        } else {
            HSplitView {
                List(claims, selection: $selectedClaim) { claim in
                    let primary = claim.sourceEntries.first?.originalPath ?? "文件"
                    CloudReviewRow(
                        name: (primary as NSString).lastPathComponent,
                        subtitle: "共 \(claim.sourceEntries.count) 个文件", symbol: "tray.full"
                    )
                    .tag(claim.id).help(primary)
                }
                .listStyle(.inset).frame(minWidth: 148, idealWidth: 186, maxWidth: 260)
                .accessibilityIdentifier("cloud.inbox.claims")
                if let active, let manifest = model.summary?.binding?.manifest {
                    CloudInboxImport(
                        session: session, model: model, intake: active, manifest: manifest, preview: showPreview,
                        complete: { remaining in
                            feedback = "这批文件已有导入回执，原始版本保留在 GitHub 历史中。"
                            selectedClaim = remaining.claims.first?.id
                            claimed = !remaining.claims.isEmpty
                        }
                    )
                    .id(active.id).frame(minWidth: 330)
                } else {
                    ContentUnavailableView("选择一批原件", systemImage: "tray")
                }
            }
        }
    }

    private func showPreview(_ file: CloudInboxSource) {
        model.run("正在读取原件") { coordinator in
            let file = try await coordinator.previewInbox(path: file.path, version: file.version)
            try Task.checkCancellation()
            preview = file
        }
    }

    private func claim(_ files: [CloudInboxSource]) {
        let selectedFiles = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.version) })
        let head = model.summary?.binding?.confirmedCommit
        feedback = nil
        model.run("正在检查引用并领取文件") { coordinator in
            guard let head, model.summary?.binding?.confirmedCommit == head else { throw SyncIssue.stalePreview }
            let next = try await coordinator.claim(selectedFiles, expectedHead: head)
            if let record = next.claims.first(where: {
                $0.sourceCommit == head && $0.sourceEntries.count == files.count
                    && $0.sourceEntries.allSatisfy { selectedFiles[$0.originalPath] == $0.blob }
            }) {
                selectedClaim = record.id
                claimed = true
                feedback = nil
            } else {
                feedback = "另一台 Mac 已处理这批上传，请检查最新课程。"
            }
            selected.removeAll()
        }
    }
}
