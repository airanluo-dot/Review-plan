import AppKit
import StudyStore
import SwiftUI

extension DownloadLocationPolicy {
    /// Resolve the registry on each use. An idle task can outlive an open
    /// window or the registration of a new external library.
    @MainActor static func reviewPlan(_ model: CloudModel?, owner: DownloadOwner) -> Self {
        let attached = model != nil
        return Self { [weak model] folder in
            let live = try await MainActor.run { [weak model] in
                if attached {
                    guard let model, model.permitsDownloadOwner(owner, existingLink: true) else {
                        throw DownloadJobError.unknown
                    }
                } else if owner != DownloadOwner.local(profile: LibraryLocation.profile) {
                    throw DownloadJobError.unknown
                }
                var roots = CloudCenter.shared.models.values.flatMap { [$0.library.root, $0.library.home] }
                if let model { roots += [model.library.root, model.library.home] }
                return roots
            }
            try Self.check(folder, outside: live)
            try LibraryLocation.checkDownloadFolder(folder)
        }
    }
}

struct DownloadLocationControls: View {
    let model: CloudModel?
    let owner: DownloadOwner
    @State private var path: String?
    @State private var issue: String?
    @State private var updating = false

    var body: some View {
        Section {
            LabeledContent("默认下载文件夹") {
                Text(path ?? (issue == nil ? "每次选择" : "需要重新选择"))
                    .lineLimit(1).truncationMode(.middle)
                    .privacySensitive().help(path ?? "可为当前下载范围单独选择文件夹。")
                    .accessibilityIdentifier("cloud.download.defaultPath")
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(path == nil ? "选择文件夹…" : "更改文件夹…") { choose() }
                    .accessibilityIdentifier("cloud.download.chooseDefault")
                if path != nil {
                    Button("在访达中打开") { update(reveal: true) }
                        .accessibilityIdentifier("cloud.download.openDefault")
                }
                Spacer()
                if path != nil || issue != nil {
                    Button("每次选择") { update(forget: true) }
                        .accessibilityIdentifier("cloud.download.clearDefault")
                }
            }.disabled(updating)
        } footer: {
            Text("仅用于此处手动添加的链接。每次下载前仍可换位置，资料库同步的原件仍按课次存放。")
        }
        .task(id: owner) {
            path = nil
            issue = nil
            await refresh()
        }
    }

    private func choose() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.prompt = "设为默认文件夹"
        picker.message = "选择资料库以外的位置，作为手工链接下载的默认文件夹。"
        if picker.runModal() == .OK, let url = picker.url { update(selected: url) }
    }

    private func update(selected: URL? = nil, forget: Bool = false, reveal: Bool = false) {
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            await refresh(selected: selected, forget: forget, reveal: reveal)
        }
    }

    private func refresh(selected: URL? = nil, forget: Bool = false, reveal: Bool = false) async {
        let policy = DownloadLocationPolicy.reviewPlan(model, owner: owner)
        do {
            if forget {
                try await DownloadLocations.shared.forget(for: owner)
            } else if let selected {
                try await DownloadLocations.shared.save(DownloadDirectory(selected), for: owner, policy: policy)
            }
            let value = try await DownloadLocations.shared.resolve(for: owner, policy: policy)
            try Task.checkCancellation()
            path = value?.url.path
            issue = nil
            if reveal, let value {
                guard NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: value.url.path) else {
                    throw DownloadJobError.chooseAgain
                }
            }
        } catch is CancellationError {} catch {
            if selected == nil { path = nil }
            issue =
                (error as? DownloadJobError)?.localizedDescription
                ?? DownloadJobError.chooseAgain.localizedDescription
        }
    }
}
