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

enum PhotoTranslationDisplayMode: String, CaseIterable, Identifiable {
    case cleanList = "清爽对照"
    case aiInpainted = "AI 无痕译图"

    var id: String { rawValue }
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
    @State private var displayMode: PhotoTranslationDisplayMode = .cleanList
    @State private var softOverlayResult: UIImage?
    @State private var aiInpaintedResult: UIImage?
    @State private var translations: [String] = []
    @State private var showingOriginal = false
    @State private var confirmCloud = false
    @State private var confirmAIInpaint = false
    @State private var hasConfirmedCloudInSession = false
    @State private var hasConfirmedInpaintInSession = false
    @State private var message: String?
    @State private var task: Task<Void, Never>?
    @State private var aiInpaintTask: Task<Void, Never>?
    @State private var isOfflineTranslating = false
    @State private var saving = false
    @State private var translationConfig: TranslationSession.Configuration?

    private var target: String { targetLanguage.displayName }
    private var working: Bool { task != nil || aiInpaintTask != nil || isOfflineTranslating || recognizing || saving }
    private var canTranslate: Bool { !working && image != nil && !blocks.isEmpty }
    private var cloudConfigured: Bool { !aiStore.apiKey(for: aiStore.selectedProvider).isEmpty }
    private var canAIInpaint: Bool { aiStore.selectedProvider.supportsImageEditing && cloudConfigured }

    private var displayedImage: UIImage? {
        guard let image else { return nil }
        if showingOriginal { return image }
        switch displayMode {
        case .cleanList:
            return image
        case .aiInpainted:
            return aiInpaintedResult ?? image
        }
    }

    private var exportableResultImage: UIImage? {
        aiInpaintedResult
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button(action: openCamera) {
                            Label("拍照", systemImage: "camera")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button(action: openGallery) {
                            Label("相册", systemImage: "photo.on.rectangle")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if image != nil {
                            Button(action: openCrop) {
                                Label("裁剪", systemImage: "crop")
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if !translations.isEmpty || hasConfirmedCloudInSession {
                            Button {
                                task?.cancel()
                                task = nil
                                aiInpaintTask?.cancel()
                                aiInpaintTask = nil
                                isOfflineTranslating = false
                                translationConfig = nil
                                softOverlayResult = nil
                                aiInpaintedResult = nil
                                translations = []
                                hasConfirmedCloudInSession = false
                                hasConfirmedInpaintInSession = false
                                message = "已开启新会话，请重新选择翻译方式。"
                            } label: {
                                Label("新会话", systemImage: "arrow.counterclockwise")
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .disabled(working)
                if let shown = displayedImage {
                    Image(uiImage: shown)
                        .resizable().scaledToFit().frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel(showingOriginal || displayMode == .cleanList ? "原图" : "译文图")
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
                    softOverlayResult = nil
                    aiInpaintedResult = nil
                    translations = []
                    message = nil
                }
                .onChange(of: targetLanguage) { _, _ in
                    softOverlayResult = nil
                    aiInpaintedResult = nil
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
                        if !cloudConfigured {
                            openAISettings()
                        } else if hasConfirmedCloudInSession {
                            translateWithCloudAI()
                        } else {
                            confirmCloud = true
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(working || (cloudConfigured && !canTranslate))
                }
                // Inline AI Provider & Model Selector
                HStack(spacing: 8) {
                    Text("AI 服务商:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Menu {
                        ForEach(AIProviderKind.allCases) { kind in
                            Button {
                                aiStore.selectedProvider = kind
                            } label: {
                                let hasKey = !aiStore.apiKey(for: kind).isEmpty
                                Label(
                                    hasKey ? kind.displayName : "\(kind.displayName)（未配 Key）",
                                    systemImage: aiStore.selectedProvider == kind ? "checkmark" : ""
                                )
                            }
                        }
                        Divider()
                        Button("前往 AI 详细配置…") { openAISettings() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(aiStore.selectedProvider.displayName)
                                .font(.caption)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .disabled(working)

                    Button {
                        openAISettings()
                    } label: {
                        HStack(spacing: 3) {
                            Text(aiStore.activeConfig.chatModel)
                                .font(.caption2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .disabled(working)

                    Spacer(minLength: 0)
                }
                if task != nil || aiInpaintTask != nil || isOfflineTranslating {
                    AIProgressBarView(
                        title: aiInpaintTask != nil
                            ? "正在用 \(aiStore.selectedProvider.displayName) 将译文无痕写入图片…"
                            : (isOfflineTranslating ? "正在执行系统离线翻译…" : "正在调用 \(aiStore.selectedProvider.displayName) 翻译文字…"),
                        estimatedSeconds: aiInpaintTask != nil ? 22 : (isOfflineTranslating ? 6 : 12),
                        onCancel: {
                            task?.cancel()
                            task = nil
                            aiInpaintTask?.cancel()
                            aiInpaintTask = nil
                            isOfflineTranslating = false
                            translationConfig = nil
                            message = "已取消当前操作。"
                        }
                    )
                }
                if !translations.isEmpty {
                    Picker("展示方式", selection: $displayMode) {
                        ForEach(PhotoTranslationDisplayMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(working)

                    if displayMode == .aiInpainted {
                        if aiStore.selectedProvider == .wanx {
                            Text("提示：通义万相 wanx2.1 对多字中文重绘易出现笔画变形，建议切至「豆包（火山引擎）」效果更佳。")
                                .font(.caption2)
                                .foregroundStyle(Color.orange)
                        }
                        if aiInpaintedResult == nil {
                            Button {
                                if !canAIInpaint {
                                    openAISettings()
                                } else if hasConfirmedInpaintInSession {
                                    generateAIInpaintedImage()
                                } else {
                                    confirmAIInpaint = true
                                }
                            } label: {
                                Label(
                                    canAIInpaint ? "用 AI 把译文无痕替换到原图" : "配置支持修图的 AI 服务商",
                                    systemImage: "wand.and.stars"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.indigo)
                            .disabled(working)
                        } else {
                            Button {
                                if hasConfirmedInpaintInSession {
                                    generateAIInpaintedImage()
                                } else {
                                    confirmAIInpaint = true
                                }
                            } label: {
                                Label("重新生成 AI 译图", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .disabled(working)
                        }
                    }

                    if displayMode != .cleanList, exportableResultImage != nil {
                        Toggle("查看原图", isOn: $showingOriginal)
                    }
                    if let saveTarget = exportableResultImage {
                        Button("保存译图副本") {
                            saving = true
                            PhotoLibrarySaver.save(saveTarget) { status in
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
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if !translations.isEmpty {
                    ShareLink(item: translations.joined(separator: "\n")) { Label("分享整页译文", systemImage: "square.and.arrow.up") }
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                        if translations.indices.contains(index) {
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(index + 1). \(block.originalText)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(translations[index])
                                        .font(.subheadline)
                                        .textSelection(.enabled)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    UIPasteboard.general.string = translations[index]
                                    message = "已复制第 \(index + 1) 段译文。"
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
            .padding(.horizontal)
        }
        .confirmationDialog("将识别文字发送给\(aiStore.selectedProvider.displayName)？", isPresented: $confirmCloud, titleVisibility: .visible) {
            Button("发送并翻译（本图不再重复提示）") {
                hasConfirmedCloudInSession = true
                translateWithCloudAI()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只发送识别文字和段落编号，图片留在手机上。同一张图后续点击将直接翻译，如需重新确认可点顶部「新会话」。")
        }
        .confirmationDialog("使用\(aiStore.selectedProvider.displayName)把译文无痕替换到图片？", isPresented: $confirmAIInpaint, titleVisibility: .visible) {
            Button("开始 AI 无痕译图") {
                hasConfirmedInpaintInSession = true
                generateAIInpaintedImage()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会将当前图片和对照译文发送给\(aiStore.selectedProvider.displayName)图像编辑模型，直接把原图文字自然重绘为\(targetLanguage.displayName)。")
        }
        .translationTask(translationConfig) { session in
            await runOfflineTranslation(using: session)
        }
        .onDisappear {
            task?.cancel()
            aiInpaintTask?.cancel()
            isOfflineTranslating = false
        }
    }

    @MainActor
    private func startOfflineTranslation() {
        guard image != nil, !blocks.isEmpty, !working else { return }
        let inferredSource: TranslationLanguage
        if let explicit = sourceLanguage {
            inferredSource = explicit
        } else {
            let joined = blocks.map(\.originalText).joined()
            let hasChinese = joined.range(of: "[㐀-鿿]", options: .regularExpression) != nil
            inferredSource = hasChinese ? .zhHans : .en
        }
        if inferredSource == targetLanguage {
            message = "源语言和目标语言相同（均为\(targetLanguage.displayName)），请切换目标语言后再试。"
            return
        }
        isOfflineTranslating = true
        message = "正在准备系统离线语言包…"
        let source = inferredSource.localeLanguage
        let target = targetLanguage.localeLanguage
        if translationConfig?.source == source, translationConfig?.target == target {
            translationConfig?.invalidate()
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
            softOverlayResult = Self.render(currentImage, blocks: snapshotBlocks, translations: output)
            aiInpaintedResult = nil
            translations = output
            displayMode = .cleanList
            showingOriginal = false
            message = "系统离线翻译完成（目标：\(targetLanguage.displayName)）。可切换上方「AI 无痕译图」直接把译文写入原图。"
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
                softOverlayResult = Self.render(image, blocks: blocks, translations: translated)
                aiInpaintedResult = nil
                translations = translated
                displayMode = .cleanList
                showingOriginal = false
                message = "AI 翻译完成。可切换上方「AI 无痕译图」直接把译文写入原图。"
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                message = "云端翻译失败。\(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func generateAIInpaintedImage() {
        guard let image, !blocks.isEmpty, !translations.isEmpty, !working else { return }
        let provider = aiStore.selectedProvider
        guard provider.supportsImageEditing else {
            message = "\(provider.displayName) 暂不支持图像编辑，请切换至豆包或 ChatGPT。"
            return
        }
        let key = aiStore.apiKey(for: provider)
        guard !key.isEmpty else {
            message = "请先配置 \(provider.displayName) 的 API Key。"
            return
        }
        let config = aiStore.config(for: provider)
        let pairs = zip(blocks, translations).enumerated().compactMap { idx, pair -> String? in
            let src = pair.0.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
            let dst = pair.1.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !src.isEmpty, !dst.isEmpty, src != dst else { return nil }
            return "\(idx + 1). 将「\(src)」自然替换为「\(dst)」"
        }
        guard !pairs.isEmpty else {
            message = "没有需要替换的译文内容。"
            return
        }

        let prompt = """
        请保持原图的背景、材质、光影、透视与构图完全不变，仅将图中的原有文字自然无痕地替换为以下\(targetLanguage.displayName)译文，尽量匹配原字的字体风格、颜色与排版位置：
        \(pairs.joined(separator: "\n"))
        """

        let maskImage: UIImage? = (provider == .doubao) ? nil : Self.buildAllBlocksMask(for: image, blocks: blocks, forWanx: provider == .wanx)
        message = nil

        aiInpaintTask = Task { @MainActor in
            defer { aiInpaintTask = nil }
            do {
                let edited = try await AIServiceClient.editImage(
                    image: image,
                    mask: maskImage,
                    prompt: prompt,
                    config: config,
                    apiKey: key
                )
                try Task.checkCancellation()
                aiInpaintedResult = edited
                displayMode = .aiInpainted
                showingOriginal = false
                message = "AI 无痕译图生成完成，可切换「查看原图」对比或保存副本。"
                HapticFeedback.success()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                message = "AI 无痕译图失败：\(error.localizedDescription)"
            }
        }
    }

    private static func buildAllBlocksMask(for image: UIImage, blocks: [RecognizedTextBlock], forWanx: Bool) -> UIImage {
        let size = image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            if forWanx {
                UIColor.black.setFill()
                cg.fill(CGRect(origin: .zero, size: size))
                UIColor.white.setFill()
                for block in blocks {
                    let r = block.rect(in: size).insetBy(dx: -8, dy: -6)
                    cg.fill(r)
                }
            } else {
                UIColor.black.setFill()
                cg.fill(CGRect(origin: .zero, size: size))
                cg.setBlendMode(.clear)
                for block in blocks {
                    let r = block.rect(in: size).insetBy(dx: -8, dy: -6)
                    cg.fill(r)
                }
            }
        }
    }

    private static func render(_ image: UIImage, blocks: [RecognizedTextBlock], translations: [String]) -> UIImage {
        let size = image.size
        let minFont = max(8, min(size.width, size.height) * 0.015)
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
                let inner = rect.insetBy(dx: 4, dy: 2)
                let text = translation as NSString
                let font = min(28, max(minFont, rect.height * 0.48))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: font, weight: .semibold),
                    .foregroundColor: UIColor.white
                ]
                let textBounds = text.boundingRect(
                    with: CGSize(width: max(1, inner.width), height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil
                )
                let fits = !inner.isEmpty && textBounds.height <= inner.height
                UIColor(white: 0.08, alpha: 0.72).setFill()
                if fits && !occupied.contains(where: { $0.intersects(rect) }) && abs(block.rotationAngle) < 0.18 {
                    let pill = CGRect(
                        x: rect.minX,
                        y: rect.minY,
                        width: min(rect.width, textBounds.width + 10),
                        height: min(rect.height, textBounds.height + 6)
                    )
                    UIBezierPath(roundedRect: pill, cornerRadius: 6).fill()
                    text.draw(with: pill.insetBy(dx: 4, dy: 2), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
                    occupied.append(pill)
                } else {
                    let marker = String(index + 1) as NSString
                    let measure = marker.size(withAttributes: attrs)
                    let badge = CGRect(x: min(rect.minX, max(0, size.width - measure.width - 8)),
                                       y: min(rect.minY, max(0, size.height - measure.height - 6)),
                                       width: measure.width + 8, height: measure.height + 6)
                    UIBezierPath(roundedRect: badge, cornerRadius: 6).fill()
                    marker.draw(at: CGPoint(x: badge.minX + 4, y: badge.minY + 3), withAttributes: attrs)
                    occupied.append(badge)
                }
            }
        }
    }
}
