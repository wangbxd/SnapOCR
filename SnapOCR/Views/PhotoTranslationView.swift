import SwiftUI
import UIKit
import MLKitTranslate
import MLKitCommon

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
    @State private var saving = false
    @State private var usedOfflineModel = false
    @State private var showTranslationNotice = false

    private var target: String { toChinese ? "简体中文" : "英语" }
    private var working: Bool { task != nil || recognizing || saving }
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
                if result != nil && !showingOriginal && usedOfflineModel {
                    googleAttribution
                }
                Picker("翻译方向", selection: $toChinese) {
                    Text("英语 → 中文").tag(true)
                    Text("中文 → 英语").tag(false)
                }
                .pickerStyle(.segmented)
                .disabled(working)
                .onChange(of: toChinese) { _ in
                    result = nil
                    translations = []
                    message = nil
                }
                Text("首次需联网下载语言包，下载后可离线翻译。")
                    .font(.caption).foregroundStyle(.secondary)
                if recognizing { ProgressView("正在识别全图文字…") }
                if !recognizing && image != nil && blocks.isEmpty {
                    Text("未识别到文字，可以重拍或换图。").foregroundStyle(.secondary)
                }
                HStack {
                    Button("使用 Google 离线翻译") { translate(cloud: false) }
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
                if task != nil { ProgressView("正在翻译…") }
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
                    if usedOfflineModel { googleAttribution }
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
            Button("发送并翻译") { translate(cloud: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只发送识别文字和段落编号，图片留在手机上。文字较多时会分批提交，费用由所选服务商计算。")
        }
        .alert("自动翻译说明", isPresented: $showTranslationNotice) {
            Button("确定", role: .cancel) {}
        } message: {
            Text("本功能的离线译文由 Google 提供。Google 不对译文的准确性、可靠性、适销性、特定用途适用性和不侵权作任何明示或默示保证。")
        }
        .onDisappear { task?.cancel() }
    }

    private var googleAttribution: some View {
        Button {
            showTranslationNotice = true
        } label: {
            Image("GoogleTranslateAttribution")
                .accessibilityLabel("由 Google 翻译提供，查看自动翻译说明")
                .padding(4)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func translate(cloud: Bool) {
        guard let image, !blocks.isEmpty, task == nil else { return }
        let input = blocks.map(\.originalText)
        let direction = toChinese
        let target = self.target
        let provider = aiStore.selectedProvider
        let key = aiStore.apiKey(for: provider)
        let config = aiStore.config(for: provider)
        message = cloud ? nil : "正在准备本地语言包，首次下载需要 Wi-Fi。"
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let translated: [String]
                if cloud {
                    translated = try await AIServiceClient.translatePhoto(texts: input, target: target, config: config, apiKey: key)
                } else {
                    translated = try await Self.translateLocally(input, toChinese: direction)
                }
                try Task.checkCancellation()
                result = Self.render(image, blocks: blocks, translations: translated)
                translations = translated
                usedOfflineModel = !cloud
                showingOriginal = false
                message = cloud ? "AI 翻译完成。标有编号的位置可在下方查看。" :
                    "标有编号的位置可在下方查看完整译文。"
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                message = cloud ? "云端翻译失败。\(error.localizedDescription)" :
                    "离线翻译失败。若语言包尚未下载，请连接 Wi-Fi 后重试。"
            }
        }
    }

    private static func translateLocally(_ texts: [String], toChinese: Bool) async throws -> [String] {
        let options = TranslatorOptions(sourceLanguage: toChinese ? .english : .chinese,
                                        targetLanguage: toChinese ? .chinese : .english)
        let translator = Translator.translator(options: options)
        let conditions = ModelDownloadConditions(allowsCellularAccess: false, allowsBackgroundDownloading: false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            translator.downloadModelIfNeeded(with: conditions) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        var output: [String] = []
        for text in texts {
            try Task.checkCancellation()
            let pattern = toChinese ? "[A-Za-z]" : "[㐀-鿿]"
            guard text.range(of: pattern, options: .regularExpression) != nil else {
                output.append(text)
                continue
            }
            let translated: String = try await withCheckedThrowingContinuation { continuation in
                translator.translate(text) { translation, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let translation, !translation.isEmpty { continuation.resume(returning: translation) }
                    else { continuation.resume(throwing: PhotoTranslationError.invalidResult) }
                }
            }
            output.append(translated)
        }
        return output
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
