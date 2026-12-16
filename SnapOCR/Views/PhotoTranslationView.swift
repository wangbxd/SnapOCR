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
    @State private var versions: [ImageEditRevision] = []
    @State private var selectedVersionID: UUID?
    @State private var showVersions = false
    @State private var editingVersion: ImageEditRevision?
    @State private var replaceAll = true
    @State private var includedSegments: Set<UUID> = []
    @State private var providerOverride: AIProviderKind?
    @State private var textModels: [AIProviderKind: String] = [:]
    @State private var imageModels: [AIProviderKind: String] = [:]
    @State private var modelCatalogs: [AIProviderKind: FetchedModelCatalog] = [:]
    @State private var fetchingProviders: Set<AIProviderKind> = []
    @State private var confirmedTextProviders: Set<AIProviderKind> = []
    @State private var confirmedImageProviders: Set<AIProviderKind> = []
    @State private var translations: [String] = []
    @State private var showingOriginal = false
    @State private var confirmCloud = false
    @State private var confirmAIInpaint = false
    @State private var message: String?
    @State private var task: Task<Void, Never>?
    @State private var aiInpaintTask: Task<Void, Never>?
    @State private var isOfflineTranslating = false
    @State private var saving = false
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var showEvalContributionSheet = false
    @ObservedObject private var evalService = EvalSampleService.shared

    private var target: String { targetLanguage.displayName }
    private var working: Bool { task != nil || aiInpaintTask != nil || isOfflineTranslating || recognizing || saving }
    private var canTranslate: Bool { !working && image != nil && !blocks.isEmpty }
    private var provider: AIProviderKind { providerOverride ?? aiStore.selectedProvider }
    private var configuration: AIProviderConfig {
        var config = aiStore.config(for: provider)
        config.chatModel = textModels[provider] ?? config.chatModel
        config.imageEditModel = imageModels[provider] ?? config.imageEditModel
        return config
    }
    private var cloudConfigured: Bool { !aiStore.apiKey(for: provider).isEmpty }
    private var canAIInpaint: Bool { provider.supportsImageEditing && cloudConfigured }
    private var currentVersion: ImageEditRevision? { versions.first { $0.id == selectedVersionID } }
    private var displayedImage: UIImage? {
        showingOriginal || displayMode == .cleanList ? image : (currentVersion?.image ?? image)
    }

    private var translatedSegments: [(block: RecognizedTextBlock, text: String)] {
        zip(blocks, translations).compactMap { block, translation in
            let text = translation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text != block.originalText.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            return (block, text)
        }
    }

    private var replacementSegments: [(block: RecognizedTextBlock, text: String)] {
        replaceAll ? translatedSegments : translatedSegments.filter { includedSegments.contains($0.block.id) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let shown = displayedImage {
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Button(action: openCamera) {
                                Label("拍照", systemImage: "camera.fill")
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

                            Button(action: openCrop) {
                                Label("裁剪", systemImage: "crop")
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Spacer()

                            if !translations.isEmpty || !versions.isEmpty {
                                Button {
                                    resetTranslation()
                                    versions = []
                                    confirmedTextProviders = []
                                    confirmedImageProviders = []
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
                        .disabled(working)

                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(red: 0.08, green: 0.09, blue: 0.13))
                            Image(uiImage: shown)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, minHeight: 190, maxHeight: 340)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .padding(10)
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                        )
                        .accessibilityLabel(showingOriginal || displayMode == .cleanList ? "原图" : "译文图")
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                } else {
                    // Redesigned hero empty state card
                    VStack(spacing: 16) {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [Color.cyan.opacity(0.28), Color.indigo.opacity(0.24)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 72, height: 72)
                            Image(systemName: "translate")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(
                                    LinearGradient(colors: [Color.cyan, Color.blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                                )
                        }

                        VStack(spacing: 6) {
                            Text("拍照或选图，全图智能翻译")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("14 种语言离线极速对照 · 支持 AI 无痕译图写回原图")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }

                        HStack(spacing: 12) {
                            Button(action: openCamera) {
                                Label("拍照译图", systemImage: "camera.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                            }
                            .buttonStyle(.borderedProminent)
                            .clipShape(Capsule())

                            Button(action: openGallery) {
                                Label("相册选图", systemImage: "photo.on.rectangle.angled")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                            }
                            .buttonStyle(.bordered)
                            .clipShape(Capsule())
                        }
                        .disabled(working)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                    .padding(.horizontal, 18)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }

                // Multi-language selector card (Source <-> Target)
                VStack(alignment: .leading, spacing: 10) {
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
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 34, height: 34)
                                .background(Color.accentColor.opacity(0.14), in: Circle())
                        }
                        .disabled(working)

                        Menu {
                            ForEach(TranslationLanguage.allCases) { lang in
                                Button(lang.displayName) { targetLanguage = lang }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(targetLanguage.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .disabled(working)
                    }
                    .onChange(of: sourceLanguage) { _, _ in resetTranslation() }
                    .onChange(of: targetLanguage) { _, _ in resetTranslation() }

                    HStack(spacing: 10) {
                        Button {
                            startOfflineTranslation()
                        } label: {
                            Label("系统离线翻译", systemImage: "bolt.shield.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.borderedProminent)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .disabled(!canTranslate)

                        Button {
                            if !cloudConfigured {
                                openAISettings()
                            } else if confirmedTextProviders.contains(provider) {
                                translateWithCloudAI()
                            } else {
                                confirmCloud = true
                            }
                        } label: {
                            Label(cloudConfigured ? "AI 翻译" : "配置 AI 翻译", systemImage: "sparkles")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.bordered)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .disabled(working || (cloudConfigured && !canTranslate))
                    }

                    Text("支持中/英/日/韩/法/德/西/俄等 14 种语言，首次下载离线包后可断网运行。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if recognizing { ProgressView("正在识别全图文字…") }
                if !recognizing && image != nil && blocks.isEmpty {
                    Text("未识别到文字，可以裁剪、重拍或换图。").foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("AI 翻译与译图模型")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    modelControls
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                if task != nil || aiInpaintTask != nil || isOfflineTranslating {
                    AIProgressBarView(
                        title: aiInpaintTask != nil
                            ? "正在用 \(provider.displayName) 将译文无痕写入图片…"
                            : (isOfflineTranslating ? "正在执行系统离线翻译…" : "正在调用 \(provider.displayName) 翻译文字…"),
                        estimatedSeconds: aiInpaintTask != nil ? 22 : (isOfflineTranslating ? 6 : 12),
                        onCancel: {
                            task?.cancel()
                            aiInpaintTask?.cancel()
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
                        replacementControls
                    }
                }
                if !versions.isEmpty {
                    versionControls
                    if evalService.inviteStatus.invited, image != nil, currentVersion != nil {
                        Button {
                            showEvalContributionSheet = true
                        } label: {
                            Label("贡献本次译图脱敏案例（仅局部裁剪）", systemImage: "doc.badge.plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if !translations.isEmpty {
                    ShareLink(item: translations.joined(separator: "\n")) { Label("分享整页译文", systemImage: "square.and.arrow.up") }
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                        if translations.indices.contains(index) {
                            HStack(alignment: .top, spacing: 8) {
                                if displayMode == .aiInpainted && !replaceAll &&
                                    translatedSegments.contains(where: { $0.block.id == block.id }) {
                                    Button {
                                        if !includedSegments.insert(block.id).inserted { includedSegments.remove(block.id) }
                                    } label: {
                                        Image(systemName: includedSegments.contains(block.id) ? "checkmark.circle.fill" : "circle")
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityLabel(includedSegments.contains(block.id) ? "取消第 \(index + 1) 段" : "选择第 \(index + 1) 段")
                                    .disabled(working)
                                }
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
        .confirmationDialog("将识别文字发送给\(provider.displayName)？", isPresented: $confirmCloud, titleVisibility: .visible) {
            Button("发送并翻译（本图不再重复提示）") {
                confirmedTextProviders.insert(provider)
                translateWithCloudAI()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只发送识别文字和段落编号，图片留在手机上。同一张图后续点击将直接翻译，如需重新确认可点顶部「新会话」。")
        }
        .confirmationDialog("使用\(provider.displayName)把译文无痕替换到图片？", isPresented: $confirmAIInpaint, titleVisibility: .visible) {
            Button("开始 AI 无痕译图") {
                confirmedImageProviders.insert(provider)
                generateAIInpaintedImage()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会将原图和所选段落的译文发送给\(provider.displayName)的\(configuration.imageEditModel)，共 \(replacementSegments.count) 段。")
        }
        .sheet(isPresented: $showEvalContributionSheet) {
            if let sourceImg = image, let firstBlock = replacementSegments.first?.block ?? blocks.first {
                let srcCrop = AIImageTextEditor.minimalCrop(from: sourceImg, block: firstBlock)
                let resCrop = currentVersion.map { AIImageTextEditor.minimalCrop(from: $0.image, block: firstBlock) }
                let origSnippet = replacementSegments.first?.block.originalText ?? firstBlock.originalText
                let transSnippet = replacementSegments.first?.text ?? translations.first ?? ""
                let historySteps = versions.enumerated().map { idx, ver in
                    EvalSessionStep(
                        step: idx + 1,
                        operation: ver.operation,
                        provider: ver.feedback.provider ?? "",
                        model: ver.feedback.model ?? "",
                        instruction: ver.instruction,
                        notice: ver.notice ?? ""
                    )
                }
                EvalContributionSheet(
                    sourceCrop: srcCrop,
                    resultCrop: resCrop,
                    originalText: origSnippet,
                    targetText: transSnippet,
                    engineUsed: "ai_translation",
                    provider: configuration.provider.rawValue,
                    model: configuration.imageEditModel,
                    defaultScene: .translation,
                    defaultOutcome: .success,
                    sessionHistory: historySteps
                )
            }
        }
        .sheet(isPresented: $showVersions) {
            if let image {
                ImageEditVersionGallery(original: image, canvas: currentVersion?.image ?? image, revisions: versions) { choice in
                    switch choice {
                    case .original:
                        showingOriginal = true
                    case .canvas:
                        showingOriginal = currentVersion == nil
                    case .revision(let id):
                        selectedVersionID = id
                        showingOriginal = false
                    }
                    displayMode = .aiInpainted
                }
            }
        }
        .sheet(item: $editingVersion) { version in
            TextEditSheet(
                sourceImage: version.image, sessionOriginal: image ?? version.image,
                revisions: $versions,
                block: RecognizedTextBlock(originalText: "", boundingBox: CGRect(x: 0, y: 0, width: 1, height: 1)),
                aiStore: aiStore,
                preferences: PersonalEditPreferences(provider: provider, model: configuration.imageEditModel),
                wholeImageOnly: true
            ) { _, edited, _ in
                selectedVersionID = versions.last(where: { $0.image === edited })?.id
                displayMode = .aiInpainted
                showingOriginal = false
            }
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

    private var modelControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("AI 服务商", selection: Binding(get: { provider }, set: { providerOverride = $0 })) {
                ForEach(AIProviderKind.allCases) { kind in
                    Text(aiStore.apiKey(for: kind).isEmpty ? "\(kind.displayName)（未配 Key）" : kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.menu)
            modelMenu("翻译模型", selected: configuration.chatModel,
                      models: modelCatalogs[provider]?.chatModels.filter {
                          let category = ModelCategory.classify($0)
                          return category == .language || category == .vision
                      } ?? [], image: false)
            if provider.supportsImageEditing {
                modelMenu("译图模型", selected: configuration.imageEditModel,
                          models: modelCatalogs[provider]?.imageModels ?? [], image: true)
            }
            if fetchingProviders.contains(provider) {
                ProgressView("正在读取模型列表…").font(.caption)
            }
        }
        .font(.subheadline)
        .disabled(working)
        .task(id: "\(provider.rawValue)|\(cloudConfigured)|\(configuration.baseURL)") {
            if modelCatalogs[provider] == nil && cloudConfigured { await fetchModels() }
        }
    }

    private func modelMenu(_ title: String, selected: String, models: [String], image: Bool) -> some View {
        let fallback = aiStore.config(for: provider)
        let saved = image ? fallback.imageEditModel : fallback.chatModel
        let choices = image
            ? ImageModelChoices.recent(models, for: provider, retaining: [selected, saved])
            : Array(Set(models.filter { !ModelCategory.isOlderSnapshot($0) } + [saved, selected])).filter { !$0.isEmpty }.sorted()
        return Menu {
            ForEach(choices, id: \.self) { model in
                Button {
                    if image { imageModels[provider] = model } else { textModels[provider] = model }
                } label: {
                    if model == selected {
                        Label(model, systemImage: "checkmark")
                    } else {
                        Text(model)
                    }
                }
            }
            if cloudConfigured {
                Button("刷新模型列表", systemImage: "arrow.clockwise") { Task { await fetchModels() } }
            }
        } label: {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(selected).lineLimit(2).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .padding(.vertical, 5)
        }
    }

    @MainActor
    private func fetchModels() async {
        let config = configuration
        let key = aiStore.apiKey(for: config.provider)
        guard !key.isEmpty else { return }
        guard fetchingProviders.insert(config.provider).inserted else { return }
        defer { fetchingProviders.remove(config.provider) }
        do {
            let catalog = try await AIServiceClient.fetchAvailableModels(config: config, apiKey: key)
            try Task.checkCancellation()
            modelCatalogs[config.provider] = catalog
        } catch {
            guard !Task.isCancelled, provider == config.provider else { return }
            message = "暂未读取到模型列表，仍可使用已配置的模型。"
        }
    }

    private var replacementControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("替换范围", selection: $replaceAll) {
                Text("全部替换").tag(true)
                Text("分段替换").tag(false)
            }
            .pickerStyle(.segmented)
            if !replaceAll {
                HStack {
                    Text("在下方勾选段落（已选 \(replacementSegments.count) 段）")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("全选") { includedSegments = Set(translatedSegments.map { $0.block.id }) }
                    Button("清空") { includedSegments = [] }
                }
                .font(.caption)
            }
            Button {
                if !canAIInpaint {
                    if !cloudConfigured { openAISettings() }
                    else { message = "请选择已配置的图像编辑服务商。" }
                } else if confirmedImageProviders.contains(provider) {
                    generateAIInpaintedImage()
                } else {
                    confirmAIInpaint = true
                }
            } label: {
                Label(canAIInpaint ? "生成译图（\(replacementSegments.count) 段）" : "设置译图服务商", systemImage: "wand.and.stars")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
            .disabled(canAIInpaint && replacementSegments.isEmpty)
        }
        .disabled(working)
    }

    private var versionControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("译图历史 · \(versions.count) 版", systemImage: "clock.arrow.circlepath") {
                    showVersions = true
                }
                if let version = currentVersion {
                    Button("继续修改这版", systemImage: "wand.and.stars") { editingVersion = version }
                        .disabled(!canAIInpaint)
                }
            }
            .buttonStyle(.bordered)
            if displayMode == .aiInpainted, currentVersion != nil {
                Toggle("查看原图", isOn: $showingOriginal)
            }
            if let original = image, let version = currentVersion {
                Menu("保存到相册", systemImage: "square.and.arrow.down") {
                    Button("保存译图") { save(version.image, message: "译图已保存。") }
                    Button("保存原图") { save(original, message: "原图已保存。") }
                    Button("原图与译图合成一张") {
                        save(Self.comparisonImage(original: original, result: version.image), message: "原图和译图对照已保存。")
                    }
                }
            }
        }
        .disabled(working)
    }

    private func resetTranslation() {
        translations = []
        includedSegments = []
        replaceAll = true
        selectedVersionID = nil
        displayMode = .cleanList
        showingOriginal = false
        message = nil
    }

    private func save(_ image: UIImage, message success: String) {
        saving = true
        PhotoLibrarySaver.save(image) { status in
            DispatchQueue.main.async {
                saving = false
                switch status {
                case .success: message = success
                case .failure(let error): message = error.localizedDescription
                }
            }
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
        guard isOfflineTranslating, image != nil, !blocks.isEmpty else {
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
            resetTranslation()
            translations = output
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
        guard image != nil, !blocks.isEmpty, !working else { return }
        let input = blocks.map(\.originalText)
        let target = self.target
        let config = configuration
        let key = aiStore.apiKey(for: config.provider)
        message = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let translated = try await AIServiceClient.translatePhoto(texts: input, target: target, config: config, apiKey: key)
                try Task.checkCancellation()
                resetTranslation()
                translations = translated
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
        guard let image, canAIInpaint, !working else { return }
        let selected = replacementSegments
        guard !selected.isEmpty else { return }
        let config = configuration
        let key = aiStore.apiKey(for: config.provider)
        let selectedBlocks = selected.map(\.block)
        let selectedIDs = Set(selectedBlocks.map(\.id))
        let protected = blocks.filter { !selectedIDs.contains($0.id) }
        let partial = !replaceAll
        let language = targetLanguage.displayName
        let changes = selected.map { "把「\($0.block.originalText)」替换为「\($0.text)」" }.joined(separator: "\n")
        let translationPolicy = AgentPolicyStore.shared.policy(for: .translation)
        let translationLocal = AgentPolicyStore.shared.localParams(for: .translation)
        let prompt = """
        \(translationPolicy.promptTemplate)
        保持照片构图、画布宽高比（\(Int(image.size.width)):\(Int(image.size.height))）、材质、光影和标识。只替换以下文字，其余文字保持原样。译文太长时缩小字号或换行，尽量留在原字所在位置。
        \(changes)
        """
        let rects = Self.editRegions(selectedBlocks, within: image.size, localParams: translationLocal)
        guard !rects.isEmpty else {
            message = "所选段落的位置不在图片内，请重新识别。"
            return
        }
        let mask = config.provider == .doubao ? nil : Self.buildMask(for: image, rects: rects, forWanx: config.provider == .wanx)
        message = nil
        aiInpaintTask = Task { @MainActor in
            defer { aiInpaintTask = nil }
            do {
                let generated = try await AIServiceClient.editImage(
                    image: image, mask: mask, prompt: prompt, config: config, apiKey: key, wholeImage: true
                )
                try Task.checkCancellation()
                let result: UIImage
                if partial {
                    let originalRatio = image.size.width / image.size.height
                    let generatedRatio = generated.size.width / generated.size.height
                    guard abs(generatedRatio / originalRatio - 1) < 0.05 else {
                        message = "模型返回的图片比例与原图不同，无法对齐选中的段落。请换一个译图模型重试。"
                        return
                    }
                    result = Self.composite(generated, onto: image, rects: rects, protecting: protected)
                } else {
                    result = generated
                }
                var feedback = EditFeedbackRecord(engine: "译图")
                feedback.provider = config.provider.displayName
                feedback.model = config.imageEditModel
                let version = ImageEditRevision(image: result, replacement: nil,
                                                instruction: "\(language) · \(partial ? "所选" : "全部") \(selected.count) 段",
                                                feedback: feedback, notice: nil)
                versions.append(version)
                selectedVersionID = version.id
                displayMode = .aiInpainted
                showingOriginal = false
                message = "译图已生成，可继续修改或保存。"
                HapticFeedback.success()
            } catch {
                guard !Task.isCancelled else { return }
                message = "AI 译图失败：\(error.localizedDescription)"
            }
        }
    }

    private static func editRegions(
        _ blocks: [RecognizedTextBlock],
        within size: CGSize,
        localParams: LocalRenderParams = .defaultParams(for: .translation)
    ) -> [CGRect] {
        let bounds = CGRect(origin: .zero, size: size)
        let minPad = CGFloat(max(2, localParams.bgSampleMarginPx))
        let padRatioX = max(0.25, min(0.70, 0.35 + CGFloat(localParams.featherRatio)))
        let padRatioY = max(0.16, min(0.45, 0.14 + CGFloat(localParams.featherRatio)))
        return blocks.map {
            let rect = $0.rect(in: size)
            return rect.insetBy(dx: -max(minPad, rect.height * padRatioX), dy: -max(minPad * 0.6, rect.height * padRatioY)).intersection(bounds)
        }.filter { !$0.isEmpty }
    }

    private static func buildMask(for image: UIImage, rects: [CGRect], forWanx: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(CGRect(origin: .zero, size: image.size))
            cg.setFillColor(UIColor.white.cgColor)
            if !forWanx { cg.setBlendMode(.clear) }
            cg.fill(rects)
        }
    }

    private static func composite(
        _ generated: UIImage, onto original: UIImage, rects: [CGRect], protecting blocks: [RecognizedTextBlock]
    ) -> UIImage {
        let bounds = CGRect(origin: .zero, size: original.size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = original.scale
        return UIGraphicsImageRenderer(size: original.size, format: format).image { context in
            original.draw(in: bounds)
            let cg = context.cgContext
            cg.clip(to: rects)
            // Restore unselected text even when OCR rectangles overlap.
            for block in blocks {
                let exclusion = block.rect(in: original.size).intersection(bounds)
                guard !exclusion.isEmpty, rects.contains(where: { $0.intersects(exclusion) }) else { continue }
                let remaining = CGMutablePath()
                remaining.addRect(bounds)
                remaining.addRect(exclusion)
                cg.addPath(remaining)
                cg.clip(using: .evenOdd)
            }
            generated.draw(in: bounds)
        }
    }

    private static func comparisonImage(original: UIImage, result: UIImage) -> UIImage {
        let originals = [("原图", original), ("译图", result)]
        let ratios = originals.map { $0.1.size.height / $0.1.size.width }
        let naturalWidth = max(original.size.width * original.scale, result.size.width * result.scale)
        let width = max(1, min(2200, naturalWidth, 6000 / ratios.reduce(0, +)))
        let heights = ratios.map { width * $0 }
        let header = max(28, width * 0.036)
        let size = CGSize(width: width, height: heights.reduce(0, +) + header * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: size))
            var y: CGFloat = 0
            for (index, entry) in originals.enumerated() {
                (entry.0 as NSString).draw(at: CGPoint(x: header * 0.32, y: y + header * 0.12), withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: header * 0.55), .foregroundColor: UIColor.black
                ])
                entry.1.draw(in: CGRect(x: 0, y: y + header, width: width, height: heights[index]))
                y += heights[index] + header
            }
        }
    }
}
