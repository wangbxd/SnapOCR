import SwiftUI
import Translation
import UIKit

enum TranslationLanguage: String, CaseIterable, Identifiable {
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"
    case ko = "ko"
    case fr = "fr"
    case de = "de"
    case es = "es"
    case ru = "ru"
    case it = "it"
    case pt = "pt"
    case th = "th"
    case vi = "vi"
    case ar = "ar"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .zhHant: return "繁体中文"
        case .en: return "英语"
        case .ja: return "日语"
        case .ko: return "韩语"
        case .fr: return "法语"
        case .de: return "德语"
        case .es: return "西班牙语"
        case .ru: return "俄语"
        case .it: return "意大利语"
        case .pt: return "葡萄牙语"
        case .th: return "泰语"
        case .vi: return "越南语"
        case .ar: return "阿拉伯语"
        }
    }

    var localeLanguage: Locale.Language {
        Locale.Language(identifier: rawValue)
    }
}

struct PhotoTranslationView: View {
    let image: UIImage?
    let blocks: [RecognizedTextBlock]
    let recognizing: Bool
    @ObservedObject var aiStore: AIProviderStore
    let openCamera: () -> Void
    let openGallery: () -> Void
    let openCrop: () -> Void
    let openAISettings: () -> Void

    @State private var sourceLanguage: TranslationLanguage? = nil // nil = 自动检测
    @State private var targetLanguage: TranslationLanguage = .zhHans
    @State private var result: UIImage?
    @State private var translations: [String] = []
    @State private var showingOriginal = false
    @State private var confirmCloud = false
    @State private var message: String?
    @State private var task: Task<Void, Never>?
    @State private var isOfflineTranslating = false
    @State private var saving = false
    @State private var translationConfig: TranslationSession.Configuration?

    private var target: String { targetLanguage.displayName }
    private var working: Bool { task != nil || isOfflineTranslating || recognizing || saving }
    private var canTranslate: Bool { !working && image != nil && !blocks.isEmpty }
    private var cloudConfigured: Bool { !aiStore.apiKey(for: aiStore.selectedProvider).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button(action: openCamera) { Label("拍照", systemImage: "camera") }
                        .buttonStyle(.borderedProminent)
                    Button(action: openGallery) { Label("相册", systemImage: "photo.on.rectangle") }
                        .buttonStyle(.bordered)
                    if image != nil {
                        Button(action: openCrop) { Label("裁剪", systemImage: "crop") }
                            .buttonStyle(.bordered)
                    }
                }
                .disabled(working)
                if let image {
                    Image(uiImage: showingOriginal ? image : (result ?? image))
                        .resizable().scaledToFit().frame(maxWidth: .infinity)
                        .accessibilityLabel(showingOriginal || result == nil ? "原图" : "译文覆盖图")
                }

                // Multi-language selector (Source -> Target)
                HStack(spacing: 8) {
                    Menu {
                        Button("自动检测") { sourceLanguage = nil }
                        Divider()
                        ForEach(TranslationLanguage.allCases) { lang in
                            Button(lang.displayName) { sourceLanguage = lang }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(sourceLanguage?.displayName ?? "自动检测")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .disabled(working)

                    Button {
                        if let src = sourceLanguage {
                            let oldTarget = targetLanguage
                            sourceLanguage = oldTarget
                            targetLanguage = src
                        } else {
                            let nextTarget: TranslationLanguage = (targetLanguage == .zhHans) ? .en : .zhHans
                            targetLanguage = nextTarget
                        }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.subheadline)
                            .foregroundStyle(Color.accentColor)
                            .padding(8)
                    }
                    .disabled(working)

                    Menu {
                        ForEach(TranslationLanguage.allCases) { lang in
                            Button(lang.displayName) { targetLanguage = lang }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(targetLanguage.displayName)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .disabled(working)
                }
                .onChange(of: sourceLanguage) { _, _ in
                    result = nil
                    translations = []
                    message = nil
                }
                .onChange(of: targetLanguage) { _, _ in
                    result = nil
                    translations = []
                    message = nil
                }

                Text("支持中/英/日/韩/法/德/西/俄等 14 种语言，首次由系统下载离线语言包后可断网运行。")
                    .font(.caption).foregroundStyle(.secondary)
                if recognizing { ProgressView("正在识别全图文字…") }
                if !recognizing && image != nil && blocks.isEmpty {
                    Text("未识别到文字，可以裁剪、重拍或换图。").foregroundStyle(.secondary)
                }
                HStack {
                    Button("系统离线翻译") { startOfflineTranslation() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canTranslate)
                    Button(cloudConfigured ? "AI 翻译" : "配置 AI 翻译") {
                        if cloudConfigured { confirmCloud = true } else { openAISettings() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(working || (cloudConfigured && !canTranslate))
                }
                if cloudConfigured {
                    Text("AI 翻译服务商：\(aiStore.selectedProvider.displayName)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if task != nil || isOfflineTranslating {
                    HStack(spacing: 12) {
                        ProgressView("正在翻译…")
                        Button("取消", role: .destructive) {
                            task?.cancel()
                            task = nil
                            isOfflineTranslating = false
                            translationConfig = nil
                            message = "已取消翻译。"
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
                if let result {
                    Toggle("查看原图", isOn: $showingOriginal)
                    Button("保存译图副本") {
                        saving = true
                        PhotoLibrarySaver.save(result) { status in
                            DispatchQueue.main.async {
                                saving = false
                                switch status {
                                case .success: message = "译图副本已保存。"
                                case .failure(let error): message = error.localizedDescription
                                }
                            }
                        }
                    }
                    .disabled(working)
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if !translations.isEmpty {
                    ShareLink(item: translations.joined(separator: "\n")) { Label("分享整页译文", systemImage: "square.and.arrow.up") }
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                        if translations.indices.contains(index) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(index + 1). \(block.originalText)").foregroundStyle(.secondary)
                                Text(translations[index]).textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                    }
                }
            }
            .padding(.horizontal)
        }
        .confirmationDialog("将识别文字发送给\(aiStore.selectedProvider.displayName)？", isPresented: $confirmCloud, titleVisibility: .visible) {
            Button("发送并翻译") { translateWithCloudAI() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只发送识别文字和段落编号，图片留在手机上。文字较多时会分批提交，费用由所选服务商计算。")
        }
        .translationTask(translationConfig) { session in
            await runOfflineTranslation(using: session)
        }
        .onDisappear {
            task?.cancel()
            isOfflineTranslating = false
        }
    }

    @MainActor
    private func startOfflineTranslation() {
        guard image != nil, !blocks.isEmpty, !working else { return }
        if let src = sourceLanguage, src == targetLanguage {
            message = "源语言和目标语言相同，请切换目标语言。"
            return
        }
        isOfflineTranslating = true
        message = "正在准备系统离线语言包…"
        let source = sourceLanguage?.localeLanguage
        let target = targetLanguage.localeLanguage
        if var config = translationConfig, config.source == source, config.target == target {
            config.invalidate()
            translationConfig = config
        } else {
            translationConfig = TranslationSession.Configuration(source: source, target: target)
        }
    }

    @MainActor
    private func runOfflineTranslation(using session: TranslationSession) async {
        guard isOfflineTranslating, let currentImage = image, !blocks.isEmpty else {
            isOfflineTranslating = false
            return
        }
        let snapshotBlocks = blocks
        defer { isOfflineTranslating = false }

        do {
            try await session.prepareTranslation()
            var requests: [TranslationSession.Request] = []
            var output = snapshotBlocks.map(\.originalText)

            for (index, block) in snapshotBlocks.enumerated() {
                let trimmed = block.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                requests.append(TranslationSession.Request(sourceText: trimmed, clientIdentifier: String(index)))
            }

            if !requests.isEmpty {
                let responses = try await session.translations(from: requests)
                for response in responses {
                    if let idText = response.clientIdentifier, let idx = Int(idText), output.indices.contains(idx) {
                        output[idx] = response.targetText
                    }
                }
            }

            try Task.checkCancellation()
            result = Self.render(currentImage, blocks: snapshotBlocks, translations: output)
            translations = output
            showingOriginal = false
            message = "系统离线翻译完成（目标：\(targetLanguage.displayName)）。标有编号的位置可在下方查看完整译文。"
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            message = "离线翻译失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func translateWithCloudAI() {
        guard let image, !blocks.isEmpty, !working else { return }
        let input = blocks.map(\.originalText)
        let target = self.target
        let provider = aiStore.selectedProvider
        let key = aiStore.apiKey(for: provider)
        let config = aiStore.config(for: provider)
        message = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let translated = try await AIServiceClient.translatePhoto(texts: input, target: target, config: config, apiKey: key)
                try Task.checkCancellation()
                result = Self.render(image, blocks: blocks, translations: translated)
                translations = translated
                showingOriginal = false
                message = "AI 翻译完成。标有编号的位置可在下方查看。"
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                message = "云端翻译失败。\(error.localizedDescription)"
            }
        }
    }

    private static func render(_ image: UIImage, blocks: [RecognizedTextBlock], translations: [String]) -> UIImage {
        let size = image.size
        let minFont = max(5, min(size.width, size.height) * 0.012)
        let bounds = CGRect(origin: .zero, size: size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: bounds)
            var occupied: [CGRect] = []
            for (index, pair) in zip(blocks, translations).enumerated() {
                let (block, translation) = pair
                guard translation.trimmingCharacters(in: .whitespacesAndNewlines) !=
                        block.originalText.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
                let rect = block.rect(in: size).intersection(bounds)
                guard !rect.isNull, !rect.isEmpty else { continue }
                let inner = rect.insetBy(dx: 2, dy: 1)
                let text = translation as NSString
                let font = min(32, max(minFont, rect.height * 0.58))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: font, weight: .semibold), .foregroundColor: UIColor.white
                ]
                let fits = !inner.isEmpty && text.boundingRect(
                    with: CGSize(width: inner.width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil
                ).height <= inner.height
                UIColor.black.setFill()
                if fits && !occupied.contains(where: { $0.intersects(rect) }) && abs(block.rotationAngle) < 0.18 {
                    UIBezierPath(roundedRect: rect, cornerRadius: 3).fill()
                    text.draw(with: inner, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
                    occupied.append(rect)
                } else {
                    let marker = String(index + 1) as NSString
                    let measure = marker.size(withAttributes: attrs)
                    let badge = CGRect(x: min(rect.minX, max(0, size.width - measure.width - 6)),
                                       y: min(rect.minY, max(0, size.height - measure.height - 4)),
                                       width: measure.width + 6, height: measure.height + 4)
                    UIBezierPath(roundedRect: badge, cornerRadius: 3).fill()
                    marker.draw(at: CGPoint(x: badge.minX + 3, y: badge.minY + 2), withAttributes: attrs)
                    occupied.append(badge)
                }
            }
        }
    }
}
