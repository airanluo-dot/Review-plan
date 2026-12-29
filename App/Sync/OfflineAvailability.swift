import StudyStore
import SwiftUI

struct OfflineAvailability: View {
    let model: CloudModel
    let session: Session
    let summary: CloudSummary
    @State private var result: OfflineInventory?
    @State private var failure: String?
    @State private var refresh = UUID()
    @State private var checking = false

    private struct Request: Equatable {
        let id: UUID
        let assets: [CloudAsset]
        let busy: Bool
        let generation: UUID?
    }

    var body: some View {
        Section("离线可用性") {
            if let result {
                LabeledContent("本机已校验原件", value: "\(result.available) / \(result.total)")
                if !result.missing.isEmpty {
                    LabeledContent("缺件所需空间", value: cloudBytes(result.requiredBytes))
                    paths("仅云端", result.cloudOnly)
                    paths("下载失败", result.failed)
                    paths("丢失或未通过校验", result.unavailable)
                    if !result.unavailable.isEmpty {
                        Text("请在附件与空间核对原件。不会覆盖本机文件，也不会将丢失视为删除。")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if checking {
                ProgressView("正在核对原件大小与摘要…").controlSize(.small)
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            HStack {
                Button("检查离线可用性") { refresh = UUID() }
                    .disabled(checking || model.busy)
                Button("下载缺失原件") { download(result?.missing ?? []) }
                    .disabled(!canDownload || result?.missing.isEmpty != false)
                Button("重试失败项") { download(result?.failed ?? []) }
                    .disabled(!canDownload || result?.failed.isEmpty != false)
            }
        }
        .task(
            id: Request(
                id: refresh, assets: summary.assets, busy: model.busy,
                generation: session.snapshot?.generation)
        ) {
            result = nil
            failure = nil
            checking = !model.busy
            guard checking else { return }
            do {
                let value = try await model.library.offlineInventory()
                guard !Task.isCancelled else { return }
                result = value
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            checking = false
        }
    }

    @ViewBuilder private func paths(_ title: String, _ list: [String]) -> some View {
        if !list.isEmpty {
            DisclosureGroup("\(title)（\(list.count)）") {
                ForEach(list, id: \.self) { path in Text(path).textSelection(.enabled) }
            }
        }
    }

    private var canDownload: Bool { !model.busy && model.canRequestSync }

    private func download(_ paths: [String]) {
        model.run("正在补齐原件") { service in
            try await session.materialize(paths, with: service, protectingAll: true)
            let check = try await model.library.offlineInventory()
            if !check.missing.isEmpty { throw SyncIssue.waitingForDownload(check.missing) }
        }
    }
}

struct OriginalLimitsHelp: View {
    var body: some View {
        Text("新附件默认超过 16 MiB 才使用 Git LFS，已有原件需手动转换。单个 LFS 原件默认上限 2 GiB，单次原件传输预算另计，默认为 2 GiB。可在资料库的“附件与空间”分别调整。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Text("本机缓存与去重后的传输估算不代表 GitHub 账单，实际余量未知。")
            .font(.callout).foregroundStyle(.secondary)
        Link("在 GitHub 查看用量", destination: URL(string: "https://github.com/settings/billing/usage")!)
    }
}
