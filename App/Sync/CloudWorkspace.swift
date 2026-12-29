import AppKit
import StudyStore
import SwiftUI

enum CloudPage: String, CaseIterable, Hashable, Identifiable {
    case status = "同步概览"
    case connect = "连接仓库"
    case inbox = "云端收件箱"
    case conflicts = "解决冲突"
    case history = "版本历史"
    case assets = "附件与空间"
    case downloads = "下载管理"
    case locations = "资料库位置"
    case account = "GitHub 账号"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .status: return "arrow.triangle.2.circlepath"
        case .connect: return "externaldrive.badge.plus"
        case .inbox: return "tray"
        case .conflicts: return "arrow.triangle.branch"
        case .history: return "clock.arrow.circlepath"
        case .assets: return "paperclip"
        case .downloads: return "arrow.down.circle"
        case .locations: return "folder"
        case .account: return "person.crop.circle"
        }
    }
    var identifier: String {
        switch self {
        case .status: "status"
        case .connect: "connect"
        case .inbox: "inbox"
        case .conflicts: "conflicts"
        case .history: "history"
        case .assets: "assets"
        case .downloads: "downloads"
        case .locations: "locations"
        case .account: "account"
        }
    }
}

struct CloudWorkspace: View {
    let session: Session
    @State private var page: CloudPage
    @State private var connectionDrafts = CloudConnectionDrafts()

    init(session: Session, page: CloudPage) {
        self.session = session
        _page = State(initialValue: page)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "arrow.triangle.2.circlepath.icloud").font(.title2)
                    .foregroundStyle(.tint).accessibilityHidden(true)
                Text("GitHub 与同步").font(.headline)
                if let location = session.access?.location {
                    Divider().frame(height: 16)
                    Text(location.displayName).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("完成") { session.panel = nil }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("cloud.close")
            }.padding(.horizontal, 18).frame(height: 52)
            Divider()
            if let model = session.cloud {
                HStack(spacing: 0) {
                    List(selection: $page) {
                        Section("资料库") {
                            row(.status)
                            row(.connect)
                            row(
                                .inbox,
                                count: (model.summary?.inbox.count ?? 0) + (model.summary?.claims.count ?? 0))
                            row(.conflicts, count: model.summary?.conflicts.count ?? 0)
                            row(.history)
                        }
                        Section("管理") {
                            row(.assets)
                            row(.downloads)
                            row(.locations)
                            row(.account)
                        }
                    }.listStyle(.sidebar).frame(width: 182).accessibilityLabel("同步与资料库管理")
                    Divider()
                    VStack(spacing: 0) {
                        detail(model).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .id(session.access?.location.id)
                        if model.busy || model.problem != nil || model.feedback != nil {
                            Divider()
                            statusStrip(model).padding(.horizontal, 18).padding(.vertical, 11)
                        }
                    }
                }
                .task(id: session.access?.location.id) { await model.refresh() }
                .onChange(of: model.binding?.id) { old, new in
                    if old == nil, new != nil, page == .connect { page = .status }
                }
            } else {
                CloudLibraryLocations(session: session) { page = .status }
            }
        }
        .frame(
            minWidth: 820, idealWidth: 920, maxWidth: 1360,
            minHeight: 555, idealHeight: 615, maxHeight: 960)
    }

    private func row(_ page: CloudPage, count: Int = 0) -> some View {
        HStack {
            Label(page.rawValue, systemImage: page.symbol)
            if count > 0 {
                Spacer()
                Text(String(count)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cloud.page." + page.identifier)
        .tag(page)
    }

    @ViewBuilder private func detail(_ model: CloudModel) -> some View {
        switch page {
        case .status:
            CloudOverview(session: session, model: model, page: $page)
        case .connect:
            CloudConnector(session: session, model: model, page: $page, drafts: $connectionDrafts)
        case .assets:
            CloudAssetManager(session: session, model: model)
        case .downloads:
            CloudDownloadSettings(model: model, session: session, navigate: { page = $0 })
        case .account:
            CloudAccountSettings(chooseRepository: { page = .connect }) { _ in CloudCenter.shared.reloadAccount() }
        case .locations:
            CloudLibraryLocations(session: session) { page = .status }
        case .inbox, .conflicts, .history:
            if model.binding == nil {
                ContentUnavailableView {
                    Label(page.rawValue, systemImage: page.symbol)
                } actions: {
                    Button("连接仓库…") { page = .connect }
                }
            } else if page == .conflicts {
                CloudConflictView(session: session, model: model)
            } else if page == .inbox {
                CloudInboxView(session: session, model: model)
            } else {
                CloudHistoryView(session: session, model: model)
            }
        }
    }

    @ViewBuilder private func statusStrip(_ model: CloudModel) -> some View {
        HStack(spacing: 10) {
            if model.busy {
                if let progress = model.progress, let total = progress.total, total > 0 {
                    ProgressView(value: Double(progress.completed), total: Double(total))
                        .frame(width: 104).accessibilityLabel(model.label)
                    Text("\(progress.completed) / \(total)").monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(model.operationTitle ?? model.label).lineLimit(2)
                Spacer()
                Button(model.preparingConnection ? "暂停拉取" : "取消") { model.cancel() }
                    .accessibilityIdentifier("cloud.cancel")
            } else {
                Image(systemName: model.problem == nil ? "info.circle" : "exclamationmark.triangle")
                    .accessibilityHidden(true)
                Text(model.problem ?? model.feedback ?? "").fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer()
                if model.problem != nil, let remedy = model.remedy, remedy != page {
                    Button(remedy.rawValue + "…") { page = remedy }
                        .accessibilityIdentifier("cloud.problem.action")
                }
                Button("关闭提示", systemImage: "xmark") {
                    model.problem = nil; model.feedback = nil; model.remedy = nil
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }.font(.callout)
    }
}

struct CloudSettings: View {
    var body: some View {
        @Bindable var updater = SoftwareUpdater.shared
        TabView(selection: $updater.selectedSettings) {
            Tab("GitHub 与同步", systemImage: "arrow.triangle.2.circlepath.icloud", value: 0) {
                CloudAccountSettings { _ in CloudCenter.shared.reloadAccount() }
            }
            Tab("附件与空间", systemImage: "paperclip", value: 1) {
                CloudDownloadSettings(model: nil)
            }
            Tab("备份与恢复", systemImage: "externaldrive", value: 4) {
                BackupSettings()
            }
            Tab("复习与提醒", systemImage: "bell", value: 5) {
                ReviewReminderSettings()
            }
            Tab("学习模型", systemImage: "sparkles", value: 6) {
                StudyAISettings()
            }
            Tab("软件更新", systemImage: "arrow.triangle.2.circlepath", value: SoftwareUpdater.settingsTab) {
                SoftwareUpdateSettings(updater: updater)
            }
            Tab("开源许可", systemImage: "doc.text", value: 2) {
                DownloadNotices()
            }
        }
        .frame(width: 710, height: 530)
    }
}

struct CloudStatusButton: View {
    let session: Session
    let model: CloudModel
    var body: some View {
        Button {
            session.showCloud(model.phase == .conflict ? .conflicts : .status)
        } label: {
            HStack(spacing: 7) {
                if model.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: model.icon).frame(width: 18).accessibilityHidden(true)
                }
                Text(model.label).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(model.problem != nil || model.phase == .conflict ? Color.primary : Color.secondary)
        .accessibilityIdentifier("cloud.status.button")
        .help(model.problem ?? "查看 GitHub 与同步")
        .padding(.horizontal, 12).padding(.top, 8)
    }
}

extension Session {
    func showCloud(_ page: CloudPage = .status) {
        guard panel == nil else { return }
        if library == nil || sample {
            perform("打开资料库") {
                try await self.switchTo(.personal)
                self.panel = .cloud(page)
            }
        } else {
            panel = .cloud(page)
        }
    }
}
