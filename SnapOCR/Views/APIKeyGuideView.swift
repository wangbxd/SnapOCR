import SwiftUI

struct APIKeyGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: GuideProvider

    init(initialProvider: AIProviderKind = .doubao) {
        switch initialProvider {
        case .deepSeek:
            _selectedTab = State(initialValue: .deepSeek)
        case .doubao:
            _selectedTab = State(initialValue: .doubao)
        case .openAI, .custom:
            _selectedTab = State(initialValue: .openAI)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("平台", selection: $selectedTab) {
                        ForEach(GuideProvider.allCases) { item in
                            Text(item.shortTitle).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    overviewCard(for: selectedTab)
                    quickLinksCard(for: selectedTab)
                    stepByStepSection(for: selectedTab)
                    tipsCard(for: selectedTab)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("API Key 获取教程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    // MARK: - Cards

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
            Text("一键直达（官网申请 & 视频教程）")
                .font(.subheadline)
                .fontWeight(.semibold)

            if let consoleURL = URL(string: provider.consoleURL) {
                Link(destination: consoleURL) {
                    HStack {
                        Image(systemName: "key.fill")
                        Text("打开 \(provider.shortTitle) 官方控制台申请 Key")
                            .fontWeight(.medium)
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .foregroundStyle(Color.white)
                    .background(provider.accentColor, in: RoundedRectangle(cornerRadius: 10))
                }
            }

            HStack(spacing: 10) {
                if let biliURL = URL(string: provider.bilibiliVideoURL) {
                    Link(destination: biliURL) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.tv.fill")
                            Text("B站视频教程")
                                .font(.subheadline)
                                .fontWeight(.medium)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(Color.pink)
                        .background(Color.pink.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                }

                if let ytURL = URL(string: provider.youtubeVideoURL) {
                    Link(destination: ytURL) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.rectangle.fill")
                            Text("YouTube 教程")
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
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func stepByStepSection(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分步图文操作指南")
                .font(.subheadline)
                .fontWeight(.semibold)

            ForEach(Array(provider.steps.enumerated()), id: \.offset) { index, step in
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
                    }

                    Text(step.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

    var domesticDirect: Bool {
        self != .openAI
    }

    var supportsImageEdit: Bool {
        self != .deepSeek
    }

    var networkTag: String {
        domesticDirect ? "国内直连" : "需海外网络"
    }

    var imageEditTag: String {
        supportsImageEdit ? "支持 AI 修图" : "仅文本增强"
    }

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
                    detail: "点击上方蓝色按钮打开火山引擎方舟（支持手机号或抖音扫码登录），完成个人实名认证即可领取免费体验额度。",
                    uiPathHint: "控制台首页 → 火山方舟（Ark）"
                ),
                GuideStep(
                    title: "开通对话与修图模型服务",
                    detail: "在左侧「开通管理」中，勾选开通 Doubao 对话模型以及 SeedEdit 图像编辑模型（不开通调用会报 404/无权限）。",
                    uiPathHint: "左侧菜单 → 开通管理 → 开通 Doubao + SeedEdit"
                ),
                GuideStep(
                    title: "创建并复制 API Key",
                    detail: "进入「API Key 管理」，点击「创建 API Key」，命名如 SnapOCR，创建后点「复制」保存密钥。",
                    uiPathHint: "左侧菜单 → API Key 管理 → 创建 API Key"
                ),
                GuideStep(
                    title: "回到本 App 粘贴并实时拉取模型",
                    detail: "返回「AI 模型配置」选择豆包，粘贴 API Key，点「实时拉取可用模型列表」即可自动加载模型并测试连通。",
                    uiPathHint: "App → AI 配置 → 粘贴 Key → 实时拉取模型"
                )
            ]
        case .deepSeek:
            return [
                GuideStep(
                    title: "注册并登录 DeepSeek 开放平台",
                    detail: "点击上方按钮打开 platform.deepseek.com，支持手机号或微信快捷登录。",
                    uiPathHint: "platform.deepseek.com → 登录"
                ),
                GuideStep(
                    title: "小额充值余额（支持微信/支付宝）",
                    detail: "进入「充值」页面，充 5~10 元人民币即可满足日常成千上万次 OCR 文字纠错、翻译与总结。",
                    uiPathHint: "左侧菜单 → 充值 → 微信/支付宝充值"
                ),
                GuideStep(
                    title: "创建 API Key（仅展示一次！）",
                    detail: "进入「API keys」，点击「创建 API key」，输入名称后立刻复制以 sk- 开头的完整密钥。",
                    uiPathHint: "左侧菜单 → API keys → 创建 API key → 复制"
                ),
                GuideStep(
                    title: "回到 App 粘贴并拉取模型",
                    detail: "在「AI 模型配置」选 DeepSeek，粘贴密钥后点击「实时拉取可用模型列表」并保存即可。",
                    uiPathHint: "App → AI 配置 → 粘贴 sk-... → 实时拉取模型"
                )
            ]
        case .openAI:
            return [
                GuideStep(
                    title: "打开 OpenAI 开发者平台（非 ChatGPT 网页版）",
                    detail: "点击上方按钮进入 platform.openai.com（注意不是 chatgpt.com），用你的 OpenAI / Google 账号登录。",
                    uiPathHint: "platform.openai.com → Sign in"
                ),
                GuideStep(
                    title: "在 Billing 中充值 API 余额",
                    detail: "进入 Settings → Billing，绑定外币卡充值最低 $5 美元（API 与 ChatGPT Plus/Pro 会员独立计费）。",
                    uiPathHint: "右上角齿轮 Settings → Billing → Add to credit balance"
                ),
                GuideStep(
                    title: "生成新的 Secret Key",
                    detail: "进入 API keys 页面，点击「Create new secret key」，生成后立刻复制以 sk-proj- 开头的完整密钥。",
                    uiPathHint: "API keys → Create new secret key → Copy"
                ),
                GuideStep(
                    title: "回到 App 粘贴并拉取模型",
                    detail: "在「AI 模型配置」选 ChatGPT，粘贴密钥后点「实时拉取可用模型列表」，即可自动获取 gpt-4o 与 gpt-image-1。",
                    uiPathHint: "App → AI 配置 → 粘贴 sk-proj-... → 实时拉取模型"
                )
            ]
        }
    }

    var importantNote: String {
        switch self {
        case .doubao:
            return "API Key 仅保存在你手机本地的 iOS Keychain 加密区，不会上传给任何第三方。若调用 AI 修图报错，请确认已在火山方舟控制台的「开通管理」里启用了 SeedEdit 图像编辑模型。"
        case .deepSeek:
            return "DeepSeek 目前为纯文本大模型，非常适合文字提取页的纠错、翻译与总结；如果需要「AI 无痕改字」修图，请同时配置豆包（火山引擎）或 ChatGPT。"
        case .openAI:
            return "重要说明：即使你已开通 ChatGPT Plus 或 Pro（$20/$200 每月），OpenAI 官方仍要求在 platform.openai.com 单独充值 API 余额才能在第三方 App 中调用，官方不开放账号密码登录给外部应用。"
        }
    }
}
