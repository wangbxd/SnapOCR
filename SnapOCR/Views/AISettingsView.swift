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
    @State private var fetchedImageModels: [String] = []
    @State private var isFetchingModels: Bool = false
    @State private var fetchStatusMessage: String?
    @State private var fetchSucceeded: Bool = false

    @State private var isTesting: Bool = false
    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false
    @State private var showAPIKeyGuide: Bool = false

    private var isCustomProvider: Bool {
        store.selectedProvider == .custom || store.selectedProvider == .wanx
    }

    private var availableChatOptions: [String] {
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
                            fetchedImageModels = []
                            fetchStatusMessage = nil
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
                            Label("实时拉取可用模型列表", systemImage: "arrow.triangle.2.circlepath")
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
                        Picker("文本模型", selection: $chatModel) {
                            ForEach(availableChatOptions, id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }
                    }

                    if store.selectedProvider.supportsImageEditing {
                        if !availableImageOptions.isEmpty {
                            Picker("修图模型", selection: $imageEditModel) {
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
                    Text("模型选择（实时从服务端获取）")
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
        fetchedImageModels = []
        fetchStatusMessage = nil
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
        fetchStatusMessage = nil
        let cfg = store.activeConfig
        let key = store.apiKey(for: cfg.provider)

        Task {
            do {
                let catalog = try await AIServiceClient.fetchAvailableModels(config: cfg, apiKey: key)
                await MainActor.run {
                    fetchedChatModels = catalog.chatModels
                    fetchedImageModels = catalog.imageModels
                    if !catalog.chatModels.contains(chatModel), let firstChat = catalog.chatModels.first {
                        chatModel = firstChat
                    }
                    if cfg.provider.supportsImageEditing,
                       !catalog.imageModels.isEmpty,
                       !catalog.imageModels.contains(imageEditModel),
                       let firstImg = catalog.imageModels.first {
                        imageEditModel = firstImg
                    }
                    saveCurrentFields()
                    fetchSucceeded = true
                    fetchStatusMessage = "已实时拉取 \(catalog.allModels.count) 个可用模型（文本 \(catalog.chatModels.count) / 修图 \(catalog.imageModels.count)）"
                    isFetchingModels = false
                }
            } catch {
                await MainActor.run {
                    fetchSucceeded = false
                    fetchStatusMessage = "实时拉取失败（已保留推荐默认模型）：\(error.localizedDescription)"
                    isFetchingModels = false
                }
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
