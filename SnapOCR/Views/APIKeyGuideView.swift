import SwiftUI

struct APIKeyGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: GuideProvider
    @State private var webDestination: InAppWebDestination?

    // Built-in animated walkthrough player state
    @State private var currentStepIndex: Int = 0
    @State private var isPlayingDemo: Bool = true
    @State private var stepProgress: Double = 0.0
    @State private var pulseHighlight: Bool = false
    @State private var playerTask: Task<Void, Never>?
    private let isWanx: Bool

    init(initialProvider: AIProviderKind = .doubao) {
        isWanx = initialProvider == .wanx
        switch initialProvider {
        case .deepSeek:
            _selectedTab = State(initialValue: .deepSeek)
        case .doubao, .wanx:
            _selectedTab = State(initialValue: .doubao)
        case .openAI, .custom:
            _selectedTab = State(initialValue: .openAI)
        }
    }

    var body: some View {
        if isWanx {
            NavigationStack {
                Form {
                    Text("在阿里云百炼北京地域创建 API Key，然后在 AI 设置中选择通义万相并粘贴密钥。")
                    Link("打开百炼 API Key 文档", destination: URL(string: "https://help.aliyun.com/zh/model-studio/get-api-key")!)
                }
                .navigationTitle("阿里云百炼 API Key")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
            }
        } else {
            existingGuide
        }
    }

    private var existingGuide: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("平台", selection: $selectedTab) {
                        ForEach(GuideProvider.allCases) { item in
                            Text(item.shortTitle).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedTab) { _ in
                        currentStepIndex = 0
                        stepProgress = 0
                    }

                    // Built-in In-App Animated Step-by-Step Video Player
                    animatedWalkthroughPlayer(for: selectedTab)

                    overviewCard(for: selectedTab)
                    quickLinksCard(for: selectedTab)
                    stepByStepSection(for: selectedTab)
                    tipsCard(for: selectedTab)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("API Key 图文与视频教程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $webDestination) { destination in
                InAppWebView(url: destination.url)
                    .ignoresSafeArea()
            }
            .onAppear {
                startDemoLoop()
            }
            .onDisappear {
                playerTask?.cancel()
            }
        }
    }

    // MARK: - Built-in Animated Walkthrough Player

    private func animatedWalkthroughPlayer(for provider: GuideProvider) -> some View {
        let steps = provider.steps
        let safeIdx = min(currentStepIndex, max(0, steps.count - 1))
        let activeStep = steps[safeIdx]

        return VStack(spacing: 0) {
            // Mock Video Screen
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.08, green: 0.11, blue: 0.18), provider.accentColor.opacity(0.65)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("内置动画演示 · \(provider.shortTitle)", systemImage: "film")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.35), in: Capsule())
                        Spacer()
                        Text("第 \(safeIdx + 1) / \(steps.count) 步")
                            .font(.caption2)
                            .fontWeight(.bold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }

                    Spacer()

                    // Visual Step Stage
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: activeStep.visualIcon)
                                .font(.title2)
                                .foregroundStyle(Color.white)
                                .frame(width: 38, height: 38)
                                .background(provider.accentColor, in: RoundedRectangle(cornerRadius: 10))

                            Text(activeStep.title)
                                .font(.headline)
                                .foregroundStyle(Color.white)
                        }

                        Text(activeStep.detail)
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.88))
                            .lineLimit(3)

                        HStack(spacing: 6) {
                            Image(systemName: "hand.point.up.left.fill")
                                .font(.caption)
                                .foregroundStyle(Color.yellow)
                                .scaleEffect(pulseHighlight ? 1.15 : 0.92)
                            Text(activeStep.uiPathHint)
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.yellow.opacity(pulseHighlight ? 0.9 : 0.3), lineWidth: 1.2)
                        )
                    }

                    Spacer()
                }
                .padding(14)
            }
            .frame(height: 210)

            // Player Controls & Timeline
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(0..<steps.count, id: \.self) { idx in
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.22))
                                Capsule()
                                    .fill(Color.white)
                                    .frame(width: barGeo.size.width * progressForBar(idx, active: safeIdx))
                            }
                        }
                        .frame(height: 3)
                        .onTapGesture {
                            currentStepIndex = idx
                            stepProgress = 0
                        }
                    }
                }

                HStack {
                    Button {
                        currentStepIndex = (safeIdx - 1 + steps.count) % steps.count
                        stepProgress = 0
                    } label: {
                        Image(systemName: "backward.frame.fill")
                            .foregroundStyle(Color.white)
                    }

                    Button {
                        isPlayingDemo.toggle()
                    } label: {
                        Image(systemName: isPlayingDemo ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.white)
                    }
                    .padding(.horizontal, 8)

                    Button {
                        currentStepIndex = (safeIdx + 1) % steps.count
                        stepProgress = 0
                    } label: {
                        Image(systemName: "forward.frame.fill")
                            .foregroundStyle(Color.white)
                    }

                    Spacer()

                    Button {
                        openInApp(provider.bilibiliVideoURL)
                    } label: {
                        Label("App内播实录视频", systemImage: "play.tv")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.pink.opacity(0.85), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(red: 0.08, green: 0.10, blue: 0.15))
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 4)
    }

    private func progressForBar(_ index: Int, active: Int) -> CGFloat {
        if index < active { return 1.0 }
        if index > active { return 0.0 }
        return CGFloat(stepProgress)
    }

    private func startDemoLoop() {
        playerTask?.cancel()
        playerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s tick
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    guard isPlayingDemo else { return }
                    stepProgress += 0.028 // ~3.5s per step
                    if Int(stepProgress * 10) % 4 == 0 {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            pulseHighlight.toggle()
                        }
                    }
                    if stepProgress >= 1.0 {
                        stepProgress = 0
                        let total = selectedTab.steps.count
                        currentStepIndex = (currentStepIndex + 1) % max(1, total)
                    }
                }
            }
        }
    }

    private func openInApp(_ urlString: String) {
        if let url = URL(string: urlString) {
            webDestination = InAppWebDestination(url: url)
        }
    }

    // MARK: - Overview & Embedded Web Buttons

    private func overviewCard(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: provider.iconName)
                    .font(.title2)
                    .foregroundStyle(provider.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.fullTitle)
                        .font(.headline)
                    Text(provider.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                badgeTag(text: provider.networkTag, color: provider.domesticDirect ? .green : .orange)
                badgeTag(text: provider.imageEditTag, color: provider.supportsImageEdit ? .blue : .gray)
                badgeTag(text: provider.costTag, color: .purple)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func quickLinksCard(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("App 内直接打开（不跳出应用）")
                .font(.subheadline)
                .fontWeight(.semibold)

            Button {
                openInApp(provider.consoleURL)
            } label: {
                HStack {
                    Image(systemName: "key.fill")
                    Text("在 App 内打开 \(provider.shortTitle) 官方控制台")
                        .fontWeight(.medium)
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .foregroundStyle(Color.white)
                .background(provider.accentColor, in: RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                Button {
                    openInApp(provider.bilibiliVideoURL)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.tv.fill")
                        Text("内嵌播 B站教程")
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .foregroundStyle(Color.pink)
                    .background(Color.pink.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                Button {
                    openInApp(provider.youtubeVideoURL)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.rectangle.fill")
                        Text("内嵌播 YouTube")
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .foregroundStyle(Color.red)
                    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func stepByStepSection(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分步图文操作指南（点卡片可同步切换上方演示）")
                .font(.subheadline)
                .fontWeight(.semibold)

            ForEach(Array(provider.steps.enumerated()), id: \.offset) { index, step in
                Button {
                    currentStepIndex = index
                    stepProgress = 0
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption)
                                .fontWeight(.bold)
                                .foregroundStyle(Color.white)
                                .frame(width: 24, height: 24)
                                .background(provider.accentColor, in: Circle())

                            Text(step.title)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                        }

                        Text(step.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)

                        if !step.uiPathHint.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "cursorarrow.click.2")
                                    .font(.caption2)
                                    .foregroundStyle(provider.accentColor)
                                Text(step.uiPathHint)
                                    .font(.caption2)
                                    .fontWeight(.medium)
                                    .foregroundStyle(provider.accentColor)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(provider.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(currentStepIndex == index ? provider.accentColor : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tipsCard(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("注意事项", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(Color.orange)

            Text(provider.importantNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private func badgeTag(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}

// MARK: - Guide Data Model

private struct GuideStep {
    let title: String
    let detail: String
    let uiPathHint: String
    let visualIcon: String
}

private enum GuideProvider: String, CaseIterable, Identifiable {
    case doubao
    case deepSeek
    case openAI

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .doubao: return "豆包（推荐）"
        case .deepSeek: return "DeepSeek"
        case .openAI: return "ChatGPT"
        }
    }

    var fullTitle: String {
        switch self {
        case .doubao: return "豆包 · 火山引擎方舟（Ark）"
        case .deepSeek: return "DeepSeek 开放平台"
        case .openAI: return "OpenAI Platform（ChatGPT API）"
        }
    }

    var subtitle: String {
        switch self {
        case .doubao: return "国内直连最快，一站式支持文字增强 + AI 无痕改字"
        case .deepSeek: return "中文理解极强、价格极低，适合文字纠错/翻译/总结"
        case .openAI: return "综合图文编辑效果顶尖（gpt-image-1 + gpt-4o）"
        }
    }

    var iconName: String {
        switch self {
        case .doubao: return "flame.fill"
        case .deepSeek: return "brain.head.profile"
        case .openAI: return "sparkles"
        }
    }

    var accentColor: Color {
        switch self {
        case .doubao: return .blue
        case .deepSeek: return .indigo
        case .openAI: return .teal
        }
    }

    var domesticDirect: Bool { self != .openAI }
    var supportsImageEdit: Bool { self != .deepSeek }

    var networkTag: String { domesticDirect ? "国内直连" : "需海外网络" }
    var imageEditTag: String { supportsImageEdit ? "支持 AI 修图" : "仅文本增强" }

    var costTag: String {
        switch self {
        case .doubao: return "新号有免费额度"
        case .deepSeek: return "几元可用很久"
        case .openAI: return "最低充值 $5"
        }
    }

    var consoleURL: String {
        switch self {
        case .doubao: return "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey"
        case .deepSeek: return "https://platform.deepseek.com/api_keys"
        case .openAI: return "https://platform.openai.com/api-keys"
        }
    }

    var bilibiliVideoURL: String {
        switch self {
        case .doubao:
            return "https://search.bilibili.com/all?keyword=%E7%81%AB%E5%B1%B1%E5%BC%95%E6%93%8E%E8%B1%86%E5%8C%85API%20Key%E8%8E%B7%E5%8F%96%E6%95%99%E7%A8%8B"
        case .deepSeek:
            return "https://search.bilibili.com/all?keyword=DeepSeek%20API%20Key%E8%8E%B7%E5%8F%96%E6%95%99%E7%A8%8B"
        case .openAI:
            return "https://search.bilibili.com/all?keyword=OpenAI%20ChatGPT%20API%20Key%E7%94%B3%E8%AF%B7%E6%95%99%E7%A8%8B"
        }
    }

    var youtubeVideoURL: String {
        switch self {
        case .doubao:
            return "https://www.youtube.com/results?search_query=%E7%81%AB%E5%B1%B1%E5%BC%95%E6%93%8E+%E8%B1%86%E5%8C%85+API+Key+%E6%95%99%E7%A8%8B"
        case .deepSeek:
            return "https://www.youtube.com/results?search_query=DeepSeek+API+Key+tutorial"
        case .openAI:
            return "https://www.youtube.com/results?search_query=OpenAI+API+Key+how+to+get"
        }
    }

    var steps: [GuideStep] {
        switch self {
        case .doubao:
            return [
                GuideStep(
                    title: "登录火山引擎方舟控制台",
                    detail: "点击下方按钮在 App 内直接打开火山引擎方舟（支持手机号或抖音扫码），实名认证即享免费额度。",
                    uiPathHint: "控制台首页 → 火山方舟（Ark）",
                    visualIcon: "person.badge.key.fill"
                ),
                GuideStep(
                    title: "开通 Doubao 与 SeedEdit 模型",
                    detail: "在左侧「开通管理」勾选开通 Doubao 对话模型和 SeedEdit 图像编辑模型。",
                    uiPathHint: "左侧菜单 → 开通管理 → 开通 Doubao + SeedEdit",
                    visualIcon: "checkmark.shield.fill"
                ),
                GuideStep(
                    title: "创建并复制 API Key",
                    detail: "进入「API Key 管理」，点击「创建 API Key」，命名如 SnapOCR 并复制密钥。",
                    uiPathHint: "左侧菜单 → API Key 管理 → 创建 API Key",
                    visualIcon: "key.fill"
                ),
                GuideStep(
                    title: "回到 App 粘贴并实时拉取模型",
                    detail: "在「AI 模型配置」选择豆包，粘贴 Key 后点击「实时拉取可用模型列表」即可使用。",
                    uiPathHint: "App → AI 配置 → 粘贴 Key → 实时拉取模型",
                    visualIcon: "sparkles"
                )
            ]
        case .deepSeek:
            return [
                GuideStep(
                    title: "登录 DeepSeek 开放平台",
                    detail: "在 App 内打开 platform.deepseek.com，支持手机号或微信快捷登录。",
                    uiPathHint: "platform.deepseek.com → 登录",
                    visualIcon: "person.crop.circle.badge.checkmark"
                ),
                GuideStep(
                    title: "微信/支付宝小额充值",
                    detail: "进入「充值」页，充 5~10 元即可满足日常数千次文字纠错、翻译与总结。",
                    uiPathHint: "左侧菜单 → 充值 → 微信/支付宝充值",
                    visualIcon: "yensign.circle.fill"
                ),
                GuideStep(
                    title: "创建 API Key（仅显示一次）",
                    detail: "进入「API keys」，点击「创建 API key」，立刻复制以 sk- 开头的密钥。",
                    uiPathHint: "左侧菜单 → API keys → 创建并复制",
                    visualIcon: "key.fill"
                ),
                GuideStep(
                    title: "粘贴并实时拉取模型",
                    detail: "返回「AI 模型配置」选 DeepSeek，粘贴密钥并点「实时拉取可用模型列表」。",
                    uiPathHint: "App → AI 配置 → 粘贴 sk-... → 保存",
                    visualIcon: "sparkles"
                )
            ]
        case .openAI:
            return [
                GuideStep(
                    title: "打开 OpenAI 开发者平台",
                    detail: "进入 platform.openai.com（注意不是 chatgpt.com），用 OpenAI / Google 账号登录。",
                    uiPathHint: "platform.openai.com → Sign in",
                    visualIcon: "globe"
                ),
                GuideStep(
                    title: "在 Billing 充值 API 余额",
                    detail: "进入 Settings → Billing 绑定卡片充值最低 $5（与 ChatGPT Plus/Pro 会员独立）。",
                    uiPathHint: "Settings → Billing → Add to credit balance",
                    visualIcon: "creditcard.fill"
                ),
                GuideStep(
                    title: "创建 Secret Key",
                    detail: "进入 API keys，点击「Create new secret key」，立刻复制以 sk-proj- 开头的密钥。",
                    uiPathHint: "API keys → Create new secret key → Copy",
                    visualIcon: "key.fill"
                ),
                GuideStep(
                    title: "粘贴并实时拉取模型",
                    detail: "在「AI 模型配置」选 ChatGPT，粘贴后点击「实时拉取可用模型列表」即可用 gpt-4o 与 gpt-image-1。",
                    uiPathHint: "App → AI 配置 → 粘贴 sk-proj-... → 保存",
                    visualIcon: "sparkles"
                )
            ]
        }
    }

    var importantNote: String {
        switch self {
        case .doubao:
            return "API Key 仅保存在本机 iOS Keychain 加密区。若调用 AI 修图报错，请确认已在火山方舟控制台「开通管理」里启用了 SeedEdit 模型。"
        case .deepSeek:
            return "DeepSeek 目前为纯文本模型，适合纠错/翻译/总结；若要使用「AI 无痕改字」，请同时配置豆包或 ChatGPT。"
        case .openAI:
            return "说明：OpenAI 官方将 ChatGPT Plus/Pro 网页订阅与 API 计费完全分开，第三方 App 需使用 platform.openai.com 单独充值的 API Key。"
        }
    }
}
