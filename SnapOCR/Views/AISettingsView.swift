import SwiftUI

struct AISettingsView: View {
    @ObservedObject var store: AIProviderStore
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL: String = ""
    @State private var chatModel: String = ""
    @State private var imageEditModel: String = ""
    @State private var apiKeyInput: String = ""
    @State private var isTesting: Bool = false
    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false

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
                        .foregroundStyle(.secondary)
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
                }

                Section("接口与模型配置") {
                    TextField("Base URL", text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("对话/文本模型", text: $chatModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if store.selectedProvider.supportsImageEditing {
                        TextField("图像编辑模型", text: $imageEditModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Button("恢复该服务商默认配置") {
                        let def = AIProviderConfig.defaultConfig(for: store.selectedProvider)
                        baseURL = def.baseURL
                        chatModel = def.chatModel
                        imageEditModel = def.imageEditModel
                        saveCurrentFields()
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
                            .foregroundStyle(testSucceeded ? .green : .red)
                    }
                }
            }
            .navigationTitle("AI 模型设置")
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

    private func loadFields(for provider: AIProviderKind) {
        let cfg = store.config(for: provider)
        baseURL = cfg.baseURL
        chatModel = cfg.chatModel
        imageEditModel = cfg.imageEditModel
        apiKeyInput = store.apiKey(for: provider)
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
