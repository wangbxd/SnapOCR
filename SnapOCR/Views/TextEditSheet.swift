import SwiftUI
import UIKit

struct ImageEditRevision: Identifiable {
    let id = UUID()
    let image: UIImage
    let replacement: String?
    let instruction: String
    let feedback: EditFeedbackRecord
    let notice: String?
    var scene: EvalSceneTag? = nil
    var editSession: UUID? = nil

    var operation: String {
        if feedback.engine == "本地" { return "本地改字" }
        if feedback.engine == "译图" { return "译图" }
        return replacement == nil ? "整图精修" : "局部 AI"
    }
}

struct TextEditSheet: View {
    let sourceImage: UIImage
    let sessionOriginal: UIImage
    let block: RecognizedTextBlock
    @ObservedObject var aiStore: AIProviderStore
    let onApplyResult: (String?, UIImage, EditFeedbackRecord) -> Void
    private let wholeImageOnly: Bool
    private let inferredScene: EvalSceneTag
    @State private var sceneOverride: EvalSceneTag?
    @State private var editSession = UUID()
    private var textScene: EvalSceneTag { sceneOverride ?? inferredScene }

    private var scenePicker: some View {
        Picker("改字场景", selection: $sceneOverride) {
            Text("自动 · \(inferredScene.displayName)").tag(nil as EvalSceneTag?)
            ForEach(EvalSceneTag.textScenes) { scene in
                Text(scene.displayName).tag(Optional(scene))
            }
        }
        .pickerStyle(.menu)
        .disabled(isRunningAI || isPreparingLocal)
    }

    private enum Input: Hashable { case replacement, instruction }
    @FocusState private var focusedInput: Input?
    @State private var wholeImage: Bool
    @State private var provider: AIProviderKind
    @State private var preferredModel: String?

    @Environment(\.dismiss) private var dismiss

    @State private var newText: String
    @State private var engineMode: ImageEditEngineMode = .local
    @State private var analyzeStyle = false
    @State private var alternateProvider: AIProviderKind?
    @State private var alternateModel: String?
    @State private var imageModelCatalogs: [AIProviderKind: [String]] = [:]
    @State private var loadingCatalogs: Set<AIProviderKind> = []
    @State private var useAIFallback = false
    @State private var recommendations: [String] = []
    @State private var analyzingRecommendations = false
    @State private var recommendationTask: Task<Void, Never>?
    @State private var lastWholeRequest: (image: UIImage, instruction: String)?
    @State private var autoMatchStyle = true
    @State private var onlyReplaceChangedPart: Bool = true
    @State private var fontSizeScale: Double = 1.0
    @State private var fontWeight: ReplacementFontWeight = .semibold
    @State private var fontFamily: ReplacementFontFamily = .system
    @State private var alignment: ReplacementTextAlignment = .center
    @State private var letterSpacing: Double = 0.0
    @State private var rotationDegrees: Double = 0.0
    @State private var italicSkew: Double = 0.0
    @State private var blendSoftness: Double = 0.35
    @State private var textOpacity: Double = 0.94
    @State private var useCustomColor: Bool = false
    @State private var pickedColor: Color = .white
    @State private var gradientEnabled: Bool = false
    @State private var gradientEndColor: Color = .orange
    @State private var strokeEnabled: Bool = false
    @State private var strokeColor: Color = .black
    @State private var strokeWidth: Double = 2.0
    @State private var shadowEnabled: Bool = false
    @State private var neonGlowEnabled: Bool = false
    @State private var offsetX: Double = 0.0
    @State private var offsetY: Double = 0.0

    @State private var hasUserEdited: Bool = false
    @State private var previewImage: UIImage?
    @State private var isRenderingPreview: Bool = false
    @State private var showOriginalCompare: Bool = false
    @State private var zoomToTarget: Bool = true
    @State private var showFullScreenPreview: Bool = false
    @State private var previewTask: Task<Void, Never>?
    @State private var showAISettings: Bool = false
    @State private var showAPIKeyGuide: Bool = false

    // Inline AI generation state (stays inside sheet, no jump-out!)
    @State private var isRunningAI: Bool = false
    @State private var aiProgressText: String = "正在调用 AI 无痕精修…"
    @Binding private var revisions: [ImageEditRevision]
    @State private var selectedRevision: UUID?
    @State private var isUsingOriginal = false
    @State private var showRevisionGallery = false
    @State private var isPreparingLocal = false
    @State private var hasPendingLocalDraft = false
    @State private var aiErrorMessage: String?
    @State private var aiStyleInstruction: String = ""
    @State private var aiTask: Task<Void, Never>?
    @State private var showEvalContributionSheet: Bool = false
    @ObservedObject private var evalService = EvalSampleService.shared

    init(
        sourceImage: UIImage,
        sessionOriginal: UIImage,
        revisions: Binding<[ImageEditRevision]>,
        block: RecognizedTextBlock,
        aiStore: AIProviderStore,
        initialText: String? = nil,
        preferences: PersonalEditPreferences? = nil,
        inferredScene: EvalSceneTag? = nil,
        wholeImageOnly: Bool = false,
        onApplyResult: @escaping (String?, UIImage, EditFeedbackRecord) -> Void
    ) {
        self.sourceImage = sourceImage
        self.sessionOriginal = sessionOriginal
        self._revisions = revisions
        self.block = block
        self.aiStore = aiStore
        self.inferredScene = inferredScene ?? EvalSceneTag.inferTextScene(block.currentText)
        self.wholeImageOnly = wholeImageOnly
        self.onApplyResult = onApplyResult
        let selected = preferences?.provider ?? aiStore.selectedProvider
        _provider = State(initialValue: selected)
        _preferredModel = State(initialValue: preferences?.model)
        _wholeImage = State(initialValue: wholeImageOnly)
        _newText = State(initialValue: initialText ?? block.currentText)
        if let preferences {
            _fontFamily = State(initialValue: preferences.font.flatMap(ReplacementFontFamily.init(rawValue:)) ?? .system)
            _analyzeStyle = State(initialValue: preferences.analyzeStyle ?? false)
            _autoMatchStyle = State(initialValue: preferences.autoMatchStyle ?? true)
            if initialText == nil && preferences.preferAI == true && !aiStore.apiKey(for: preferences.provider ?? aiStore.selectedProvider).isEmpty {
                _engineMode = State(initialValue: .ai)
            }
        }
        if wholeImageOnly {
            _engineMode = State(initialValue: .ai)
            _zoomToTarget = State(initialValue: false)
        }
    }

    private var activeProvider: AIProviderKind {
        provider
    }

    private var activeEditConfig: AIProviderConfig {
        var config = aiStore.config(for: activeProvider)
        if let preferredModel, !preferredModel.isEmpty,
           !(activeProvider == .openAI && preferredModel == "gpt-image-1") {
            config.imageEditModel = preferredModel
        }
        return config
    }

    private var revision: ImageEditRevision? { revisions.first { $0.id == selectedRevision } }
    private var selectedBase: UIImage { revision?.image ?? (isUsingOriginal ? sessionOriginal : sourceImage) }
    private var aiNoticeMessage: String? { revision?.notice }
    private var aiPreviewTitle: String {
        if let index = revisions.firstIndex(where: { $0.id == selectedRevision }) {
            return "第 \(index + 1) 版 · \(revisions[index].operation)"
        }
        return isUsingOriginal ? "原图" : "当前画布"
    }
    private var canGenerate: Bool {
        guard !isRunningAI, !isPreparingLocal, activeProvider.supportsImageEditing, hasActiveAPIKey else { return false }
        if wholeImage { return !aiStyleInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && newText != block.currentText
    }

    private var hasActiveAPIKey: Bool {
        !aiStore.apiKey(for: activeProvider).isEmpty
    }

    private var configuredEditors: [AIProviderKind] {
        AIProviderKind.allCases.filter { $0.supportsImageEditing && !aiStore.apiKey(for: $0).isEmpty }
    }

    private var localFallbackProvider: AIProviderKind? {
        configuredEditors.contains(activeProvider) ? activeProvider : configuredEditors.first
    }

    private var backupConfig: AIProviderConfig? {
        guard let alternateProvider, configuredEditors.contains(alternateProvider) else { return nil }
        var config = aiStore.config(for: alternateProvider)
        if let alternateModel { config.imageEditModel = alternateModel }
        return alternateProvider != activeProvider || config.imageEditModel != activeEditConfig.imageEditModel ? config : nil
    }

    private var currentStyle: TextReplacementStyle {
        TextReplacementStyle(
            onlyReplaceChangedPart: onlyReplaceChangedPart,
            fontSizeScale: CGFloat(fontSizeScale),
            fontWeight: fontWeight,
            fontFamily: fontFamily,
            alignment: alignment,
            letterSpacing: CGFloat(letterSpacing),
            rotationDegrees: CGFloat(rotationDegrees),
            italicSkew: CGFloat(italicSkew),
            customColor: useCustomColor ? UIColor(pickedColor) : nil,
            gradientEnabled: gradientEnabled,
            gradientEndColor: UIColor(gradientEndColor),
            strokeEnabled: strokeEnabled,
            strokeColor: UIColor(strokeColor),
            strokeWidth: CGFloat(strokeWidth),
            shadowEnabled: shadowEnabled,
            neonGlowEnabled: neonGlowEnabled,
            offsetX: CGFloat(offsetX),
            offsetY: CGFloat(offsetY),
            blendSoftness: CGFloat(blendSoftness),
            textOpacity: CGFloat(textOpacity),
            autoMatchStyle: autoMatchStyle
        )
    }

    private var styleChangeToken: String {
        [
            textScene.rawValue,
            "\(autoMatchStyle)", "\(onlyReplaceChangedPart)", "\(fontSizeScale)",
            fontWeight.rawValue, fontFamily.rawValue, alignment.rawValue,
            "\(letterSpacing)", "\(rotationDegrees)", "\(italicSkew)",
            "\(blendSoftness)", "\(textOpacity)", "\(useCustomColor)",
            "\(pickedColor)", "\(gradientEnabled)", "\(gradientEndColor)",
            "\(strokeEnabled)", "\(strokeColor)", "\(strokeWidth)",
            "\(shadowEnabled)", "\(neonGlowEnabled)", "\(offsetX)", "\(offsetY)"
        ].joined(separator: "|")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if focusedInput == nil {
                    livePreviewCanvas
                        .frame(height: 215)
                        .background(Color(.systemGroupedBackground))
                    aiStatusBanner
                    Divider()
                }

                ScrollViewReader { scroll in
                    editControlsForm
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of: focusedInput) { _, input in
                            if let input { scroll.scrollTo(input, anchor: .center) }
                        }
                }

                if focusedInput == nil { bottomActionBar }
            }
            .navigationTitle(engineMode == .ai && wholeImage ? "整图 AI 精修" : "原位改字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        previewTask?.cancel()
                        aiTask?.cancel()
                        dismiss()
                    }
                }
                if focusedInput != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("确认") {
                            focusedInput = nil
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .fontWeight(.semibold)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("确认") {
                        focusedInput = nil
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showAISettings) {
                AICenterView(store: aiStore, showDoneButton: true)
                    .onDisappear {
                        provider = aiStore.selectedProvider
                        preferredModel = nil
                    }
            }
            .sheet(isPresented: $showAPIKeyGuide) {
                APIKeyGuideView(initialProvider: activeProvider)
            }
            .sheet(isPresented: $showEvalContributionSheet) {
                let isWhole = wholeImage || revision?.replacement == nil
                let srcCrop = isWhole ? sessionOriginal : AIImageTextEditor.minimalCrop(from: sourceImage, block: block)
                let prevCrop: UIImage? = (isWhole && revisions.count > 1) ? sourceImage : nil
                let resCrop: UIImage? = isWhole ? (revision?.image ?? activeDisplayedFullImage) : revision.map { AIImageTextEditor.minimalCrop(from: $0.image, block: block) }
                let historySteps = revisions.enumerated().map { idx, rev in
                    EvalSessionStep(
                        step: idx + 1,
                        operation: rev.operation,
                        provider: rev.feedback.provider ?? "",
                        model: rev.feedback.model ?? "",
                        instruction: rev.instruction,
                        notice: rev.notice ?? ""
                    )
                }
                EvalContributionSheet(
                    sourceCrop: srcCrop,
                    previousCrop: prevCrop,
                    resultCrop: resCrop,
                    originalText: isWhole ? "" : block.currentText,
                    targetText: isWhole ? "" : (revision?.replacement ?? newText),
                    engineUsed: revision?.feedback.engine == "AI" ? "ai" : "local",
                    provider: revision?.feedback.provider ?? activeProvider.rawValue,
                    model: revision?.feedback.model ?? aiStore.config(for: activeProvider).imageEditModel,
                    defaultScene: isWhole ? .photoGlobal : (revision?.scene ?? textScene),
                    defaultOutcome: aiErrorMessage != nil ? .failed : (aiNoticeMessage != nil ? .wrongText : .success),
                    sessionHistory: historySteps
                )
            }
            .fullScreenCover(isPresented: $showFullScreenPreview) {
                FullScreenImagePreview(
                    originalImage: sessionOriginal,
                    editedImage: activeDisplayedFullImage
                )
            }
            .sheet(isPresented: $showRevisionGallery) {
                ImageEditVersionGallery(original: sessionOriginal, canvas: sourceImage, revisions: revisions) { choice in
                    selectedRevision = nil
                    isUsingOriginal = false
                    switch choice {
                    case .original: isUsingOriginal = true
                    case .canvas: break
                    case .revision(let id): selectedRevision = id
                    }
                    // Historical images may have different OCR locations; use the whole-image path.
                    if !wholeImage && (isUsingOriginal || selectedRevision != nil) {
                        engineMode = .ai
                        wholeImage = true
                    }
                    showOriginalCompare = false
                    aiErrorMessage = nil
                }
            }
            .onChange(of: newText) { _, _ in
                aiErrorMessage = nil
                triggerUserEditPreview()
            }
            .onChange(of: engineMode) { previous, _ in
                if previous == .local {
                    hasPendingLocalDraft = canUseLocalEdit && revision == nil
                }
                aiErrorMessage = nil
                if engineMode == .local, hasUserEdited { scheduleLivePreview() }
            }
            .onChange(of: styleChangeToken) { _, _ in
                triggerUserEditPreview()
            }
            .onDisappear {
                previewTask?.cancel()
                aiTask?.cancel()
                recommendationTask?.cancel()
            }
        }
    }

    @ViewBuilder
    private var aiStatusBanner: some View {
        if let aiError = aiErrorMessage {
            let isBillingHint = aiError.contains("欠费") || aiError.contains("余额") || aiError.contains("额度")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.red)
                    Text(aiError)
                        .font(.caption)
                        .foregroundStyle(Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                if isBillingHint, let billingURL = activeProvider.billingURL {
                    Link(destination: billingURL) {
                        Label("打开 \(activeProvider.displayName) 官方账单", systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.semibold))
                    }
                }
                if evalService.inviteStatus.invited {
                    Button {
                        showEvalContributionSheet = true
                    } label: {
                        Label(wholeImage ? "贡献脱敏失败案例" : "贡献脱敏失败案例（仅局部裁剪）", systemImage: "doc.badge.plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.red.opacity(0.08))
        } else if let aiNotice = aiNoticeMessage {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.orange)
                    Text(aiNotice)
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                if evalService.inviteStatus.invited {
                    Button {
                        showEvalContributionSheet = true
                    } label: {
                        Label("贡献脱敏案例帮助改进", systemImage: "doc.badge.plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.1))
        } else if revision?.editSession == editSession && evalService.inviteStatus.invited && (wholeImage || revision?.replacement != nil) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color.teal)
                Text("受邀评测模式")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    showEvalContributionSheet = true
                } label: {
                    Label("贡献脱敏案例", systemImage: "doc.badge.plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.teal.opacity(0.08))
        }
    }

    private var editControlsForm: some View {
        Form {
                if !(engineMode == .ai && wholeImage) {
                    Section("文字替换") {
                        LabeledContent("原文字") {
                            Text(block.originalText)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            TextField("输入要替换的新文字", text: $newText)
                                .focused($focusedInput, equals: .replacement)
                                .id(Input.replacement)
                                .onSubmit { focusedInput = nil }
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)

                            if focusedInput == .replacement {
                                Button("确认") {
                                    focusedInput = nil
                                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }

                        if engineMode == .local && !block.charBoxes.isEmpty {
                            Toggle("仅替换改动的字（保留未改动原图字体）", isOn: $onlyReplaceChangedPart)
                                .font(.subheadline)
                        }
                    }
                }

                    if !revisions.isEmpty { revisionHistory }

                    Section("修图方式") {
                        if !wholeImageOnly {
                            Picker("修图引擎", selection: $engineMode) {
                                ForEach(ImageEditEngineMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .disabled(isRunningAI || isPreparingLocal)
                        }

                        if engineMode == .local || !wholeImage { scenePicker }
                        if engineMode == .local {
                            if let localFallbackProvider {
                                Toggle("本地核验失败时用 AI 兜底", isOn: $useAIFallback)
                                    .disabled(isPreparingLocal)
                                if useAIFallback {
                                    Text("仅在本地生成失败或文字核验未通过时，向 \(localFallbackProvider.displayName) 发送局部图，最多重绘两次。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Button("用 AI 重做这行", systemImage: "wand.and.stars") {
                                    startLocalFallback()
                                }
                                .disabled(newText.isEmpty || newText == block.currentText || isPreparingLocal)
                            }
                            Text("适合平面印刷字极速修改；浮雕/凹凸/金属反光等立体材质建议切至「AI 无痕精修」。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            aiEngineStatusCard
                        }
                    }

                    if engineMode == .local {
                        Section("艺术字与排版") {
                            Toggle("自动匹配原字的粗细、描边与斜度", isOn: $autoMatchStyle)
                            Picker("字体风格", selection: $fontFamily) {
                                ForEach(ReplacementFontFamily.allCases) { family in
                                    Text(family.rawValue).tag(family)
                                }
                            }

                            Picker("字体粗细", selection: $fontWeight) {
                                ForEach(ReplacementFontWeight.allCases) { weight in
                                    Text(weight.rawValue).tag(weight)
                                }
                            }
                            .disabled(autoMatchStyle)

                            Picker("对齐方式", selection: $alignment) {
                                ForEach(ReplacementTextAlignment.allCases) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)

                            sliderRow(
                                title: "字号缩放",
                                valueText: "\(Int(fontSizeScale * 100))%",
                                value: $fontSizeScale,
                                range: 0.6...1.6,
                                step: 0.05
                            )

                            sliderRow(
                                title: "字间距",
                                valueText: String(format: "%.0f", letterSpacing),
                                value: $letterSpacing,
                                range: -4.0...16.0,
                                step: 0.5
                            )

                            sliderRow(
                                title: "艺术斜体倾斜",
                                valueText: String(format: "%+.0f%%", italicSkew * 100),
                                value: $italicSkew,
                                range: -0.35...0.35,
                                step: 0.05
                            )
                            .disabled(autoMatchStyle)
                        }

                        Section("角度与位置微调") {
                            sliderRow(
                                title: "旋转角度微调",
                                valueText: String(format: "%+.0f°", rotationDegrees),
                                value: $rotationDegrees,
                                range: -45.0...45.0,
                                step: 1.0
                            )

                            sliderRow(
                                title: "水平微调",
                                valueText: String(format: "%.0f%%", offsetX * 100),
                                value: $offsetX,
                                range: -0.4...0.4,
                                step: 0.02
                            )

                            sliderRow(
                                title: "垂直微调",
                                valueText: String(format: "%.0f%%", offsetY * 100),
                                value: $offsetY,
                                range: -0.4...0.4,
                                step: 0.02
                            )
                        }

                        Section("艺术字特效与自然融合") {
                            Toggle("自定义文字颜色", isOn: $useCustomColor)
                            if useCustomColor {
                                ColorPicker("文字主色", selection: $pickedColor, supportsOpacity: false)
                            }

                            Toggle("双色渐变艺术字", isOn: $gradientEnabled)
                            if gradientEnabled {
                                ColorPicker("渐变尾色", selection: $gradientEndColor, supportsOpacity: false)
                            }

                            Toggle("文字外描边（包装 / 海报）", isOn: $strokeEnabled)
                                .disabled(autoMatchStyle)
                            if strokeEnabled && !autoMatchStyle {
                                ColorPicker("描边颜色", selection: $strokeColor, supportsOpacity: false)
                                sliderRow(
                                    title: "描边粗细",
                                    valueText: String(format: "%.1f", strokeWidth),
                                    value: $strokeWidth,
                                    range: 0.5...5.0,
                                    step: 0.5
                                )
                            }

                            Toggle("立体阴影", isOn: $shadowEnabled)
                            Toggle("霓虹外发光", isOn: $neonGlowEnabled)

                            sliderRow(
                                title: "自然柔和度（匹配虚焦）",
                                valueText: "\(Int(blendSoftness * 100))%",
                                value: $blendSoftness,
                                range: 0.0...1.0,
                                step: 0.05
                            )

                            sliderRow(
                                title: "文字融合透明度",
                                valueText: "\(Int(textOpacity * 100))%",
                                value: $textOpacity,
                                range: 0.60...1.0,
                                step: 0.02
                            )
                        }
                    }
                }
    }

    private var activeDisplayedFullImage: UIImage {
        if engineMode == .ai {
            return selectedBase
        }
        return previewImage ?? sourceImage
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if engineMode == .local {
                    Button {
                        finishLocalEdit(continueWithAI: false)
                    } label: {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                            Text("应用本地修改")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canUseLocalEdit || isPreparingLocal)
                    Button {
                        finishLocalEdit(continueWithAI: true)
                    } label: {
                        Text("接着精修").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canUseLocalEdit || isPreparingLocal)
                } else {
                    Button {
                        runInlineAIEdit()
                    } label: {
                        Label(revision == nil ? "开始 AI 精修" : (wholeImage ? "继续修改" : "重新生成"),
                              systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(!canGenerate)

                    if let revision, wholeImage || revision.replacement == newText {
                        Button {
                            EditFeedbackLog.record(revision.feedback, as: .confirmed)
                            onApplyResult(nil, revision.image, revision.feedback)
                            dismiss()
                        } label: {
                            Label("确认应用", systemImage: "checkmark.circle.fill")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRunningAI)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
        }
    }

    private var canUseLocalEdit: Bool {
        (hasUserEdited || newText != block.currentText) && !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    private func finishLocalEdit(continueWithAI: Bool) {
        guard canUseLocalEdit, !isPreparingLocal else { return }
        previewTask?.cancel()
        let text = newText
        let style = currentStyle
        let feedback = EditFeedbackRecord(engine: "本地")
        isPreparingLocal = true
        previewTask = Task {
            defer { isPreparingLocal = false }
            do {
                let image = try await LocalImageTextEditor(scene: textScene).replaceText(
                    in: sourceImage, target: block, newText: text, style: style
                )
                try Task.checkCancellation()
                if useAIFallback && !continueWithAI && !configuredEditors.isEmpty && text != block.currentText {
                    let valid = (try? await AIImageTextEditor.verifyLocalEdit(image, target: block, replacement: text)) ?? false
                    try Task.checkCancellation()
                    if !valid {
                        isPreparingLocal = false
                        startLocalFallback()
                        return
                    }
                }
                let result = ImageEditRevision(image: image, replacement: text, instruction: "",
                                               feedback: feedback, notice: nil, scene: textScene, editSession: editSession)
                revisions.append(result)
                if continueWithAI {
                    selectedRevision = result.id
                    isUsingOriginal = false
                    showOriginalCompare = false
                    wholeImage = true
                    engineMode = .ai
                } else {
                    EditFeedbackLog.record(feedback, as: .confirmed)
                    onApplyResult(text, image, feedback)
                    dismiss()
                }
            } catch {
                guard !Task.isCancelled else { return }
                if useAIFallback && !continueWithAI && !configuredEditors.isEmpty && newText != block.currentText {
                    isPreparingLocal = false
                    startLocalFallback()
                } else {
                    aiErrorMessage = error.localizedDescription
                }
            }
        }
    }

    @MainActor
    private func startLocalFallback() {
        if let configured = localFallbackProvider, configured != activeProvider {
            provider = configured
            preferredModel = nil
        }
        wholeImage = false
        engineMode = .ai
        runInlineAIEdit()
    }

    @MainActor
    private func runInlineAIEdit(retry: Bool = false) {
        let last = retry && wholeImage ? lastWholeRequest : nil
        guard canGenerate || (last != nil && !isRunningAI && activeProvider.supportsImageEditing && hasActiveAPIKey) else { return }
        isRunningAI = true
        aiErrorMessage = nil
        aiProgressText = "正在调用 \(activeProvider.displayName) 重绘…"

        let requestScene = textScene
        let isWholeImage = wholeImage
        let base = last?.image ?? (isWholeImage ? selectedBase : sourceImage)
        let config = activeEditConfig
        let replacement = newText
        let style = currentStyle
        let instruction = last?.instruction ?? aiStyleInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if isWholeImage { lastWholeRequest = (base, instruction) }
        let backup = backupConfig
        let clock = ContinuousClock()
        let startedAt = clock.now
        var feedback = EditFeedbackRecord(engine: "AI")
        feedback.provider = config.provider.displayName
        feedback.model = config.imageEditModel

        func appendRevision(_ image: UIImage, ocr: String, notice: String? = nil) {
            let duration = startedAt.duration(to: clock.now).components
            feedback.milliseconds = Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
            feedback.ocr = ocr
            let result = ImageEditRevision(image: image, replacement: isWholeImage ? nil : replacement,
                                  instruction: instruction, feedback: feedback, notice: notice,
                                  scene: requestScene, editSession: editSession)
            revisions.append(result)
            selectedRevision = result.id
            isUsingOriginal = false
            showOriginalCompare = false
            if isWholeImage { aiStyleInstruction = "" }
        }

        let editor = AIImageTextEditor(
            store: aiStore,
            scene: requestScene,
            analyzeStyle: analyzeStyle,
            fallbackConfig: backup,
            configOverride: config,
            styleInstruction: instruction,
            onModelUsed: { used in
                feedback.provider = used.provider.displayName
                feedback.model = used.imageEditModel
            },
            onProgress: { hint in aiProgressText = hint }
        )
        let apiKey = aiStore.apiKey(for: config.provider)

        aiTask = Task {
            defer {
                isRunningAI = false
                aiTask = nil
            }
            do {
                let edited: UIImage
                if isWholeImage {
                    do {
                        edited = try await AIServiceClient.editWholeImage(
                            image: base, instruction: instruction, config: config, apiKey: apiKey
                        )
                    } catch {
                        try Task.checkCancellation()
                        guard let backup else { throw error }
                        feedback.provider = backup.provider.displayName
                        feedback.model = backup.imageEditModel
                        aiProgressText = "正在使用备用模型重试…"
                        edited = try await AIServiceClient.editWholeImage(
                            image: base, instruction: instruction, config: backup, apiKey: aiStore.apiKey(for: backup.provider)
                        )
                    }
                } else {
                    edited = try await editor.replaceText(in: base, target: block, newText: replacement, style: style)
                }
                try Task.checkCancellation()
                appendRevision(edited, ocr: isWholeImage ? "not_applicable" : "matched")
                HapticFeedback.success()
            } catch ImageTextEditError.needsUserConfirmation(let candidate, let notice) {
                guard !Task.isCancelled else { return }
                appendRevision(candidate, ocr: "unreadable", notice: notice)
            } catch ImageTextEditError.needsTextReview(let candidate) {
                guard !Task.isCancelled else { return }
                appendRevision(candidate, ocr: "unreadable", notice: "设备 OCR 读不清目标文字，请放大核对。")
            } catch {
                guard !Task.isCancelled else { return }
                EditFeedbackLog.record(feedback, as: .failed)
                aiErrorMessage = error.localizedDescription
            }
        }
    }

    private var revisionHistory: some View {
        Button {
            showRevisionGallery = true
        } label: {
            Label("图片历史 · \(revisions.count) 版", systemImage: "clock.arrow.circlepath")
        }
        .disabled(isRunningAI || isPreparingLocal)
    }

    // MARK: - Live Preview Canvas (Tap to Full-Screen Zoom + Close-Up + Before/After)

    private var livePreviewCanvas: some View {
        ZStack {
            let fullImage = showOriginalCompare ? sessionOriginal : activeDisplayedFullImage
            let displayImage = zoomToTarget && !(engineMode == .ai && wholeImage) ? croppedTargetPreview(from: fullImage) : fullImage

            Image(uiImage: displayImage)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .onTapGesture {
                    showFullScreenPreview = true
                }

            if isRunningAI {
                ZStack {
                    Color.black.opacity(0.45)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    AIProgressBarView(
                        title: aiProgressText,
                        estimatedSeconds: 18,
                        darkSurface: true,
                        onCancel: {
                            aiTask?.cancel()
                        }
                    )
                    .padding(.horizontal, 24)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            VStack {
                HStack(spacing: 8) {
                    Text(
                        showOriginalCompare ? "原图对比" :
                        (engineMode == .ai ? aiPreviewTitle :
                        (hasUserEdited ? "实时预览" : "原图（点图全屏）"))
                    )
                        .font(.caption2)
                        .fontWeight(.medium)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())

                    Spacer()

                    Button {
                        showFullScreenPreview = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)

                    if !(engineMode == .ai && wholeImage) {
                        Button {
                            zoomToTarget.toggle()
                        } label: {
                            Label(zoomToTarget ? "看全图" : "局部放大", systemImage: zoomToTarget ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
                                .font(.caption2)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if engineMode == .local && hasUserEdited {
                        Button {
                            showOriginalCompare.toggle()
                        } label: {
                            Label(showOriginalCompare ? "看改后" : "对比原图", systemImage: "eye")
                                .font(.caption2)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                Spacer()

                if isRenderingPreview {
                    HStack(spacing: 6) {
                        ProgressView()
                            .scaleEffect(0.75)
                        Text("更新预览...")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private func croppedTargetPreview(from image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let pixelSize = CGSize(width: cg.width, height: cg.height)
        let targetRect = block.rect(in: pixelSize)

        let marginX = max(targetRect.width * 0.9, pixelSize.width * 0.14)
        let marginY = max(targetRect.height * 2.4, pixelSize.height * 0.12)
        let cropRect = targetRect
            .insetBy(dx: -marginX, dy: -marginY)
            .intersection(CGRect(origin: .zero, size: pixelSize))
            .integral

        guard cropRect.width > 10, cropRect.height > 10,
              let croppedCG = cg.cropping(to: cropRect) else {
            return image
        }
        return UIImage(cgImage: croppedCG, scale: image.scale, orientation: .up)
    }

    private var editModelControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("修图服务商", selection: Binding(get: { activeProvider }, set: {
                provider = $0
                preferredModel = nil
            })) {
                ForEach(AIProviderKind.allCases.filter { $0.supportsImageEditing || $0 == activeProvider }) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.menu)
            Picker("修图模型", selection: Binding(get: { activeEditConfig.imageEditModel }, set: { preferredModel = $0 })) {
                ForEach(models(for: activeProvider, selected: activeEditConfig.imageEditModel), id: \.self) { model in
                    Text(model).tag(model)
                }
            }
            .pickerStyle(.menu)
            if hasActiveAPIKey {
                Button("刷新模型列表", systemImage: "arrow.clockwise") {
                    Task { await fetchImageModels(activeProvider) }
                }
                .font(.caption)
                .disabled(loadingCatalogs.contains(activeProvider))
            }

            if !configuredEditors.isEmpty {
                Menu {
                    Button(wholeImage ? "不自动重试" : "原模型重试") {
                        alternateProvider = nil
                        alternateModel = nil
                    }
                    ForEach(configuredEditors) { kind in
                        let saved = aiStore.config(for: kind).imageEditModel
                        Menu(kind.displayName) {
                            ForEach(models(for: kind, selected: saved), id: \.self) { model in
                                Button(model) {
                                    alternateProvider = kind
                                    alternateModel = model
                                }
                            }
                            Button("刷新这个服务商的模型") { Task { await fetchImageModels(kind) } }
                        }
                    }
                } label: {
                    Label(backupConfig.map { "备用模型 · \($0.imageEditModel)" } ??
                        (wholeImage ? "备用模型 · 未选" : "备用模型 · 原模型重试"), systemImage: "arrow.triangle.branch")
                        .font(.subheadline)
                }

                if let backupConfig {
                    Text("当前请求失败\(wholeImage ? "" : "或文字核验未通过")时，会用 \(backupConfig.provider.displayName) 的备用模型重试。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(isRunningAI || isPreparingLocal)
        .task(id: activeProvider) {
            if imageModelCatalogs[activeProvider] == nil { await fetchImageModels(activeProvider) }
        }
    }

    private func models(for provider: AIProviderKind, selected: String) -> [String] {
        let saved = aiStore.config(for: provider).imageEditModel
        return ImageModelChoices.recent(imageModelCatalogs[provider] ?? [], for: provider, retaining: [selected, saved])
    }

    @MainActor
    private func fetchImageModels(_ provider: AIProviderKind) async {
        let key = aiStore.apiKey(for: provider)
        guard !key.isEmpty, loadingCatalogs.insert(provider).inserted else { return }
        defer { loadingCatalogs.remove(provider) }
        do {
            let catalog = try await AIServiceClient.fetchAvailableModels(config: aiStore.config(for: provider), apiKey: key)
            try Task.checkCancellation()
            imageModelCatalogs[provider] = catalog.imageModels
        } catch {
            // Keep the configured models available when the catalog endpoint fails.
        }
    }

    private var editSuggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            let uniqueSuggestions = Array(NSOrderedSet(array: recommendations).compactMap { $0 as? String })
            ForEach(uniqueSuggestions, id: \.self) { suggestion in
                let trimmedCurrent = aiStyleInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                let isSelected = trimmedCurrent.contains(suggestion)
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        if isSelected {
                            let parts = trimmedCurrent
                                .components(separatedBy: CharacterSet(charactersIn: "；;\n"))
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty && $0 != suggestion }
                            aiStyleInstruction = parts.joined(separator: "；")
                        } else if trimmedCurrent.isEmpty {
                            aiStyleInstruction = suggestion
                        } else {
                            let cleanExisting = trimmedCurrent.trimmingCharacters(in: CharacterSet(charactersIn: "；;。 "))
                            aiStyleInstruction = "\(cleanExisting)；\(suggestion)"
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                                .foregroundStyle(isSelected ? Color.indigo : Color.accentColor)
                                .padding(.top, 2)
                            Text(suggestion)
                                .font(.subheadline)
                                .foregroundStyle(isSelected ? Color.indigo : Color.primary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        recommendations.removeAll { $0 == suggestion }
                        if aiStyleInstruction.trimmingCharacters(in: .whitespacesAndNewlines) == suggestion {
                            aiStyleInstruction = ""
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary.opacity(0.7))
                            .padding(.top, 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除该条推荐")
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isSelected ? Color.indigo.opacity(0.10) : Color(.tertiarySystemGroupedBackground))
                )
            }
            Button {
                analyzeCurrentImage()
            } label: {
                Label(analyzingRecommendations ? "正在分析图片…" : "用 AI 分析图片并建议", systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 2)
            }
            .buttonStyle(.plain)
            .disabled(!hasActiveAPIKey || analyzingRecommendations)
            if hasActiveAPIKey {
                Text("点击某条建议即可单独选用，点右侧 × 可删除；点击上方按钮可让视觉模型生成新建议。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .disabled(isRunningAI || isPreparingLocal)
        .task(id: ObjectIdentifier(selectedBase)) {
            recommendationTask?.cancel()
            let base = selectedBase
            let suggestions = await localSuggestions(for: base)
            if !Task.isCancelled, selectedBase === base { recommendations = suggestions }
        }
    }

    private func localSuggestions(for image: UIImage) async -> [String] {
        let editedText = revisions.last(where: { $0.image === image })?.replacement
        guard let result = try? await TextRecognizer.recognize(from: image), !Task.isCancelled else {
            return ["改善主体清晰度和光线，保留原有构图与内容。"]
        }
        if let editedText, AIImageTextEditor.hasAbnormalWordGap(result.blocks, expected: editedText) {
            return ["把「\(editedText)」中的异常空白合拢，保留原字形和其余内容。"]
        }
        var suggestions: [String] = []
        if let editedText {
            suggestions.append("核对「\(editedText)」，修复缺字和留白，让文字自然紧接。")
        }
        if result.blocks.contains(where: { abs($0.rotationAngle) > 0.12 }) {
            suggestions.append("校正画面中文字区域的倾斜，保留原文字和标识。")
        }
        if let text = result.blocks.first?.currentText {
            suggestions.append("增强「\(text.prefix(24))」所在区域的清晰度，保留原有文字。")
        }
        return suggestions.isEmpty ? ["改善主体清晰度和光线，保留原有构图与内容。"] : suggestions
    }

    @MainActor
    private func analyzeCurrentImage() {
        let base = selectedBase
        let config = activeEditConfig
        let key = aiStore.apiKey(for: config.provider)
        analyzingRecommendations = true
        recommendationTask = Task {
            defer { analyzingRecommendations = false }
            do {
                let result = try await AIServiceClient.suggestImageEdits(image: base, config: config, apiKey: key)
                try Task.checkCancellation()
                if selectedBase === base { recommendations.append(contentsOf: result) }
            } catch {
                if !Task.isCancelled { aiErrorMessage = "视觉分析暂不可用，可使用本机建议或直接输入要求。" }
            }
        }
    }

    private var aiEngineStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            editModelControls

            if !activeProvider.supportsImageEditing {
                Text("\(activeProvider.displayName) 暂不支持直接修图，请切换至「豆包（火山引擎）」或「ChatGPT」。")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            } else if !hasActiveAPIKey {
                Text("尚未填写 \(activeProvider.displayName) 的 API Key，请先配置后再使用。")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            } else {
                if !wholeImage && activeProvider == .wanx && DashScopeImageRoute(model: activeEditConfig.imageEditModel) == .legacyMasked {
                    Text("提示：通义万相 wanx2.1 对中文笔画重绘易变形，中文改字建议优先使用「豆包（火山引擎）」。")
                        .font(.caption2)
                        .foregroundStyle(Color.orange)
                }
            }

            if !wholeImageOnly {
                Picker("AI 修改范围", selection: $wholeImage) {
                    Text("局部改字").tag(false)
                    Text("整图精修").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(isRunningAI)
                .onChange(of: wholeImage) { _, _ in
                    showOriginalCompare = false
                    aiErrorMessage = nil
                    if wholeImage, hasPendingLocalDraft, revision == nil, !isUsingOriginal {
                        hasPendingLocalDraft = false
                        finishLocalEdit(continueWithAI: true)
                    }
                }
            }

            if let revision, let model = revision.feedback.model, let used = revision.feedback.provider {
                Text("预览由 \(used) · \(model) 生成")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .trailing, spacing: 6) {
                TextField(wholeImage ? "输入整图修改要求（如：把背景改成天蓝色）" : "可选微调要求（如：文字更粗一点）",
                          text: $aiStyleInstruction, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($focusedInput, equals: .instruction)
                    .id(Input.instruction)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isRunningAI)

                if focusedInput == .instruction {
                    Button("确认输入") {
                        focusedInput = nil
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if wholeImage {
                editSuggestions
                if lastWholeRequest != nil {
                    Button("用当前模型重试上一轮", systemImage: "arrow.clockwise") { runInlineAIEdit(retry: true) }
                        .disabled(isRunningAI || !hasActiveAPIKey || !activeProvider.supportsImageEditing)
                }
                Text("整张图和要求将发送至当前服务商。在历史中选一版，可从该版本继续修改。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !wholeImage {
                if newText == block.currentText {
                    Text("局部改字需要填写不同的替换文字。换背景等要求请选择「整图精修」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("视觉风格诊断（额外调用模型）", isOn: $analyzeStyle)
                    .disabled(!activeProvider.supportsImageEditing || !hasActiveAPIKey)

            }

            HStack(spacing: 8) {
                Button {
                    showAISettings = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                        Text("管理 API Key")
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    showAPIKeyGuide = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.rectangle")
                        Text("获取教程")
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    // MARK: - Debounced Live Rendering (Only After User Edits)

    private func triggerUserEditPreview() {
        hasUserEdited = true
        scheduleLivePreview()
    }

    private func scheduleLivePreview() {
        previewTask?.cancel()
        guard engineMode == .local else {
            isRenderingPreview = false
            return
        }

        let textSnapshot = newText
        let styleSnapshot = currentStyle
        let baseImg = sourceImage
        let targetBlock = block
        let sceneSnapshot = textScene

        previewTask = Task {
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                isRenderingPreview = true
            }

            let editor = LocalImageTextEditor(scene: sceneSnapshot)
            if let rendered = try? await editor.replaceText(
                in: baseImg,
                target: targetBlock,
                newText: textSnapshot,
                style: styleSnapshot
            ), !Task.isCancelled {
                await MainActor.run {
                    previewImage = rendered
                    isRenderingPreview = false
                }
            } else if !Task.isCancelled {
                await MainActor.run {
                    isRenderingPreview = false
                }
            }
        }
    }
}

enum ImageEditVersionChoice: Hashable {
    case original, canvas, revision(UUID)
}

struct ImageEditVersionGallery: View {
    let original: UIImage
    let canvas: UIImage
    let revisions: [ImageEditRevision]
    let onSelect: (ImageEditVersionChoice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: ImageEditVersionChoice = .canvas
    @State private var showFullScreen = false

    private var preview: UIImage {
        switch selected {
        case .original: original
        case .canvas: canvas
        case .revision(let id): revisions.first { $0.id == id }?.image ?? canvas
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Button {
                    showFullScreen = true
                } label: {
                    Image(uiImage: preview)
                        .resizable().scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(height: 210)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大选中图片")

                List {
                    versionRow(.original, image: original, title: "原图")
                    if canvas !== original {
                        versionRow(.canvas, image: canvas, title: "当前画布")
                    }
                    ForEach(revisions.indices, id: \.self) { index in
                        let entry = revisions[index]
                        versionRow(.revision(entry.id), image: entry.image, title: "第 \(index + 1) 版 · \(entry.operation)",
                                   detail: entry.instruction.isEmpty ? entry.replacement : entry.instruction)
                    }
                }
            }
            .navigationTitle("图片修改历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用此版本") {
                        onSelect(selected)
                        dismiss()
                    }
                }
            }
            .fullScreenCover(isPresented: $showFullScreen) {
                FullScreenImagePreview(originalImage: original, editedImage: preview)
            }
        }
        .onAppear {
            if canvas === original { selected = .original }
        }
    }

    private func versionRow(_ choice: ImageEditVersionChoice, image: UIImage, title: String, detail: String? = nil) -> some View {
        Button {
            selected = choice
        } label: {
            HStack(spacing: 12) {
                Image(uiImage: image)
                    .resizable().scaledToFill()
                    .frame(width: 82, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                if selected == choice { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected == choice ? .isSelected : [])
    }
}

// MARK: - Full-Screen Pinch-to-Zoom Preview Viewer

struct FullScreenImagePreview: View {
    let originalImage: UIImage
    let editedImage: UIImage

    @Environment(\.dismiss) private var dismiss
    @State private var showOriginal: Bool = false
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            Image(uiImage: showOriginal ? originalImage : editedImage)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let next = lastScale * value
                            scale = max(1.0, min(5.0, next))
                        }
                        .onEnded { _ in
                            lastScale = scale
                            if scale <= 1.02 {
                                withAnimation(.spring()) {
                                    scale = 1.0
                                    lastScale = 1.0
                                    offset = .zero
                                    lastOffset = .zero
                                }
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { value in
                            guard scale > 1.0 else { return }
                            offset = CGSize(
                                width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            lastOffset = offset
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring()) {
                        if scale > 1.2 {
                            scale = 1.0
                            lastScale = 1.0
                            offset = .zero
                            lastOffset = .zero
                        } else {
                            scale = 2.6
                            lastScale = 2.6
                        }
                    }
                }

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Label("关闭", systemImage: "xmark")
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }

                    Spacer()

                    Button {
                        showOriginal.toggle()
                    } label: {
                        Label(showOriginal ? "看改后" : "对比原图", systemImage: "eye")
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                Text("双指缩放（最高 5×）· 双击放大/还原")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.75))
                    .padding(.bottom, 20)
            }
        }
    }
}
