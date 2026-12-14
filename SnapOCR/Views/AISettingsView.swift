import SwiftUI

enum AISettingsModule: String, CaseIterable, Identifiable {
    case connection = "服务商与密钥"
    case models = "模型选择"
    case balance = "余额与账单"
    case diagnostics = "连通性诊断"

    var id: Self { self }

    var icon: String {
        switch self {
        case .connection: "key"
        case .models: "square.stack.3d.up"
        case .balance: "creditcard"
        case .diagnostics: "waveform.path.ecg"
        }
    }

    var accent: Color {
        switch self {
        case .connection: .indigo
        case .models: .blue
        case .balance: .teal
        case .diagnostics: .orange
        }
    }
}

struct AICenterView: View {
    @ObservedObject var store: AIProviderStore
    var showDoneButton: Bool = false
    @Environment(\.dismiss) private var dismiss
    @State private var module: AISettingsModule?
    @State private var showFullSettings = false
    @State private var showAPIKeyGuide = false
    @State private var quickBalance: AIAccountBalance?
    @State private var isLoadingBalance = false
    @State private var balanceError: String?
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 148

    private var config: AIProviderConfig { store.activeConfig }
    private var hasKey: Bool { !store.apiKey(for: store.selectedProvider).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var formattedQuickBalance: String? {
        guard let quickBalance, !quickBalance.balanceInfos.isEmpty else { return nil }
        return quickBalance.balanceInfos.map { "\($0.totalBalance) \($0.currency)" }.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    providerSwitcherBar
                    activeProviderHeroCard

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 12)], spacing: 12) {
                        ForEach(AISettingsModule.allCases) { item in
                            Button {
                                module = item
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Image(systemName: item.icon)
                                            .font(.headline)
                                            .foregroundStyle(item.accent)
                                            .padding(9)
                                            .background(item.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(item.rawValue)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(detail(for: item))
                                        .font(.caption)
                                        .foregroundStyle(detailColor(for: item))
                                        .lineLimit(3)
                                        .multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, minHeight: cardWidth * 0.84, alignment: .topLeading)
                                .padding(13)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    quickActionsSection
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("AI 中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showDoneButton {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
            }
            .task(id: "\(store.selectedProvider.rawValue)-\(hasKey)") {
                await loadQuickBalanceIfSupported()
            }
        }
        .sheet(item: $module) { item in
            AISettingsView(store: store, module: item)
                .onDisappear {
                    Task { await loadQuickBalanceIfSupported() }
                }
        }
        .sheet(isPresented: $showFullSettings) {
            AISettingsView(store: store)
                .onDisappear {
                    Task { await loadQuickBalanceIfSupported() }
                }
        }
        .sheet(isPresented: $showAPIKeyGuide) {
            APIKeyGuideView(initialProvider: store.selectedProvider)
        }
    }

    private var providerSwitcherBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AIProviderKind.allCases) { kind in
                    let selected = store.selectedProvider == kind
                    let configured = !store.apiKey(for: kind).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        store.selectedProvider = kind
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(configured ? Color.green : Color.secondary.opacity(0.35))
                                .frame(width: 7, height: 7)
                            Text(shortName(for: kind))
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(
                            Capsule().fill(selected ? Color.indigo : Color(.secondarySystemGroupedBackground))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var activeProviderHeroCard: some View {
        Button {
            module = .connection
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    Label("当前服务商", systemImage: "sparkles")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.85))
                    Spacer()
                    Label(hasKey ? "已就绪" : "待配置",
                          systemImage: hasKey ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.18), in: Capsule())
                }

                Text(store.selectedProvider.displayName)
                    .font(.title2.bold())

                HStack(spacing: 8) {
                    if !config.chatModel.isEmpty {
                        Label(config.chatModel, systemImage: "text.bubble")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.15), in: Capsule())
                    }
                    if store.selectedProvider.supportsImageEditing, !config.imageEditModel.isEmpty {
                        Label(config.imageEditModel, systemImage: "wand.and.stars")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.15), in: Capsule())
                    }
                }

                if store.selectedProvider == .deepSeek && hasKey {
                    HStack(spacing: 6) {
                        Image(systemName: "creditcard.fill")
                            .font(.caption)
                        if isLoadingBalance {
                            Text("正在获取账户余额…")
                                .font(.caption)
                        } else if let text = formattedQuickBalance {
                            Text("可用余额：\(text)")
                                .font(.caption.weight(.semibold))
                            if quickBalance?.isAvailable == false {
                                Text("· 余额不足")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.yellow)
                            }
                        } else if balanceError != nil {
                            Text("点「余额与账单」刷新余额")
                                .font(.caption)
                        }
                    }
                    .foregroundStyle(Color.white.opacity(0.92))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .foregroundStyle(Color.white)
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.21, green: 0.22, blue: 0.62),
                                                  Color(red: 0.34, green: 0.27, blue: 0.78)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .buttonStyle(.plain)
    }

    private var quickActionsSection: some View {
        VStack(spacing: 10) {
            Button {
                showAPIKeyGuide = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("API Key 获取教程")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("内置 4 平台图文与离线视频指引")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                showFullSettings = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.title3)
                        .foregroundStyle(Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("完整配置列表")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("在一页内查看并编辑全部参数")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func shortName(for kind: AIProviderKind) -> String {
        switch kind {
        case .deepSeek: return "DeepSeek"
        case .doubao: return "豆包"
        case .openAI: return "ChatGPT"
        case .wanx: return "通义百炼"
        case .custom: return "自定义"
        }
    }

    private func detail(for module: AISettingsModule) -> String {
        switch module {
        case .connection:
            return hasKey ? "已保存密钥 · 点此修改地址或密钥" : "尚未配置 API Key"
        case .models:
            return config.imageEditModel.isEmpty ? config.chatModel : "\(config.chatModel)\n\(config.imageEditModel)"
        case .balance:
            if store.selectedProvider == .deepSeek {
                if !hasKey { return "配置密钥后可实时查余额" }
                if isLoadingBalance { return "正在查询账户余额…" }
                if let text = formattedQuickBalance {
                    return quickBalance?.isAvailable == false ? "\(text)（余额不足）" : "余额：\(text)"
                }
                return "点击查询 DeepSeek 余额"
            }
            return store.selectedProvider.billingURL != nil ? "打开官方账单查看余额" : "在服务商控制台查询余额"
        case .diagnostics:
            return "单模型开通查询与全链路测试"
        }
    }

    private func detailColor(for module: AISettingsModule) -> Color {
        if module == .balance, store.selectedProvider == .deepSeek, quickBalance?.isAvailable == false {
            return Color.orange
        }
        return Color.secondary
    }

    @MainActor
    private func loadQuickBalanceIfSupported() async {
        quickBalance = nil
        balanceError = nil
        guard store.selectedProvider == .deepSeek else { return }
        let key = store.apiKey(for: .deepSeek).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        isLoadingBalance = true
        defer { isLoadingBalance = false }
        do {
            let result = try await AIServiceClient.fetchDeepSeekBalance(apiKey: key)
            try Task.checkCancellation()
            quickBalance = result
        } catch {
            guard !Task.isCancelled else { return }
            balanceError = error.localizedDescription
        }
    }
}

struct AISettingsView: View {
    @ObservedObject var store: AIProviderStore
    var module: AISettingsModule? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL: String = ""
    @State private var chatModel: String = ""
    @State private var imageEditModel: String = ""
    @State private var apiKeyInput: String = ""

    @State private var fetchedChatModels: [String] = []
    @State private var platformChatCatalog: [String] = []
    @State private var categorizedPlatformModels: [ModelCategory: [String]] = [:]
    @State private var fetchedImageModels: [String] = []
    @State private var hasVerifiedChatCatalog: Bool = false
    @State private var isFetchingModels: Bool = false
    @State private var probeProgress: Double? = nil
    @State private var probeProgressTitle: String = "正在拉取平台模型目录…"
    @State private var fetchStatusMessage: String?
    @State private var fetchSucceeded: Bool = false

    @State private var queryModelInput: String = ""
    @State private var modelFilterText: String = ""
    @State private var showOlderModels: Bool = false
    @State private var isCheckingSingleModel: Bool = false
    @State private var singleModelCheckResult: ModelActivationStatus?

    @State private var isTesting: Bool = false
    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false
    @State private var showAPIKeyGuide: Bool = false
    @State private var balance: AIAccountBalance?
    @State private var balanceError: String?
    @State private var balanceTask: Task<Void, Never>?

    private func includes(_ section: AISettingsModule) -> Bool { module == nil || module == section }

    private var allowsCustomAddress: Bool {
        store.selectedProvider == .custom || store.selectedProvider == .wanx
    }

    private func filterModels(_ raw: [String], current: String) -> [String] {
        let query = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [String]
        if !query.isEmpty {
            filtered = raw.filter { $0.lowercased().contains(query) }
        } else if showOlderModels {
            filtered = raw
        } else {
            let modern = raw.filter { !ModelCategory.isOlderSnapshot($0) || $0 == current }
            filtered = modern.isEmpty ? raw : modern
        }
        var result = filtered
        if !current.isEmpty, query.isEmpty, !result.contains(current), raw.contains(current) {
            result.insert(current, at: 0)
        }
        return result
    }

    private var availableChatOptions: [String] {
        let base: [String]
        if hasVerifiedChatCatalog {
            base = fetchedChatModels
        } else {
            var list = fetchedChatModels
            if !chatModel.isEmpty, !list.contains(chatModel) {
                list.insert(chatModel, at: 0)
            }
            let def = store.selectedProvider.defaultChatModel
            if !def.isEmpty, !list.contains(def) {
                list.append(def)
            }
            base = list
        }
        return filterModels(base, current: chatModel)
    }

    private var availableImageOptions: [String] {
        ImageModelChoices.recent(fetchedImageModels, for: store.selectedProvider,
                                 retaining: [imageEditModel, store.selectedProvider.defaultImageEditModel])
    }

    var body: some View {
        NavigationStack {
            Form {
                if module != .connection && module != nil {
                    Section {
                        Picker("服务商", selection: $store.selectedProvider) {
                            ForEach(AIProviderKind.allCases) { Text($0.displayName).tag($0) }
                        }
                    }
                }
                if includes(.connection) {
                Section("选择 AI 服务商") {
                    Picker("服务商", selection: $store.selectedProvider) {
                        ForEach(AIProviderKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }

                    Text(store.selectedProvider.capabilitySummary)
                        .font(.caption)
                        .foregroundStyle(store.selectedProvider.supportsImageEditing ? Color.secondary : Color.orange)

                    if allowsCustomAddress {
                        HStack {
                            Text("接口地址")
                                .foregroundStyle(.secondary)
                            TextField(store.selectedProvider.defaultBaseURL, text: $baseURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                        }
                        if store.selectedProvider == .wanx {
                            Text("可填百炼控制台中与密钥同地域、同工作空间的 OpenAI 兼容地址。")
                                .font(.caption).foregroundStyle(.secondary)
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
                            categorizedPlatformModels = [:]
                            fetchedImageModels = []
                            hasVerifiedChatCatalog = false
                            probeProgress = nil
                            fetchStatusMessage = nil
                            singleModelCheckResult = nil
                            store.setAPIKey("", for: store.selectedProvider)
                        }
                    }
                } header: {
                    Text("API Key（iOS Keychain 本地加密保存）")
                } footer: {
                    if store.selectedProvider == .openAI {
                        Text("SnapOCR 使用 OpenAI API Key。ChatGPT Plus／Pro 的订阅与 API 独立计费。符合条件的 Pro 用户可领取 API 额度至关联的 API 组织，再使用该组织下的项目密钥。")
                    } else {
                        Text("保存密钥后，可在「模型选择」中拉取服务商目录。")
                    }
                }

                }
                if includes(.balance) { balanceSection }
                if includes(.models) {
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

                    if isFetchingModels {
                        AIProgressBarView(
                            title: probeProgressTitle,
                            estimatedSeconds: 12,
                            explicitProgress: probeProgress
                        )
                    }

                    if let status = fetchStatusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(fetchSucceeded ? Color.green : Color.orange)
                    }

                    if !fetchedChatModels.isEmpty || !fetchedImageModels.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                            TextField("搜索模型（输入关键词可查老版本）", text: $modelFilterText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                            if !modelFilterText.isEmpty {
                                Button {
                                    modelFilterText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Toggle("显示历史日期版本（默认仅展示最新）", isOn: $showOlderModels)
                            .font(.caption)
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
                    Text("模型选择（仅展示已开通文本模型）")
                }

                }
                if includes(.diagnostics) {
                Section {
                    HStack(spacing: 8) {
                        TextField("输入模型 ID 或接入点（如 ep-...）", text: $queryModelInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !categorizedPlatformModels.values.allSatisfy(\.isEmpty) {
                            Menu {
                                ForEach(ModelCategory.allCases) { category in
                                    let items = categorizedPlatformModels[category] ?? []
                                    if !items.isEmpty {
                                        Menu("\(category.rawValue) (\(items.count))") {
                                            ForEach(items, id: \.self) { candidate in
                                                Button(candidate) {
                                                    queryModelInput = candidate
                                                    singleModelCheckResult = nil
                                                }
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Label("分类选填", systemImage: "line.3.horizontal.decrease.circle")
                                    .font(.caption)
                            }
                        }
                    }

                    if !queryModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let cat = ModelCategory.classify(queryModelInput.trimmingCharacters(in: .whitespacesAndNewlines))
                        LabeledContent("模型分类") {
                            Text(cat.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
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

                    if isCheckingSingleModel {
                        AIProgressBarView(title: "正在检测模型开通状态…", estimatedSeconds: 6)
                    }

                    if let result = singleModelCheckResult {
                        switch result {
                        case .activated:
                            VStack(alignment: .leading, spacing: 8) {
                                let target = queryModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                let cat = ModelCategory.classify(target)
                                Text("已开通：当前账号可正常调用「\(target)」（\(cat.rawValue)）")
                                    .font(.caption)
                                    .foregroundStyle(Color.green)
                                if cat == .image {
                                    Button("设为当前修图模型") {
                                        if !fetchedImageModels.contains(target) {
                                            fetchedImageModels.insert(target, at: 0)
                                        }
                                        imageEditModel = target
                                        saveCurrentFields()
                                    }
                                    .font(.caption)
                                    .buttonStyle(.borderedProminent)
                                } else if cat == .language || cat == .vision {
                                    Button("设为当前文本模型") {
                                        if !fetchedChatModels.contains(target) {
                                            fetchedChatModels.insert(target, at: 0)
                                        }
                                        chatModel = target
                                        saveCurrentFields()
                                    }
                                    .font(.caption)
                                    .buttonStyle(.borderedProminent)
                                }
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
                            Text("全面测试当前配置连通性（文本 + 修图）")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if isTesting {
                        AIProgressBarView(title: "正在测试与 \(store.selectedProvider.displayName) 的连通性…", estimatedSeconds: 6)
                    }

                    if let message = testResultMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(testSucceeded ? Color.green : Color.red)
                    }
                }
            }
            }
            .navigationTitle(module?.rawValue ?? "AI 模型配置")
            .scrollDismissesKeyboard(.interactively)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("确认") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(module == .balance || module == .diagnostics ? "完成" : "保存") {
                        if module != .balance && module != .diagnostics { saveCurrentFields() }
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showAPIKeyGuide) {
                APIKeyGuideView(initialProvider: store.selectedProvider)
            }
            .onAppear {
                loadFields(for: store.selectedProvider)
                if includes(.balance), store.selectedProvider == .deepSeek {
                    refreshBalance()
                }
            }
            .onChange(of: store.selectedProvider) { _, provider in
                loadFields(for: provider)
                if includes(.balance), provider == .deepSeek {
                    refreshBalance()
                }
            }
            .onDisappear { balanceTask?.cancel() }
        }
    }

    private var balanceSection: some View {
        Section("API 账户") {
            if store.selectedProvider == .deepSeek {
                Button {
                    refreshBalance()
                } label: {
                    Label("查询 DeepSeek 余额", systemImage: "arrow.clockwise")
                }
                .disabled(balanceTask != nil || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if balanceTask != nil { ProgressView("查询中…") }
                if let balance {
                    ForEach(balance.balanceInfos, id: \.currency) { item in
                        LabeledContent(item.currency, value: item.totalBalance)
                    }
                    if !balance.isAvailable { Text("DeepSeek 提示余额不足，API 当前不可用。").foregroundStyle(.orange) }
                }
                if let balanceError { Text(balanceError).font(.footnote).foregroundStyle(.red) }
            } else {
                Text(store.selectedProvider == .custom
                     ? "余额请在自定义服务商的控制台查询。"
                     : "此服务商的余额由独立账单账户管理，请在官方控制台查看。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let url = store.selectedProvider.billingURL {
                Link(destination: url) { Label("打开服务商账单", systemImage: "arrow.up.right.square") }
            }
        }
    }

    @MainActor
    private func refreshBalance() {
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard balanceTask == nil, !key.isEmpty else { return }
        balanceError = nil
        balance = nil
        balanceTask = Task {
            defer { if !Task.isCancelled { balanceTask = nil } }
            do {
                let result = try await AIServiceClient.fetchDeepSeekBalance(apiKey: key)
                try Task.checkCancellation()
                balance = result
            } catch {
                guard !Task.isCancelled else { return }
                balanceError = error.localizedDescription
            }
        }
    }

    private func loadFields(for provider: AIProviderKind) {
        let cfg = store.config(for: provider)
        baseURL = (provider == .custom || provider == .wanx) ? cfg.baseURL : provider.defaultBaseURL
        balanceTask?.cancel()
        balanceTask = nil
        balance = nil
        balanceError = nil
        chatModel = cfg.chatModel
        imageEditModel = cfg.imageEditModel
        apiKeyInput = store.apiKey(for: provider)
        fetchedChatModels = []
        platformChatCatalog = []
        categorizedPlatformModels = [:]
        fetchedImageModels = []
        hasVerifiedChatCatalog = false
        probeProgress = nil
        fetchStatusMessage = nil
        singleModelCheckResult = nil
        testResultMessage = nil
    }

    private func saveCurrentFields() {
        var address = baseURL.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
        if store.selectedProvider == .wanx, !address.isEmpty, !address.hasSuffix("/compatible-mode/v1") {
            if address.hasSuffix("/api/v1") { address.removeLast("/api/v1".count) }
            address += "/compatible-mode/v1"
        }
        let effectiveURL = allowsCustomAddress && !address.isEmpty ? address : store.selectedProvider.defaultBaseURL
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
        probeProgress = 0.05
        probeProgressTitle = "正在拉取平台全量模型目录…"
        fetchStatusMessage = nil
        let cfg = store.activeConfig
        let key = store.apiKey(for: cfg.provider)

        Task {
            do {
                let catalog = try await AIServiceClient.fetchAvailableModels(config: cfg, apiKey: key)
                await MainActor.run {
                    categorizedPlatformModels = catalog.categorizedModels
                    platformChatCatalog = catalog.chatModels
                    fetchedImageModels = catalog.imageModels
                    probeProgressTitle = "已拉取 \(catalog.allModels.count) 个平台模型，正在排查已开通文本模型…"
                    probeProgress = 0.12
                }
                let activatedChat = await AIServiceClient.probeActivatedChatModels(
                    candidates: catalog.chatModels,
                    config: cfg,
                    apiKey: key,
                    onProgress: { done, total in
                        probeProgress = 0.12 + 0.88 * (Double(done) / Double(max(1, total)))
                        probeProgressTitle = "正在排查文本模型开通状态（\(done)/\(total)）…"
                    }
                )

                await MainActor.run {
                    fetchedChatModels = activatedChat
                    hasVerifiedChatCatalog = true
                    probeProgress = nil

                    if !activatedChat.isEmpty {
                        if !activatedChat.contains(chatModel), let firstChat = activatedChat.first {
                            chatModel = firstChat
                        }
                    }
                    saveCurrentFields()
                    fetchSucceeded = !activatedChat.isEmpty
                    if activatedChat.isEmpty {
                        fetchStatusMessage = "平台共 \(catalog.allModels.count) 个模型，当前账号尚未检测到已开通的文本模型（可在「连通性诊断」中查询指定模型）。"
                    } else {
                        fetchStatusMessage = "已筛选出 \(activatedChat.count) 个已开通文本模型（服务商目录共 \(catalog.allModels.count) 个）。"
                    }
                    isFetchingModels = false
                }
            } catch {
                await MainActor.run {
                    probeProgress = nil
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
            let status = await AIServiceClient.checkModelActivation(model: target, config: cfg, apiKey: key)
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
