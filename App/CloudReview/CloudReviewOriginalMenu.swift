import StudyStore
import SwiftUI

/// Explicit user action only. The app never opens an LFS pointer, executes a
/// repository command or passes an arbitrary URL to a system application.
struct CloudReviewOriginalMenu: View {
    let model: CloudModel
    let choices: [(VaultVersionSide, String)]
    let identifier: String
    let open: @MainActor (VaultVersionSide) async throws -> CloudVersionPreview
    @State private var preview: CloudVersionPreview?
    @State private var loading: Task<Void, Never>?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if loading != nil {
                    ProgressView().controlSize(.small)
                    Text("正在核对原件…").font(.callout)
                    TransferMonitor(model: model).labelStyle(.iconOnly)
                    Button("取消") { loading?.cancel() }
                        .accessibilityIdentifier(identifier + ".cancel")
                } else {
                    Menu("打开原件", systemImage: "paperclip") {
                        ForEach(choices, id: \.0.rawValue) { selection in
                            Button(selection.1) { show(selection.0) }
                                .accessibilityIdentifier(identifier + "." + selection.0.rawValue)
                        }
                    }
                    .fixedSize().accessibilityIdentifier(identifier)
                    Text("需要时会下载所选版本。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let issue {
                CloudReviewNote(text: issue, warning: true)
            }
        }
        .sheet(item: $preview) { file in
            AttachmentPreview(
                url: file.url, root: model.library.home.appendingPathComponent("Cloud/Previews"),
                displayName: file.name)
        }
        .onChange(of: model.downloadOwner) { _, _ in
            loading?.cancel(); preview = nil; issue = nil
        }
        .onDisappear { loading?.cancel() }
    }

    private func show(_ side: VaultVersionSide) {
        guard loading == nil else { return }
        let owner = model.downloadOwner
        loading = Task {
            defer { loading = nil }
            issue = nil
            do {
                let item = try await model.withDependentTransfer(owner: owner) { try await open(side) }
                try Task.checkCancellation()
                guard owner == model.downloadOwner else { throw CancellationError() }
                preview = item
            } catch is CancellationError {} catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
