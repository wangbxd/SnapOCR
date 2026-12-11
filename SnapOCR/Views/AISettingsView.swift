import SwiftUI

struct AISettingsView: View {
    @ObservedObject var store: AIProviderStore
    var embeddedInTab: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL: String = ""
    @State private var chatModel: String = ""
    @State private var imageEditModel: String = ""
    @State private var apiKeyInput: String = ""

    @State private var fetchedChatModels: [String] = []
    @State private var platformChatCatalog: [String] = []
    @State private var fetchedImageModels: [String] = []
    @State private var hasVerifiedChatCatalog: Bool = false
    @State private var isFetchingModels: Bool = false
    @State private var fetchStatusMessage: String?
    @State private var fetchSucceeded: Bool = false

    @State private var queryModelInput: String = ""
    @State private var isCheckingSingleModel: Bool = false
    @State private var singleModelCheckResult: ModelActivationStatus?

    @State private var isTesting: Bool = false
    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false
    @State private var showAPIKeyGuide: Bool = false

    private var isCustomProvider: Bool {
        store.selectedProvider == .custom || store.selectedProvider == .wanx
    }

    private var availableChatOptions: [String] {
        if hasVerifiedChatCatalog {
            return fetchedChatModels
        }
        var list = fetchedChatModels
        if !chatModel.isEmpty, !list.contains(chatModel) {
            list.insert(chatModel, at: 0)
        }
        let def = store.selectedProvider.defaultChatModel
        if !def.isEmpty, !list.contains(def) {
            list.append(def)
        }
        return list
    }

    private var availableImageOptions: [String] {
        var list = fetchedImageModels
        if !imageEditModel.isEmpty, !list.contains(imageEditModel) {
            list.insert(imageEditModel, at: 0)
        }
        let def = store.selectedProvider.defaultImageEditModel
        if !def.isEmpty, !list.contains(def) {
            list.append(def)
        }
        return list
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("选择 AI 服务商") {
                    Picker("服务商", selection: $store.selectedProvider) {
                        ForEach(AIProviderKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: store.selectedProvider) { newProvider in
                        loadFields(for: newProvider)
                    }

                    Text(store.selectedProvider.capabilitySummary)
                        .font(.caption)
                        .foregroundStyle(store.selectedProvider.supportsImageEditing ? Color.secondary : Color.orange)

                    if isCustomProvider {
                        HStack {
                            Text("接口地址")
                                .foregroundStyle(.secondary)
                            TextField("https://api.openai.com/v1", text: $baseURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                        }
                    } else {
                        LabeledContent("接口地址（自动匹配）") {
                            Text(baseURL)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Section {
                    SecureField("粘贴 \(store.selectedProvider.displayName) API Key", text: $apiKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        showAPIKeyGuide = true
                    } label: {
                        HStack {
                            Image(systemName: "play.rectangle.fill")
                                .foregroundStyle(Color.accentColor)
                            Text("如何获取 API Key？（图文 + 视频教程）")
                                .fontWeight(.medium)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !apiKeyInput.isEmpty {
                        Button("清除当前 API Key", role: .destructive) {
                            apiKeyInput = ""
                            fetchedChatModels = []
                            platformChatCatalog = []
                            fetchedImageModels = []
                            hasVerifiedChatCatalog = false
                            fetchStatusMessage = nil
                            singleModelCheckResult = nil
                            store.setAPIKey("", for: store.selectedProvider)
                        }
                    }
                } header: {
                    Text("API Key（iOS Keychain 本地加密保存）")
                } footer: {
                    if store.selectedProvider == .openAI {
                        Text("说明：OpenAI 官方将 ChatGPT Plus/Pro 会员与 API 计费体系完全分开，无法用账号密码直接登录，请点击上方教程查看 API Key 获取步骤。")
                    } else {
                        Text("填入 API Key 后点击下方「实时拉取可用模型」，App 会自动联网获取你账号下可用的模型列表。")
                    }
                }

                Section {
                    Button {
                        saveCurrentFields()
                        fetchLiveModels()
                    } label: {
                        HStack {
                            Label("检测并拉取已开通模型", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if isFetchingModels {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isFetchingModels || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let status = fetchStatusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(fetchSucceeded ? Color.green : Color.orange)
                    }

                    if !availableChatOptions.isEmpty {
                        Picker("已开通文本模型", selection: $chatModel) {
                            ForEach(availableChatOptions, id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }
                    } else if hasVerifiedChatCatalog {
                        Text("当前账号暂未检测到已开通的文本模型，请前往服务商控制台开通后再点刷新，或在下方单独查询。")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }

                    if store.selectedProvider.supportsImageEditing {
                        if !availableImageOptions.isEmpty {
                            Picker("修图模型（按次计费不自动盲测）", selection: $imageEditModel) {
                                ForEach(availableImageOptions, id: \.self) { model in
                                    Text(model).tag(model)
                                }
                            }
                        }
                    } else {
                        LabeledContent("修图模型") {
                            Text("请选择支持图像编辑的服务商")
                                .font(.caption)
                                .foregroundStyle(Color.orange)
                        }
                    }
                } header: {
                    Text("模型选择（仅展示已开通文本模型）")
                }

                Section {
                    HStack(spacing: 8) {
                        TextField("输入模型 ID 或接入点（如 ep-...）", text: $queryModelInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !platformChatCatalog.isEmpty {
                            Menu {
                                ForEach(platformChatCatalog, id: \.self) { candidate in
                                    Button(candidate) {
                                        queryModelInput = candidate
                                        singleModelCheckResult = nil
                                    }
                                }
                            } label: {
                                Label("选填", systemImage: "list.bullet")
                                    .font(.caption)
                            }
                        }
                    }

                    Button {
                        saveCurrentFields()
                        checkSingleModel()
                    } label: {
                        HStack {
                            Label("查询该模型是否已开通", systemImage: "magnifyingglass.circle")
                            Spacer()
                            if isCheckingSingleModel {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(
                        isCheckingSingleModel ||
                        apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        queryModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )

                    if let result = singleModelCheckResult {
                        switch result {
                        case .activated:
                            VStack(alignment: .leading, spacing: 8) {
                                Text("已开通：当前账号可正常调用「\(queryModelInput.trimmingCharacters(in: .whitespacesAndNewlines))」")
                                    .font(.caption)
                                    .foregroundStyle(Color.green)
                                Button("设为当前文本模型") {
                                    let target = queryModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !fetchedChatModels.contains(target) {
                                        fetchedChatModels.insert(target, at: 0)
                                    }
                                    chatModel = target
                                    saveCurrentFields()
                                }
                                .font(.caption)
                                .buttonStyle(.borderedProminent)
                            }
                        case .notActivated(let msg):
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(Color.orange)
                        case .failed(let msg):
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(Color.red)
                        }
                    }
                } header: {
                    Text("单独查询指定模型开通状态")
                } footer: {
                    Text("可手动输入任意模型 ID，或点击「选填」从平台目录中挑选后单独查询当前账号是否已开通。")
                }

                Section {
                    Button {
                        saveCurrentFields()
                        runConnectionTest()
                    } label: {
                        HStack {
                            Text("测试对话连通性")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let message = testResultMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(testSucceeded ? Color.green : Color.red)
                    }
                }
            }
            .navigationTitle("AI 模型配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveCurrentFields()
                        if !embeddedInTab {
                            dismiss()
                        }
                    }
                }
            }
            .sheet(isPresented: $showAPIKeyGuide) {
                APIKeyGuideView(initialProvider: store.selectedProvider)
            }
            .onAppear {
                loadFields(for: store.selectedProvider)
                if !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fetchLiveModels()
                }
            }
        }
    }

    private func loadFields(for provider: AIProviderKind) {
        let cfg = store.config(for: provider)
        baseURL = (provider == .custom || provider == .wanx) ? cfg.baseURL : provider.defaultBaseURL
        chatModel = cfg.chatModel
        imageEditModel = cfg.imageEditModel
        apiKeyInput = store.apiKey(for: provider)
        fetchedChatModels = []
        platformChatCatalog = []
        fetchedImageModels = []
        hasVerifiedChatCatalog = false
        fetchStatusMessage = nil
        singleModelCheckResult = nil
        testResultMessage = nil
    }

    private func saveCurrentFields() {
        let effectiveURL = isCustomProvider
            ? baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            : store.selectedProvider.defaultBaseURL
        let updated = AIProviderConfig(
            provider: store.selectedProvider,
            baseURL: effectiveURL,
            chatModel: chatModel.trimmingCharacters(in: .whitespacesAndNewlines),
            imageEditModel: imageEditModel.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        store.updateConfig(updated)
        store.setAPIKey(apiKeyInput, for: store.selectedProvider)
    }

    private func fetchLiveModels() {
        isFetchingModels = true
        fetchStatusMessage = "正在拉取平台目录并筛选当前账号已开通的文本模型…"
        let cfg = store.activeConfig
        let key = store.apiKey(for: cfg.provider)

        Task {
            do {
                let catalog = try await AIServiceClient.fetchAvailableModels(config: cfg, apiKey: key)
                let activatedChat: [String]
                if cfg.provider == .wanx {
                    activatedChat = catalog.chatModels
                } else {
                    activatedChat = await AIServiceClient.probeActivatedChatModels(
                        candidates: catalog.chatModels,
                        config: cfg,
                        apiKey: key
                    )
                }

                await MainActor.run {
                    platformChatCatalog = catalog.chatModels
                    fetchedChatModels = activatedChat
                    fetchedImageModels = catalog.imageModels
                    hasVerifiedChatCatalog = true

                    if !activatedChat.isEmpty {
                        if !activatedChat.contains(chatModel), let firstChat = activatedChat.first {
                            chatModel = firstChat
                        }
                    }
                    if cfg.provider.supportsImageEditing,
                       !catalog.imageModels.isEmpty,
                       !catalog.imageModels.contains(imageEditModel),
                       let firstImg = catalog.imageModels.first {
                        imageEditModel = firstImg
                    }
                    saveCurrentFields()
                    fetchSucceeded = !activatedChat.isEmpty
                    if activatedChat.isEmpty {
                        fetchStatusMessage = "平台共 \(catalog.chatModels.count) 个文本模型，当前账号尚未开通任何文本模型（修图目录 \(catalog.imageModels.count) 个）。"
                    } else {
                        fetchStatusMessage = "已筛选出 \(activatedChat.count) 个当前账号已开通的文本模型（共排查 \(catalog.chatModels.count) 个；修图目录 \(catalog.imageModels.count) 个）。"
                    }
                    isFetchingModels = false
                }
            } catch {
                await MainActor.run {
                    fetchSucceeded = false
                    fetchStatusMessage = "拉取失败（已保留推荐默认模型）：\(error.localizedDescription)"
                    isFetchingModels = false
                }
            }
        }
    }

    private func checkSingleModel() {
        let target = queryModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        isCheckingSingleModel = true
        singleModelCheckResult = nil
        let cfg = store.activeConfig
        let key = store.apiKey(for: cfg.provider)

        Task {
            let status = await AIServiceClient.checkTextModelActivation(model: target, config: cfg, apiKey: key)
            await MainActor.run {
                singleModelCheckResult = status
                isCheckingSingleModel = false
            }
        }
    }

    private func runConnectionTest() {
        isTesting = true
        testResultMessage = nil
        let cfg = store.activeConfig
        let key = store.apiKey(for: cfg.provider)

        Task {
            do {
                let msg = try await AIServiceClient.testConnection(config: cfg, apiKey: key)
                await MainActor.run {
                    testSucceeded = true
                    testResultMessage = msg
                    isTesting = false
                }
            } catch {
                await MainActor.run {
                    testSucceeded = false
                    testResultMessage = error.localizedDescription
                    isTesting = false
                }
            }
        }
    }
}
