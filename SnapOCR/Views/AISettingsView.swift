import SwiftUI

struct AISettingsView: View {
    @ObservedObject var store: AIProviderStore
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL: String = ""
    @State private var chatModel: String = ""
    @State private var imageEditModel: String = ""
    @State private var apiKeyInput: String = ""
    @State private var showAdvancedCustom: Bool = false
    @State private var isTesting: Bool = false
    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false

    private var isCustomProvider: Bool {
        store.selectedProvider == .custom
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("选择默认 AI 服务商") {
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
                }

                Section {
                    SecureField("粘贴 \(store.selectedProvider.displayName) API Key", text: $apiKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !apiKeyInput.isEmpty {
                        Button("清除当前 API Key", role: .destructive) {
                            apiKeyInput = ""
                            store.setAPIKey("", for: store.selectedProvider)
                        }
                    }
                } header: {
                    Text("API Key（使用 iOS Keychain 加密保存）")
                } footer: {
                    Text(apiKeyGuideText(for: store.selectedProvider))
                }

                if isCustomProvider {
                    Section("自定义接口与模型") {
                        labeledTextField(title: "接口地址", placeholder: "https://api.openai.com/v1", text: $baseURL, isURL: true)
                        labeledTextField(title: "文本模型", placeholder: "例如 gpt-4o-mini", text: $chatModel)
                        labeledTextField(title: "修图模型", placeholder: "例如 gpt-image-1", text: $imageEditModel)
                    }
                } else {
                    Section("自动匹配的官方参数（无需手动修改）") {
                        LabeledContent("接口地址") {
                            Text(baseURL)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        LabeledContent("文本模型") {
                            Text(chatModel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if store.selectedProvider.supportsImageEditing {
                            LabeledContent("修图模型") {
                                Text(imageEditModel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            LabeledContent("修图模型") {
                                Text("暂不支持（请选豆包或 ChatGPT）")
                                    .font(.caption)
                                    .foregroundStyle(Color.orange)
                            }
                        }

                        DisclosureGroup("高级自定义（中转站 / 更换模型名）", isExpanded: $showAdvancedCustom) {
                            labeledTextField(title: "接口地址", placeholder: "Base URL", text: $baseURL, isURL: true)
                            labeledTextField(title: "文本模型", placeholder: "对话模型名称", text: $chatModel)
                            if store.selectedProvider.supportsImageEditing {
                                labeledTextField(title: "修图模型", placeholder: "图像编辑模型名称", text: $imageEditModel)
                            }
                            Button("恢复官方默认参数") {
                                let def = AIProviderConfig.defaultConfig(for: store.selectedProvider)
                                baseURL = def.baseURL
                                chatModel = def.chatModel
                                imageEditModel = def.imageEditModel
                                saveCurrentFields()
                            }
                        }
                    }
                }

                Section {
                    Button {
                        saveCurrentFields()
                        runConnectionTest()
                    } label: {
                        HStack {
                            Text("测试连通性")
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
                        dismiss()
                    }
                }
            }
            .onAppear {
                loadFields(for: store.selectedProvider)
            }
        }
    }

    @ViewBuilder
    private func labeledTextField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        isURL: Bool = false
    ) -> some View {
        HStack {
            Text(title)
                .frame(width: 72, alignment: .leading)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .keyboardType(isURL ? .URL : .default)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
        }
    }

    private func apiKeyGuideText(for provider: AIProviderKind) -> String {
        switch provider {
        case .deepSeek:
            return "在 platform.deepseek.com 创建 API Key（按量计费极便宜，适合文字纠错/翻译/总结，暂不支持图像修图）。"
        case .doubao:
            return "在火山引擎方舟 console.volcengine.com/ark 创建 API Key 并开通 Doubao 与 SeedEdit 模型（国内直连，支持 AI 无痕改字）。"
        case .openAI:
            return "说明：OpenAI 官方将 ChatGPT Plus/Pro 网页会员与 API 计费完全分开，不支持用账号密码在第三方 App 中直接登录，需在 platform.openai.com 获取 API Key 使用。"
        case .custom:
            return "填写任意兼容 OpenAI 接口协议的中转站或自建服务地址与 API Key。"
        }
    }

    private func loadFields(for provider: AIProviderKind) {
        let cfg = store.config(for: provider)
        baseURL = cfg.baseURL
        chatModel = cfg.chatModel
        imageEditModel = cfg.imageEditModel
        apiKeyInput = store.apiKey(for: provider)
        showAdvancedCustom = false
        testResultMessage = nil
    }

    private func saveCurrentFields() {
        let updated = AIProviderConfig(
            provider: store.selectedProvider,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            chatModel: chatModel.trimmingCharacters(in: .whitespacesAndNewlines),
            imageEditModel: imageEditModel.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        store.updateConfig(updated)
        store.setAPIKey(apiKeyInput, for: store.selectedProvider)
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
