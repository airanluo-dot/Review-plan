import AppKit
import StudyCore
import StudyStore
import SwiftUI

struct DownloadLinkRequest: Identifiable {
    let id = UUID()
    let owner: DownloadOwner
    var existing: DownloadJob?
    var needsFolder = false
}

struct DownloadLinkSheet: View {
    let request: DownloadLinkRequest
    let model: CloudModel?
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var proposedName = ""
    @State private var directory: DownloadDirectory?
    @State private var saveDefault = false
    @State private var rememberLink = false
    @State private var selectedByUser = false
    @State private var issue: String?
    @State private var starting = false
    @FocusState private var addressFocused: Bool

    private var suggested: String { (try? PublicDownloadLink(address).suggestedName) ?? "使用链接中的文件名" }
    private var needsFolder: Bool { request.existing == nil || request.needsFolder }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.existing == nil ? "从链接下载资料" : "继续下载资料", systemImage: "arrow.down.circle")
                .font(.title2.bold())
            Text("只连接公开的 HTTPS 文件地址。下载后可在访达中查看，不会自动打开文件或导入课程。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("文件链接").gridColumnAlignment(.trailing)
                    TextField("https://", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .privacySensitive()
                        .autocorrectionDisabled()
                        .focused($addressFocused)
                        .accessibilityLabel("公开文件链接")
                        .accessibilityIdentifier("cloud.download.url")
                }
                GridRow {
                    Text("文件名")
                    if let item = request.existing {
                        Text(verbatim: item.outputName ?? "原文件").lineLimit(1).truncationMode(.middle)
                    } else {
                        TextField(suggested, text: $proposedName)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("自定文件名，可不填")
                            .accessibilityIdentifier("cloud.download.name")
                    }
                }
                if needsFolder {
                    GridRow {
                        Text("保存到")
                        HStack {
                            Text(directory?.url.path ?? (request.needsFolder ? "请重新选择原来的文件夹" : "选择存放位置"))
                                .foregroundStyle(directory == nil ? .secondary : .primary)
                                .lineLimit(1).truncationMode(.middle)
                                .privacySensitive()
                                .help(directory?.url.path ?? "请选取一个本地文件夹")
                            Spacer()
                            Button("选择文件夹…", action: chooseDestination)
                                .accessibilityIdentifier("cloud.download.destination")
                        }
                    }
                }
            }
            if selectedByUser && request.existing == nil {
                Toggle("设为此处的默认下载文件夹", isOn: $saveDefault)
                    .accessibilityIdentifier("cloud.download.useDefault")
            }
            Toggle("用本机钥匙串记住此链接，便于下次继续", isOn: $rememberLink)
                .accessibilityIdentifier("cloud.download.remember")
            Text(
                rememberLink
                    ? "仅保存这条手工链接，包括可能包含的临时参数。下载完成或取消后清除。过期时仍需更新链接。"
                    : "链接只在本次运行中保留。重新打开 App 后，未完成的任务需要再次提供原链接。重名时会自动编号。"
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cloud.download.error")
            }
            HStack {
                if starting { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cloud.download.close")
                    .disabled(starting)
                Button(request.existing == nil ? "开始下载" : "继续下载", action: start)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(address.isEmpty || starting)
                    .accessibilityIdentifier("cloud.download.start")
            }
        }
        .padding(22)
        .frame(width: 488)
        .onAppear {
            addressFocused = true
            rememberLink = request.existing?.remembersLink == true
        }
        .task(id: request.id) {
            guard request.existing == nil, directory == nil else { return }
            do {
                let saved = try await DownloadLocations.shared.resolve(
                    for: request.owner, policy: .reviewPlan(model, owner: request.owner))
                guard !Task.isCancelled, !selectedByUser, !starting else { return }
                directory = saved
            } catch is CancellationError {} catch {
                guard !selectedByUser, !starting else { return }
                issue = "上次选择的文件夹暂时不可用，请重新选择。"
            }
        }
        .onDisappear {
            address = ""; directory = nil
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选取存放位置"
        panel.message = "下载资料将单独保存到所选文件夹。"
        if panel.runModal() == .OK, let selected = panel.url {
            do {
                directory = try DownloadDirectory(selected)
                selectedByUser = true
                issue = nil
            } catch { issue = DownloadJobError.chooseAgain.localizedDescription }
        }
    }

    private func start() {
        guard !starting else { return }
        do {
            let link = try PublicDownloadLink(address)
            let name = proposedName.isEmpty ? nil : try PublicDownloadLink.filename(proposedName)
            if needsFolder && directory == nil { chooseDestination() }
            guard directory != nil || !needsFolder else { return }
            starting = true
            issue = nil
            Task {
                defer { starting = false }
                do {
                    guard
                        model?.permitsDownloadOwner(request.owner, existingLink: request.existing != nil)
                            ?? (request.owner == DownloadOwner.local(profile: LibraryLocation.profile))
                    else {
                        throw DownloadJobError.unknown
                    }
                    let policy = DownloadLocationPolicy.reviewPlan(model, owner: request.owner)
                    if let existing = request.existing {
                        try await PublicDownloads.shared.resume(
                            existing.id, owner: request.owner, link: link, reauthorize: directory?.url,
                            policy: policy,
                            rememberLink: rememberLink)
                    } else if let directory {
                        if saveDefault && selectedByUser {
                            try await DownloadLocations.shared.save(directory, for: request.owner, policy: policy)
                        }
                        _ = try await PublicDownloads.shared.enqueue(
                            link, destination: directory.url, filename: name, owner: request.owner,
                            selection: directory, policy: policy, rememberLink: rememberLink)
                    }
                    address = ""
                    dismiss()
                } catch { issue = (error as? DownloadJobError)?.localizedDescription ?? "无法建立下载任务，请检查文件夹权限。" }
            }
        } catch { issue = error.localizedDescription }
    }
}
