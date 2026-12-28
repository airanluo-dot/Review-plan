import AppKit
import StudyCore
import StudyStore
import SwiftUI

/// The location controls share the original Session, flush and library opener.
/// Switching roots never transfers private state to a similarly named folder.
@MainActor
struct CloudLibraryLocations: View {
    let session: Session
    let didChange: @MainActor () -> Void

    @State private var libraries: [LibraryLocation] = []
    @State private var pending: PendingLibraryMove?
    @State private var plan: LibraryLocation.Move?
    @State private var proposedPath = ""
    @State private var confirmMove = false
    @State private var confirmAbandon = false
    @State private var creating = false
    @State private var name = ""
    @State private var message: String?
    @State private var problem: String?
    @State private var moving = false
    @State private var done = 0
    @State private var total = 0
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Form {
            if let current = session.access { active(current) }
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .accessibilityIdentifier("cloud.location.error")
                }
            } else if let message {
                Section { Text(message).textSelection(.enabled) }
            }
            Section {
                ForEach(libraries) { location in entry(location) }
                ViewThatFits(in: .horizontal) {
                    HStack { libraryActions }
                    VStack(alignment: .leading) { libraryActions }
                }.disabled(unavailable)
            } header: {
                Text("本机与外部资料库")
            } footer: {
                Text("各资料库的课程、私人记录和待同步修改相互独立。打开外部目录会直接使用其中的文件。")
            }
        }
        .formStyle(.grouped)
        .task(id: session.access?.location.id) { await reload() }
        .alert("新建本机资料库", isPresented: $creating) {
            TextField("资料库名称", text: $name).accessibilityIdentifier("cloud.location.name")
            Button("取消", role: .cancel) {}
            Button("新建") { open(.newManaged(named: name)) }
                .accessibilityIdentifier("cloud.location.confirmNew")
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 100)
        } message: {
            Text("创建独立的空白资料库，稍后可在“GitHub 与同步”中连接仓库。")
        }
        .confirmationDialog("切换资料库位置？", isPresented: $confirmMove, titleVisibility: .visible) {
            Button("复制、核对并切换位置") { if let plan { relocate(plan, resuming: nil) } }
            Button("取消", role: .cancel) { plan = nil }
        } message: {
            Text("将课程、已下载的附件和待整理文件复制到新目录，核对后只使用新位置。保留原目录，不复制隐藏项和忽略文件。私人记录、同步队列仍由本机管理。\n\n\(proposedPath)")
        }
        .confirmationDialog("取消未完成的迁移？", isPresented: $confirmAbandon, titleVisibility: .visible) {
            Button("取消迁移并保留文件") {
                guard let pending, let library = session.library else { return }
                perform("取消位置迁移") {
                    try await library.abandonRelocation(pending.id)
                    message = "仍使用原资料库。已复制的文件原样保留，未被接入同步。"
                }
            }
            Button("返回", role: .cancel) {}
        } message: {
            Text("取消后会继续使用原位置。已复制的目录将保留在选定位置，可先在访达中查看。")
        }
    }

    private var unavailable: Bool { operation != nil || session.operation != nil || session.busy != nil }

    @ViewBuilder private var libraryActions: some View {
        Button("新建本机资料库…") {
            name = ""; creating = true
        }
        .accessibilityIdentifier("cloud.location.new")
        Button("打开外部资料库…") {
            let initial = session.access?.location
            session.openFolder()
            if let work = session.operation {
                Task {
                    await work.value
                    await reload()
                    if session.access?.location != initial { didChange() }
                }
            }
        }.accessibilityIdentifier("cloud.location.external")
    }

    private func active(_ access: Access) -> some View {
        Section {
            LabeledContent("名称", value: access.location.displayName)
            pathRow("课程与本机原件", url: access.library.root, identifier: "cloud.location.root")
            DisclosureGroup("本机记录位置") {
                pathRow("私人记录、同步队列与恢复点", url: access.library.home, identifier: "cloud.location.private")
            }
            if moving {
                VStack(alignment: .leading, spacing: 8) {
                    if total > 0 {
                        ProgressView("已核对 \(done) / \(total) 个文件", value: Double(done), total: Double(total))
                            .accessibilityIdentifier("cloud.location.progress")
                    } else {
                        HStack {
                            ProgressView().controlSize(.small); Text("正在检查位置和可用空间…")
                        }
                    }
                    Button("停止迁移") { operation?.cancel() }
                }
            } else if let pending {
                VStack(alignment: .leading, spacing: 9) {
                    Label("位置迁移未完成，仍使用原目录。", systemImage: "folder.badge.questionmark")
                    Text("将核对已复制的文件，原件或目标有变化时会停止。")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("继续迁移") { resume(pending) }
                            .accessibilityIdentifier("cloud.location.resume")
                        Button("查看副本") { revealCopy(pending) }
                        Button("取消迁移…") { confirmAbandon = true }
                    }
                }.disabled(unavailable)
            } else if access.location.kind != .example {
                HStack {
                    Button("迁移到新位置…") { propose(local: false) }
                        .accessibilityIdentifier("cloud.location.move")
                    if access.location.kind == .external {
                        Button("移回应用内…") { propose(local: true) }
                            .accessibilityIdentifier("cloud.location.managed")
                    }
                }.disabled(unavailable)
            }
        } header: {
            Text("当前资料库")
        } footer: {
            if access.location.kind != .example {
                Text("迁移只切换本机的资料位置，不改动 GitHub 仓库。完成前请勿编辑原目录或移除磁盘。")
            }
        }
    }

    private func pathRow(_ label: String, url: URL, identifier: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                Text(url.path).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer()
            Button("在访达中显示") {
                guard FileManager.default.fileExists(atPath: url.path) else {
                    problem = "原位置暂时不可用，请连接磁盘或重新授权。"
                    return
                }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .accessibilityLabel("在访达中显示\(label)").accessibilityIdentifier(identifier)
        }
    }

    private func entry(_ location: LibraryLocation) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(location.displayName).fontWeight(.medium).lineLimit(2)
                Text("\(location.kind == .own ? "应用托管" : "外部目录") · \(location.id.prefix(8))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 10)
            if location.kind == .external {
                Button("重新授权…") { reauthorize(location) }
                    .accessibilityLabel("重新授权\(location.displayName)")
                    .accessibilityIdentifier("cloud.location.authorize.\(location.id)")
            }
            if session.access?.location.sameLocation(as: location) == true {
                Label("正在使用", systemImage: "checkmark").foregroundStyle(.secondary)
            } else {
                Button("打开") { open(location) }
                    .accessibilityLabel("打开\(location.displayName)")
                    .accessibilityIdentifier("cloud.location.open.\(location.id)")
            }
        }.disabled(unavailable)
    }

    private func reload() async {
        libraries = LibraryLocation.saved
        pending = nil
        guard let library = session.library else { return }
        do {
            let value = try await library.pendingRelocation()
            if session.library === library { pending = value }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private func perform(_ title: String, work: @escaping @MainActor () async throws -> Void) {
        guard !unavailable else { return }
        problem = nil
        message = nil
        session.perform(title) {
            defer { operation = nil; moving = false }
            do {
                try await work()
                didChange()
            } catch is CancellationError {
                message = "迁移已停止。原位置仍可使用，已复制的文件可在此继续核对。"
            } catch {
                problem = error.localizedDescription
            }
            await reload()
        }
        operation = session.operation
    }

    private func open(_ location: LibraryLocation) {
        perform("打开资料库") {
            try await session.switchTo(location)
            message = "已打开“\(location.displayName)”。"
        }
    }

    private func chooseFolder(prompt: String, message: String, create: Bool = false) -> URL? {
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true
        chooser.canChooseFiles = false
        chooser.canCreateDirectories = create
        chooser.prompt = prompt
        chooser.message = message
        return chooser.runModal() == .OK ? chooser.url : nil
    }

    private func reauthorize(_ item: LibraryLocation) {
        guard let url = chooseFolder(prompt: "重新授权", message: "请选择“\(item.displayName)”的原目录。仅名称相同的目录不会继承这份记录。")
        else { return }
        do { open(try item.reauthorized(url)) } catch { problem = error.localizedDescription }
    }

    private func propose(local: Bool) {
        guard let current = session.access?.location else { return }
        let parent: URL?
        if local {
            parent = nil
        } else {
            guard let selected = chooseFolder(prompt: "选择存放位置", message: "将在所选文件夹中新建独立目录，不会覆盖已有文件。", create: true)
            else { return }
            parent = selected
        }
        do {
            let next = try current.planMove(to: parent)
            proposedPath = try current.parent(for: next).appendingPathComponent(next.folder).path
            plan = next
            confirmMove = true
        } catch { problem = error.localizedDescription }
    }

    private func resume(_ move: PendingLibraryMove) {
        do {
            relocate(try JSONDecoder().decode(LibraryLocation.Move.self, from: move.request), resuming: move)
        } catch { problem = "无法恢复迁移位置。原资料库和已复制文件均已保留。" }
    }

    private func revealCopy(_ move: PendingLibraryMove) {
        guard let current = session.access?.location else { return }
        do {
            let plan = try JSONDecoder().decode(LibraryLocation.Move.self, from: move.request)
            let parent = try current.parent(for: plan)
            let scoped = plan.parentBookmark != nil && parent.startAccessingSecurityScopedResource()
            defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
            let installed = parent.appendingPathComponent(move.folder)
            let stage = parent.appendingPathComponent(move.staging)
            let url = [installed, stage, parent].first { FileManager.default.fileExists(atPath: $0.path) }
            guard let url else { throw SyncIssue.incompleteMigration }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { problem = "暂时无法查看已复制的文件。请连接目标磁盘并重新授权。" }
    }

    private func relocate(_ plan: LibraryLocation.Move, resuming pending: PendingLibraryMove?) {
        guard let current = session.access else { return }
        perform("正在迁移资料库") {
            guard
                !AppDelegate.windows.allObjects.contains(where: {
                    $0 !== session && $0.access?.location.id == current.location.id
                })
            else {
                throw ContentError("", "请先关闭使用同一资料库的其他窗口，避免迁移打断正在编辑的内容。")
            }
            guard await session.flush(), session.access === current else {
                throw ContentError("", "尚有未保存的修改。请先保存并核对当前资料库。")
            }
            done = 0
            total = 0
            moving = true
            let updated = try await current.location.relocate(current.library, plan: plan, pending: pending) {
                count, size in
                guard count == size || count % max(1, size / 100) == 0 else { return }
                Task { @MainActor in
                    done = count; total = size
                }
            }
            do { try await session.switchTo(updated) } catch {
                throw ContentError("", "新位置已核对并切换。请连接目标磁盘，从资料库列表重新打开。原目录已保留。")
            }
            message = "已切换到新位置。原目录已保留，后续修改只会写入新位置。"
        }
    }
}
