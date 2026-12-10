import Combine
import Foundation

enum AIProviderKind: String, CaseIterable, Identifiable, Codable {
    case deepSeek = "deepseek"
    case doubao = "doubao"
    case openAI = "openai"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .deepSeek: return "DeepSeek"
        case .doubao: return "豆包（火山引擎）"
        case .openAI: return "ChatGPT（OpenAI）"
        case .custom: return "自定义 OpenAI 兼容"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .doubao: return "https://ark.cn-beijing.volces.com/api/v3"
        case .openAI: return "https://api.openai.com/v1"
        case .custom: return "https://api.openai.com/v1"
        }
    }

    var defaultChatModel: String {
        switch self {
        case .deepSeek: return "deepseek-chat"
        case .doubao: return "doubao-1-5-pro-32k-250115"
        case .openAI: return "gpt-4o-mini"
        case .custom: return "gpt-4o-mini"
        }
    }

    var defaultImageEditModel: String {
        switch self {
        case .deepSeek: return ""
        case .doubao: return "doubao-seededit-3-0-i2i-250628"
        case .openAI: return "gpt-image-1"
        case .custom: return "gpt-image-1"
        }
    }

    var supportsImageEditing: Bool {
        switch self {
        case .deepSeek: return false
        case .doubao, .openAI, .custom: return true
        }
    }

    var capabilitySummary: String {
        switch self {
        case .deepSeek:
            return "支持文本纠错/翻译/总结（暂不支持直接修图）"
        case .doubao:
            return "支持文本增强与 SeedEdit 图像局部重绘（国内直连）"
        case .openAI:
            return "支持文本增强与 gpt-image-1 蒙版无痕改字"
        case .custom:
            return "兼容 OpenAI 协议的任意自定义接口"
        }
    }
}

struct AIProviderConfig: Codable, Equatable {
    var provider: AIProviderKind
    var baseURL: String
    var chatModel: String
    var imageEditModel: String

    static func defaultConfig(for provider: AIProviderKind) -> AIProviderConfig {
        AIProviderConfig(
            provider: provider,
            baseURL: provider.defaultBaseURL,
            chatModel: provider.defaultChatModel,
            imageEditModel: provider.defaultImageEditModel
        )
    }
}

enum AITextAction: String, CaseIterable, Identifiable {
    case proofread = "纠错润色"
    case translate = "中英互译"
    case summarize = "提炼总结"
    case format = "排版整理"

    var id: String { rawValue }

    var systemIcon: String {
        switch self {
        case .proofread: return "checkmark.seal"
        case .translate: return "globe"
        case .summarize: return "text.quote"
        case .format: return "list.bullet.indent"
        }
    }

    var promptPrefix: String {
        switch self {
        case .proofread:
            return "请帮我检查并修正以下 OCR 识别文本中的错别字、漏字和标点错误，尽量保持原意和原格式，只输出修正后的文本："
        case .translate:
            return "请将以下文本进行高质量中英互译（中文译为英文，英文译为中文），只输出译文："
        case .summarize:
            return "请提炼以下 OCR 文本的核心要点，用简洁清晰的条目输出："
        case .format:
            return "请重新整理以下 OCR 识别文本的换行、段落和排版，使其整洁易读，不要遗漏信息："
        }
    }
}

final class AIProviderStore: ObservableObject {
    static let shared = AIProviderStore()

    private let selectedProviderKey = "snapocr.ai.selectedProvider"
    private let configsKey = "snapocr.ai.configs"

    @Published var selectedProvider: AIProviderKind {
        didSet {
            UserDefaults.standard.set(selectedProvider.rawValue, forKey: selectedProviderKey)
        }
    }

    @Published var configs: [AIProviderKind: AIProviderConfig] {
        didSet {
            saveConfigs()
        }
    }

    private init() {
        let savedProviderRaw = UserDefaults.standard.string(forKey: selectedProviderKey)
        self.selectedProvider = savedProviderRaw.flatMap(AIProviderKind.init(rawValue:)) ?? .deepSeek

        if let data = UserDefaults.standard.data(forKey: configsKey),
           let decoded = try? JSONDecoder().decode([AIProviderKind: AIProviderConfig].self, from: data) {
            self.configs = decoded
        } else {
            var defaults: [AIProviderKind: AIProviderConfig] = [:]
            for kind in AIProviderKind.allCases {
                defaults[kind] = AIProviderConfig.defaultConfig(for: kind)
            }
            self.configs = defaults
        }
    }

    var activeConfig: AIProviderConfig {
        configs[selectedProvider] ?? AIProviderConfig.defaultConfig(for: selectedProvider)
    }

    func config(for provider: AIProviderKind) -> AIProviderConfig {
        configs[provider] ?? AIProviderConfig.defaultConfig(for: provider)
    }

    func updateConfig(_ config: AIProviderConfig) {
        configs[config.provider] = config
    }

    func apiKey(for provider: AIProviderKind) -> String {
        KeychainStore.read(account: keychainAccount(for: provider)) ?? ""
    }

    func setAPIKey(_ key: String, for provider: AIProviderKind) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainStore.delete(account: keychainAccount(for: provider))
        } else {
            KeychainStore.save(trimmed, account: keychainAccount(for: provider))
        }
        objectWillChange.send()
    }

    private func keychainAccount(for provider: AIProviderKind) -> String {
        "ai_api_key_\(provider.rawValue)"
    }

    private func saveConfigs() {
        if let data = try? JSONEncoder().encode(configs) {
            UserDefaults.standard.set(data, forKey: configsKey)
        }
    }
}
