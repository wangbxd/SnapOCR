import SwiftUI
import Translation
import UIKit

struct PhotoTranslationView: View {
    let image: UIImage?
    let blocks: [RecognizedTextBlock]
    let recognizing: Bool
    @ObservedObject var aiStore: AIProviderStore
    let openCamera: () -> Void
    let openGallery: () -> Void
    let openAISettings: () -> Void

    @State private var toChinese = true
    @State private var result: UIImage?
    @State private var translations: [String] = []
    @State private var showingOriginal = false
    @State private var confirmCloud = false
    @State private var message: String?
    @State private var task: Task<Void, Never>?
    @State private var isOfflineTranslating = false
    @State private var saving = false
    @State private var translationConfig: TranslationSession.Configuration?

    private var target: String { toChinese ? "简体中文" : "英语" }
    private var working: Bool { task != nil || isOfflineTranslating || recognizing || saving }
    private var canTranslate: Bool { !working && image != nil && !blocks.isEmpty }
    private var cloudConfigured: Bool { !aiStore.apiKey(for: aiStore.selectedProvider).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button(action: openCamera) { Label("拍照", systemImage: "camera") }
                        .buttonStyle(.borderedProminent)
                    Button(action: openGallery) { Label("相册选图", systemImage: "photo.on.rectangle") }
                        .buttonStyle(.bordered)
                }
                .disabled(working)
                if let image {
                    Image(uiImage: showingOriginal ? image : (result ?? image))
                        .resizable().scaledToFit().frame(maxWidth: .infinity)
                        .accessibilityLabel(showingOriginal || result == nil ? "原图" : "译文覆盖图")
                }
                Picker("翻译方向", selection: $toChinese) {
                    Text("英语 → 中文").tag(true)
                    Text("中文 → 英语").tag(false)
                }
                .pickerStyle(.segmented)
                .disabled(working)
                .onChange(of: toChinese) { _, _ in
                    result = nil
                    translations = []
                    message = nil
                }
                Text("基于 Apple 系统离线翻译，首次使用由系统引导下载语言包，之后可断网运行。")
                    .font(.caption).foregroundStyle(.secondary)
                if recognizing { ProgressView("正在识别全图文字…") }
                if !recognizing && image != nil && blocks.isEmpty {
                    Text("未识别到文字，可以重拍或换图。").foregroundStyle(.secondary)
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
                if task != nil || isOfflineTranslating { ProgressView("正在翻译…") }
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
        isOfflineTranslating = true
        message = "正在准备系统离线语言包…"
        let source = Locale.Language(identifier: toChinese ? "en" : "zh-Hans")
        let target = Locale.Language(identifier: toChinese ? "zh-Hans" : "en")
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
        let direction = toChinese
        defer { isOfflineTranslating = false }

        do {
            try await session.prepareTranslation()
            let pattern = direction ? "[A-Za-z]" : "[㐀-鿿]"
            var requests: [TranslationSession.Request] = []
            var output = snapshotBlocks.map(\.originalText)

            for (index, block) in snapshotBlocks.enumerated() {
                if block.originalText.range(of: pattern, options: .regularExpression) != nil {
                    requests.append(TranslationSession.Request(sourceText: block.originalText, clientIdentifier: String(index)))
                }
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
            message = "系统离线翻译完成。标有编号的位置可在下方查看完整译文。"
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
