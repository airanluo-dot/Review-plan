import AppKit
import StudyStore
import SwiftUI

struct SoftwareUpdateCommands: Commands {
    @Environment(\.openSettings) private var openSettings
    private var updater: SoftwareUpdater { .shared }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("关于 ReviewPlan") {
                NSApp.orderFrontStandardAboutPanel(options: [
                    .applicationVersion: updater.version?.displayName ?? "",
                    .version: "",
                ])
            }
            Button(updater.pending ? "查看软件更新" : "检查软件更新") {
                updater.selectedSettings = SoftwareUpdater.settingsTab
                openSettings()
                if !updater.pending { updater.check() }
            }
            .disabled(updater.restartRequested || updater.busy)
        }
    }
}

struct SoftwareUpdateSettings: View {
    let updater: SoftwareUpdater
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                HStack(alignment: .center, spacing: 14) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().frame(width: 54, height: 54).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(updater.heading).font(.headline).accessibilityIdentifier("software.heading")
                        Text(updater.version.map { "已安装 " + $0.displayName } ?? "无法读取本机版本")
                            .foregroundStyle(.secondary).font(.callout)
                        if let previous = updater.lastCheck {
                            Text("上次检查 " + previous.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    if updater.allowsCancellation {
                        Button("取消") { updater.cancel() }.accessibilityIdentifier("software.cancel")
                    } else {
                        Button(updater.action) { updater.primaryAction() }
                            .buttonStyle(.borderedProminent)
                            .disabled(updater.busy)
                            .accessibilityIdentifier("software.action")
                    }
                }
                .padding(.vertical, 5)
                if updater.state == .checking || updater.state == .installing {
                    ProgressView().controlSize(.small).accessibilityLabel(updater.heading)
                }
                if let item = updater.release {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.title).font(.headline)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: item.length, countStyle: .file))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if updater.state == .downloading {
                            ProgressView(value: updater.progress)
                                .accessibilityLabel("下载进度")
                                .accessibilityValue(
                                    updater.progress.formatted(.percent.precision(.fractionLength(0))))
                            Text(updater.progress.formatted(.percent.precision(.fractionLength(0))))
                                .font(.caption.monospacedDigit())
                        }
                        Text(verbatim: item.changes).textSelection(.enabled).fixedSize(
                            horizontal: false, vertical: true)
                        if let page = item.page {
                            Button("查看发布说明") { openURL(page) }.buttonStyle(.link)
                                .accessibilityIdentifier("software.notes")
                        }
                    }
                }
                if let issue = updater.issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .accessibilityIdentifier("software.issue")
                }
            }
            Section {
                Picker("更新渠道", selection: Binding(get: { updater.selection }, set: updater.selectChannel)) {
                    ForEach(SoftwareChannel.allCases, id: \.self) { channel in
                        Text(channel.title).tag(channel)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(updater.busy)
                .accessibilityIdentifier("software.channel")
            }
            Section {
                option(
                    "自动检查", "ReviewPlan 打开时定期检查新版本。", "software.checks",
                    \.checks, { $0.setChecks($1) })
                option(
                    "后台下载", "发现新版本后提前下载安装包。", "software.downloads",
                    \.downloads, { $0.setDownloads($1) }
                )
                .disabled(!updater.preferences.checks)
                option(
                    "闲时安装", "应用退到后台满 5 分钟，且没有编辑或传输任务时，安装更新并在后台重新打开。", "software.idle",
                    \.idleInstallation, { $0.setIdle($1) }
                )
                .disabled(!updater.preferences.downloads)
            } header: {
                Text("自动更新")
            }
        }
        .formStyle(.grouped)
        .disabled(updater.restartRequested)
    }

    private func option(
        _ title: String, _ detail: String, _ identifier: String,
        _ key: KeyPath<UpdatePreferences, Bool>,
        _ change: @escaping (inout UpdatePreferences, Bool) -> Void
    ) -> some View {
        Toggle(
            isOn: Binding(
                get: { updater.preferences[keyPath: key] },
                set: { enabled in
                    var next = updater.preferences
                    change(&next, enabled)
                    updater.setPreferences(next)
                })
        ) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .accessibilityIdentifier(identifier)
        .accessibilityHint(detail)
    }
}

struct UpdateAvailabilityButton: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        let updater = SoftwareUpdater.shared
        if updater.pending {
            Button {
                updater.selectedSettings = SoftwareUpdater.settingsTab
                openSettings()
            } label: {
                Label(
                    updater.ready ? "更新已就绪" : "有新版本可用",
                    systemImage: "arrow.up.circle.fill")
            }
            .buttonStyle(.link)
            .font(.callout)
            .accessibilityIdentifier("software.available")
        }
    }
}
