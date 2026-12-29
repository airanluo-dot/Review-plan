import Observation
import StudyStore
import SwiftUI

@MainActor @Observable final class StudyModelPreferences {
    static let shared = StudyModelPreferences()
    private let key = "ReviewPlan." + LibraryLocation.profile + ".learning.model.v1"
    private(set) var active: StudyAIConfiguration?

    private init() {
        if let bytes = UserDefaults.standard.data(forKey: key),
            let configuration = try? JSONDecoder().decode(StudyAIConfiguration.self, from: bytes),
            (try? configuration.endpoint()) != nil
        {
            active = configuration
        }
    }

    func save(_ value: StudyAIConfiguration) throws {
        _ = try value.endpoint()
        UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: key)
        active = value
    }

    func disable() {
        UserDefaults.standard.removeObject(forKey: key)
        active = nil
    }
}

struct StudyAISettings: View {
    @State private var configuration = StudyAIConfiguration()
    @State private var secret = ""
    @State private var feedback: String?
    @State private var failure: String?
    @State private var saving = false
    @State private var deleting = false
    @State private var discovery: UUID?
    @State private var choices: [String] = []
    private let model = StudyModelPreferences.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("当前服务") {
                    if let config = model.active, let endpoint = try? config.endpoint() {
                        Text((endpoint.isLocal ? "本机模型 · " : "外部服务 · ") + config.model)
                            .lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("未启用模型").foregroundStyle(.secondary)
                    }
                }
                Text("无需配置即可提取文字、整理要点和检索资料。启用后，在「课堂资料」中选择使用模型。外部请求每次都要先核对发送内容。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("OpenAI 兼容接口") {
                TextField("服务地址", text: $configuration.address, prompt: Text("http://127.0.0.1:1234/v1"))
                    .accessibilityIdentifier("studyAI.address")
                HStack {
                    Button("使用 LM Studio 本机地址") { configuration.address = "http://127.0.0.1:1234/v1" }
                    Spacer()
                    if let endpoint = try? StudyAIEndpoint(configuration.address) {
                        Label(
                            endpoint.isLocal ? "仅回环地址" : "外部服务，每次询问",
                            systemImage: endpoint.isLocal ? "desktopcomputer" : "hand.raised"
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
                TextField("模型标识", text: $configuration.model, prompt: Text("填写服务中已加载的模型名称"))
                    .accessibilityIdentifier("studyAI.model")
                if let endpoint = try? StudyAIEndpoint(configuration.address), endpoint.isLocal {
                    HStack {
                        if discovery != nil {
                            ProgressView().controlSize(.small)
                            Button("取消查询") { discovery = nil }
                        } else {
                            Button("查询本机模型") { discovery = UUID() }
                                .help("读取本机模型列表。不会发送资料或问题。")
                                .accessibilityIdentifier("studyAI.queryLocal")
                        }
                        if !choices.isEmpty {
                            Menu("选择模型（\(choices.count)）") {
                                ForEach(choices, id: \.self) { name in
                                    Button(name) { configuration.model = name }
                                }
                            }.fixedSize()
                        }
                    }
                }
                SecureField("API 密钥", text: $secret, prompt: Text("可选，留空沿用此地址的已存密钥"))
                Button("移除此地址的密钥…", role: .destructive) { deleting = true }
                    .disabled((try? StudyAIEndpoint(configuration.address)) == nil)
                Text("密钥仅存入这台 Mac 的钥匙串，按完整接口地址隔离。更改服务地址会清空尚未保存的密钥输入。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("生成参数") {
                parameter("温度", value: $configuration.temperature, range: 0...2, step: 0.05)
                parameter("Top P", value: $configuration.topP, range: 0.05...1, step: 0.05)
                Stepper(
                    "输出上限　\(configuration.maxTokens) tokens", value: $configuration.maxTokens,
                    in: 128...16_384, step: 128)
                Stepper(
                    "问题与原文上限　\(configuration.contextCharacters) 字符", value: $configuration.contextCharacters,
                    in: 1024...64_000, step: 1024)
                Text("字符数不等于模型的 token 数量。若超出模型上下文，请调低输入上限或缩小资料范围。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let feedback { Text(feedback).foregroundStyle(.secondary).textSelection(.enabled) }
            if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button("停用模型") {
                    model.disable()
                    secret = ""
                    feedback = "已停用。已保存的学习结果和钥匙串项目仍保留。"
                }.disabled(model.active == nil)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("保存设置") { persist() }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("studyAI.save")
            }
        }
        .formStyle(.grouped)
        .disabled(saving)
        .onAppear { configuration = model.active ?? .init() }
        .onChange(of: configuration.address) { _, _ in
            discovery = nil; choices = []; secret = ""; feedback = nil; failure = nil
        }
        .task(id: discovery) {
            if let ticket = discovery { await refresh(ticket) }
        }
        .onDisappear {
            discovery = nil; choices = []; secret = ""
        }
        .confirmationDialog("移除钥匙串中此接口的密钥？", isPresented: $deleting) {
            Button("移除", role: .destructive) { persist(remove: true) }
        } message: {
            Text(configuration.address)
        }
    }

    private func parameter(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double)
        -> some View
    {
        LabeledContent(title) {
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title).frame(maxWidth: 265)
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(2))))
                .monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }

    private func refresh(_ ticket: UUID) async {
        let address = configuration.address
        let typed = secret
        choices = []
        feedback = nil
        failure = nil
        defer { if discovery == ticket { discovery = nil } }
        do {
            let endpoint = try StudyAIEndpoint(address)
            guard endpoint.isLocal else { throw StudyAIError.address }
            let key = try await Task.detached {
                typed.isEmpty ? try StudyAIKeychain.read(endpoint) : typed
            }.value
            try Task.checkCancellation()
            guard discovery == ticket, address == configuration.address else { return }
            let list = try await StudyAIService().localModels(at: endpoint, apiKey: key)
            guard !Task.isCancelled, discovery == ticket, address == configuration.address else { return }
            choices = list
            if list.count == 1, configuration.model.isEmpty { configuration.model = list[0] }
            feedback = list.isEmpty ? "本机服务未列出模型。请先加载模型，或手动填写标识。" : "已读取本机模型列表。请选择并保存。"
        } catch is CancellationError {} catch {
            if discovery == ticket { failure = error.localizedDescription }
        }
    }

    private func persist(remove: Bool = false) {
        guard !saving else { return }
        discovery = nil
        let config = configuration
        let key = secret
        saving = true
        failure = nil
        feedback = nil
        Task {
            defer { saving = false }
            do {
                let endpoint = try remove ? StudyAIEndpoint(config.address) : config.endpoint()
                if remove || !key.isEmpty {
                    try await Task.detached {
                        try StudyAIKeychain.store(remove ? nil : key, for: endpoint)
                    }.value
                }
                if !remove { try model.save(config) }
                secret = ""
                feedback = remove ? "此地址不再保存密钥。" : "设置已保存在这台 Mac。尚未发送任何资料。"
            } catch { failure = error.localizedDescription }
        }
    }
}
