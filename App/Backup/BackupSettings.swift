import StudyStore
import SwiftUI

struct BackupSettings: View {
    private let center = BackupCenter.shared
    @State private var selected = ""
    @State private var showingPassword = false
    @State private var disablingEncryption = false

    private var location: LibraryLocation? {
        center.libraries.first { $0.id == selected } ?? center.libraries.first
    }

    var body: some View {
        Form {
            if let location {
                let id = location.id
                let busy = center.running.contains(id)
                Section {
                    Picker("资料库", selection: Binding(get: { id }, set: { selected = $0 })) {
                        ForEach(center.libraries) { item in Text(item.displayName).tag(item.id) }
                    }.accessibilityIdentifier("backup.library")
                    if let value = center.settings[id] {
                        HStack {
                            Label(value.folder?.name ?? "尚未选择备份位置", systemImage: "folder")
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("选择文件夹…") { center.chooseFolder(id) }
                                .disabled(busy)
                                .accessibilityIdentifier("backup.folder")
                        }
                    }
                } footer: {
                    Text("完整私人备份包含正文、原件、散件、回收站、个人记录和画布。请使用受保护的本机目录或外接磁盘。")
                }

                if let value = center.settings[id] {
                    schedule(location, value).disabled(busy)
                    protection(id, value).disabled(busy)
                }

                Section {
                    HStack {
                        if busy {
                            ProgressView().controlSize(.small).accessibilityLabel("正在处理备份")
                            Button("取消") { center.cancel(id) }
                        } else {
                            Button("立即备份") { center.backup(location, force: true) }
                                .disabled(center.settings[id]?.folder == nil)
                                .accessibilityIdentifier("backup.now")
                            Button("验证备份…") { center.verify(id) }.accessibilityIdentifier("backup.verify")
                        }
                    }
                    if let error = center.issue[id] {
                        Label(error, systemImage: "exclamationmark.triangle").textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("backup.issue")
                    } else if let message = center.message[id] {
                        Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .accessibilityIdentifier("backup.result")
                    }
                } footer: {
                    Text("验证只检查可恢复性。要恢复，请在目标资料库窗口选择“文件”>“恢复私人备份…”，先核对覆盖范围。")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            center.refresh()
            if selected.isEmpty { selected = LibraryLocation.last?.id ?? "" }
        }
    }

    private func schedule(_ location: LibraryLocation, _ value: BackupPreferences) -> some View {
        let id = location.id
        return Section {
            Toggle(
                "自动备份",
                isOn: Binding(
                    get: { value.enabled },
                    set: { enabled in
                        center.update(id) { $0.enabled = enabled }
                        if enabled { center.backup(location, force: false) }
                    })
            )
            .disabled(value.folder == nil)
            .accessibilityIdentifier("backup.enabled")
            Picker(
                "检查频率",
                selection: Binding(
                    get: { value.frequency },
                    set: { choice in
                        center.update(id) { $0.frequency = choice }
                    })
            ) {
                Text("每 6 小时").tag(BackupFrequency.sixHours)
                Text("每日").tag(BackupFrequency.daily)
                Text("每周").tag(BackupFrequency.weekly)
            }
            Stepper(
                "保留最近 \(value.retaining) 份",
                value: Binding(
                    get: { value.retaining },
                    set: { count in
                        center.update(id) { $0.retaining = count }
                    }), in: 1...90)
            LabeledContent("上次成功", value: value.status?.succeeded.formatted() ?? "尚无备份记录")
            LabeledContent("下次检查", value: center.nextCheck(id)?.formatted() ?? "未启用")
        } footer: {
            Text("有变更时才自动备份。错过的检查会在下次打开 ReviewPlan 时补做。仅清理这里生成且未变动的旧副本。")
        }
    }

    private func protection(_ id: String, _ value: BackupPreferences) -> some View {
        Section {
            Toggle(
                "使用口令加密",
                isOn: Binding(
                    get: { value.encrypted },
                    set: { enabled in
                        if enabled { showingPassword = true } else { disablingEncryption = true }
                    })
            )
            .accessibilityIdentifier("backup.encrypt")
            if value.encrypted {
                LabeledContent("口令保管", value: value.useKeychain ? "本机钥匙串" : "仅本次打开期间")
                Button("设置口令…") { showingPassword = true }
            }
        } footer: {
            Text(
                value.encrypted
                    ? "请另行保管口令。换 Mac 恢复时需要原口令，遗失后无法找回。无法解锁时会停止备份。"
                    : "此位置新建的副本未加密。能访问它们的人可以阅读全部资料和个人记录。")
        }
        .sheet(isPresented: $showingPassword) {
            BackupPasswordSheet(remember: value.useKeychain) { password, remember in
                center.setEncryption(id, password: password, keychain: remember)
            }
        }
        .confirmationDialog(
            "停止加密后，新备份将以明文保存。原加密副本仍需要原口令，本机保存的口令将会移除。",
            isPresented: $disablingEncryption, titleVisibility: .visible
        ) {
            Button("停止加密", role: .destructive) { center.setEncryption(id, password: nil, keychain: false) }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct BackupPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var repeatPassword = ""
    @State var remember: Bool
    let apply: (String, Bool) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("设置备份口令").font(.title2.bold())
            Text("口令至少 8 个字符。新口令只用于以后的备份。请妥善保管所有旧口令，遗失后无法恢复。")
                .fixedSize(horizontal: false, vertical: true)
            SecureField("备份口令", text: $password).focused($focused)
            SecureField("再次输入口令", text: $repeatPassword)
            if !repeatPassword.isEmpty && password != repeatPassword {
                Text("两次输入的口令不一致。").foregroundStyle(.secondary)
            }
            Toggle("存入这台 Mac 的钥匙串", isOn: $remember)
            Text("不保存时，重新打开应用后需要再次设置口令。").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("使用口令") {
                    apply(password, remember)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(password.count < 8 || password.utf8.count > 4096 || password != repeatPassword)
            }
        }
        .padding(24).frame(width: 410)
        .onAppear { focused = true }
    }
}
