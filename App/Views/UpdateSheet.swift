import StudyCore
import StudyStore
import SwiftUI

struct UpdateSheet: View {
    let session: Session
    let plan: UpdatePlan
    @State private var choices = [String: Resolution]()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(plan.isCurrent ? "资料已是最新版本" : "检查资料更新").font(.title2.bold())
            HStack {
                ForEach(Difference.allCases, id: \.self) { kind in
                    Text("\(kind.rawValue) \(plan.items.filter { $0.kind == kind }.count)")
                        .foregroundStyle(
                            kind == .conflict && !plan.conflicts.isEmpty ? Color.orange : Color.primary)
                }
            }.font(.headline)
            if plan.source.hasPrefix("github:") {
                Text(plan.source).textSelection(.enabled).lineLimit(2)
            }
            Text(
                "版本　\(plan.previousRevision.map { String($0.prefix(10)) } ?? "首次导入") → \(plan.revision.prefix(10))"
            )
            .font(.caption.monospaced()).foregroundStyle(.secondary)
            if !plan.items.isEmpty {
                List(plan.items) { item in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(item.kind.rawValue).font(.callout.bold())
                                .foregroundStyle(item.kind == .conflict ? Color.orange : Color.secondary)
                            Text(item.label).textSelection(.enabled)
                        }
                        if let old = item.oldPath, old != item.newPath, item.newPath != nil {
                            Text("原位置　\(old)").foregroundStyle(.secondary)
                        }
                        if item.kind == .conflict { conflict(item) }
                    }.padding(.vertical, 4)
                }
            } else {
                Spacer()
            }
            if !plan.conflicts.isEmpty {
                Text("双方文件均保留在本机或恢复点。若无法确认身份，请取消并核对原件。")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(plan.isCurrent ? "完成" : "取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                if !plan.isCurrent {
                    Button("应用更新") { session.confirm(plan, choices: choices) }
                        .disabled(choices.count != plan.conflicts.count)
                        .keyboardShortcut(.defaultAction).accessibilityIdentifier("update.apply")
                }
            }
        }
        .padding(22).frame(minWidth: 550, idealWidth: 670, minHeight: 410, idealHeight: 540)
    }

    private func conflict(_ item: UpdateItem) -> some View {
        VStack(alignment: .leading) {
            HStack(alignment: .top) {
                version("本地", text: item.localText, path: item.oldPath)
                version("传入", text: item.incomingText, path: item.newPath)
            }
            Picker(
                "使用版本", selection: Binding<Resolution?>(get: { choices[item.id] }, set: { choices[item.id] = $0 })
            ) {
                Text("请选择").tag(Optional<Resolution>.none)
                ForEach(Resolution.allCases, id: \.self) { option in Text(option.rawValue).tag(Optional(option)) }
            }.fixedSize()
        }
    }

    private func version(_ title: String, text: String?, path: String?) -> some View {
        VStack(alignment: .leading) {
            Text(title).fontWeight(.medium)
            ScrollView { Text(text ?? (path == nil ? "已删除" : "二进制附件")).textSelection(.enabled).font(.caption) }
                .frame(maxWidth: .infinity, minHeight: 110, maxHeight: 160)
        }
    }
}

struct GitHubSheet: View {
    let session: Session
    @State private var repository = ""
    @State private var ref = "main"
    @State private var path = "content"
    private var preferencesKey: String { "GitHubSource." + (session.access?.location.id ?? "Personal") }
    @State private var token = ""
    @State private var save = false
    @State private var useStored = true
    @State private var worker: Task<Void, Never>?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("检查 GitHub 更新").font(.title2.bold())
            Text("只读取指定目录。检查完成后可核对差异，再决定是否应用。")
                .foregroundStyle(.secondary)
            Form {
                TextField("仓库", text: $repository, prompt: Text("所有者/仓库名"))
                TextField("分支或提交", text: $ref)
                TextField("资料目录", text: $path)
                SecureField("只读令牌", text: $token, prompt: Text("公开仓库可留空"))
                if token.isEmpty {
                    Toggle("使用此来源已存的钥匙串凭据", isOn: $useStored)
                    Button("删除此来源的钥匙串凭据…") { removeToken() }
                } else {
                    Toggle("校验成功后存入系统钥匙串", isOn: $save)
                }
            }.disabled(worker != nil)
            if let message { Text(message).textSelection(.enabled).foregroundStyle(.secondary) }
            HStack {
                if worker != nil { ProgressView().controlSize(.small); Text("正在检查…") }
                Spacer()
                Button("取消") {
                    worker?.cancel(); session.panel = nil
                }.keyboardShortcut(.cancelAction)
                Button("检查更新") { check() }.keyboardShortcut(.defaultAction)
                    .disabled(worker != nil || repository.isEmpty)
            }
        }
        .onAppear {
            if let data = UserDefaults.standard.data(forKey: preferencesKey),
                let last = try? JSONDecoder().decode(GitHubSource.self, from: data)
            {
                repository = last.repository
                ref = last.ref
                path = last.path
            }
        }
        .onDisappear { worker?.cancel() }
        .onChange(of: repository) { _, _ in token = "" }
        .onChange(of: ref) { _, _ in token = "" }
        .onChange(of: path) { _, _ in token = "" }
        .padding(24).frame(width: 480)
    }

    private func removeToken() {
        worker = Task {
            defer { worker = nil }
            do {
                let source = try GitHubSource(repository: repository, ref: ref, path: path)
                try await Task.detached { try GitHubKeychain.save(nil, for: source) }.value
                message = "已移除这项凭据。"
            } catch { message = error.localizedDescription }
        }
    }

    private func check() {
        guard let library = session.library else { return }
        message = nil
        worker = Task {
            defer { worker = nil }
            do {
                let source = try GitHubSource(repository: repository, ref: ref, path: path)
                var secret: String? = token.isEmpty ? nil : token
                if secret == nil && useStored {
                    secret = try await Task.detached { try GitHubKeychain.read(source) }.value
                }
                try Task.checkCancellation()
                let result = try await GitHubClient().download(source, token: secret)
                let plan = try await library.check(
                    files: result.files, source: source.key, revision: result.revision)
                try Task.checkCancellation()
                if save && !token.isEmpty, let secret {
                    try await Task.detached { try GitHubKeychain.save(secret, for: source) }.value
                }
                try Task.checkCancellation()
                token = ""
                UserDefaults.standard.set(try JSONEncoder().encode(source), forKey: preferencesKey)
                session.panel = .update(plan)
            } catch is CancellationError {} catch { message = error.localizedDescription }
        }
    }
}
