import Foundation
import UIKit

enum AIServiceError: LocalizedError {
    case invalidURL
    case missingAPIKey(String)
    case httpError(Int, String)
    case invalidResponse
    case imageEncodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "API 地址格式无效，请在「AI 设置」中检查 Base URL。"
        case .missingAPIKey(let provider):
            return "尚未配置 \(provider) 的 API Key，请点击右上角设置图标填写。"
        case .httpError(let code, let message):
            return "AI 接口返回错误（HTTP \(code)）：\(message)"
        case .invalidResponse:
            return "无法解析 AI 返回结果，请检查模型名称与接口配置。"
        case .imageEncodingFailed:
            return "图片编码失败，请重试。"
        }
    }
}

struct FetchedModelCatalog {
    let chatModels: [String]
    let imageModels: [String]
    let allModels: [String]
}

struct AIServiceClient {
    // MARK: - Live Fetch Available Models (GET /models)

    static func fetchAvailableModels(
        config: AIProviderConfig,
        apiKey: String
    ) async throws -> FetchedModelCatalog {
        guard !apiKey.isEmpty else {
            throw AIServiceError.missingAPIKey(config.provider.displayName)
        }

        let trimmedBase = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmedBase)/models") else {
            throw AIServiceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        struct ModelsResponse: Decodable {
            struct ModelItem: Decodable {
                let id: String
            }
            let data: [ModelItem]
        }

        let decoded = try JSONDecoder().decode(ModelsResponse.self, from: data)
        let ids = Array(Set(decoded.data.map(\.id))).sorted()
        guard !ids.isEmpty else {
            throw AIServiceError.invalidResponse
        }

        let imageKeywords = ["image", "seededit", "seedream", "dall-e", "flux", "edit", "i2i"]
        let excludedChatKeywords = ["embedding", "whisper", "tts", "moderation", "audio", "realtime", "transcribe", "dall-e", "seededit", "seedream", "gpt-image"]

        let imageModels = ids.filter { id in
            let lower = id.lowercased()
            return imageKeywords.contains(where: { lower.contains($0) })
        }

        let chatModels = ids.filter { id in
            let lower = id.lowercased()
            return !excludedChatKeywords.contains(where: { lower.contains($0) })
        }

        return FetchedModelCatalog(
            chatModels: chatModels.isEmpty ? ids : chatModels,
            imageModels: imageModels,
            allModels: ids
        )
    }

    // MARK: - OpenAI-Compatible Chat Completions (DeepSeek / Doubao / ChatGPT / Custom)

    static func runTextAction(
        action: AITextAction,
        text: String,
        config: AIProviderConfig,
        apiKey: String
    ) async throws -> String {
        guard !apiKey.isEmpty else {
            throw AIServiceError.missingAPIKey(config.provider.displayName)
        }

        let trimmedBase = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmedBase)/chat/completions") else {
            throw AIServiceError.invalidURL
        }

        let payload: [String: Any] = [
            "model": config.chatModel,
            "temperature": 0.3,
            "messages": [
                ["role": "system", "content": "你是一个专业、严谨的中文与英文文字处理助手。"],
                ["role": "user", "content": "\(action.promptPrefix)\n\n\(text)"]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                }
                let message: Message
            }
            let choices: [Choice]
        }

        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines),
              !content.isEmpty else {
            throw AIServiceError.invalidResponse
        }
        return content
    }

    static func testConnection(config: AIProviderConfig, apiKey: String) async throws -> String {
        guard !apiKey.isEmpty else {
            throw AIServiceError.missingAPIKey(config.provider.displayName)
        }
        let reply = try await runTextAction(
            action: .proofread,
            text: "测试连接",
            config: config,
            apiKey: apiKey
        )
        return "连接成功（模型：\(config.chatModel)，返回：\(reply.prefix(20))）"
    }

    // MARK: - AI Image Editing (Doubao SeedEdit / OpenAI gpt-image-1)

    static func editImage(
        image: UIImage,
        mask: UIImage,
        prompt: String,
        config: AIProviderConfig,
        apiKey: String
    ) async throws -> UIImage {
        guard !apiKey.isEmpty else {
            throw AIServiceError.missingAPIKey(config.provider.displayName)
        }

        switch config.provider {
        case .doubao:
            return try await editImageWithDoubao(image: image, prompt: prompt, config: config, apiKey: apiKey)
        case .openAI, .custom:
            return try await editImageWithOpenAI(image: image, mask: mask, prompt: prompt, config: config, apiKey: apiKey)
        case .deepSeek:
            throw ImageTextEditError.aiUnsupportedProvider(config.provider.displayName)
        }
    }

    /// Volcengine Ark SeedEdit (image-to-image instruction editing)
    private static func editImageWithDoubao(
        image: UIImage,
        prompt: String,
        config: AIProviderConfig,
        apiKey: String
    ) async throws -> UIImage {
        let trimmedBase = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmedBase)/images/generations") else {
            throw AIServiceError.invalidURL
        }
        guard let jpegData = image.jpegData(compressionQuality: 0.92) else {
            throw AIServiceError.imageEncodingFailed
        }

        let base64Image = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        let payload: [String: Any] = [
            "model": config.imageEditModel,
            "prompt": prompt,
            "image": base64Image,
            "response_format": "b64_json",
            "watermark": false
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try await decodeImageFromAPIResponse(data: data)
    }

    /// OpenAI /v1/images/edits (multipart/form-data with image + mask)
    private static func editImageWithOpenAI(
        image: UIImage,
        mask: UIImage,
        prompt: String,
        config: AIProviderConfig,
        apiKey: String
    ) async throws -> UIImage {
        let trimmedBase = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmedBase)/images/edits") else {
            throw AIServiceError.invalidURL
        }
        guard let imagePNG = image.pngData(), let maskPNG = mask.pngData() else {
            throw AIServiceError.imageEncodingFailed
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()

        func appendField(name: String, value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        func appendFile(name: String, filename: String, mimeType: String, fileData: Data) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
            body.append(fileData)
            body.append("\r\n".data(using: .utf8)!)
        }

        appendField(name: "model", value: config.imageEditModel)
        appendField(name: "prompt", value: prompt)
        appendFile(name: "image", filename: "image.png", mimeType: "image/png", fileData: imagePNG)
        appendFile(name: "mask", filename: "mask.png", mimeType: "image/png", fileData: maskPNG)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try await decodeImageFromAPIResponse(data: data)
    }

    // MARK: - Response Helpers

    private static func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AIServiceError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? "未知错误"
            throw AIServiceError.httpError(http.statusCode, String(bodyText.prefix(200)))
        }
    }

    private static func decodeImageFromAPIResponse(data: Data) async throws -> UIImage {
        struct ImageAPIResponse: Decodable {
            struct Item: Decodable {
                let b64_json: String?
                let url: String?
            }
            let data: [Item]
        }

        let decoded = try JSONDecoder().decode(ImageAPIResponse.self, from: data)
        guard let first = decoded.data.first else {
            throw AIServiceError.invalidResponse
        }

        if let b64 = first.b64_json,
           let imgData = Data(base64Encoded: b64),
           let image = UIImage(data: imgData) {
            return image
        }

        if let urlString = first.url, let imageURL = URL(string: urlString) {
            let (downloaded, _) = try await URLSession.shared.data(from: imageURL)
            if let image = UIImage(data: downloaded) {
                return image
            }
        }

        throw AIServiceError.invalidResponse
    }
}
