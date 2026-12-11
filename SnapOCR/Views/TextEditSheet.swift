import SwiftUI
import UIKit

struct TextEditSheet: View {
    let sourceImage: UIImage
    let block: RecognizedTextBlock
    @ObservedObject var aiStore: AIProviderStore
    let onApply: (String, TextReplacementStyle, ImageEditEngineMode, Bool, AIProviderKind?, AIProviderConfig) -> Void
    let preferences: PersonalEditPreferences?

    @Environment(\.dismiss) private var dismiss

    @State private var newText: String
    @State private var engineMode: ImageEditEngineMode = .local
    @State private var analyzeStyle = false
    @State private var fallbackProvider: AIProviderKind?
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

    init(
        sourceImage: UIImage,
        block: RecognizedTextBlock,
        aiStore: AIProviderStore,
        initialText: String? = nil,
        preferences: PersonalEditPreferences? = nil,
        onApply: @escaping (String, TextReplacementStyle, ImageEditEngineMode, Bool, AIProviderKind?, AIProviderConfig) -> Void
    ) {
        self.sourceImage = sourceImage
        self.block = block
        self.aiStore = aiStore
        self.preferences = preferences
        self.onApply = onApply
        _newText = State(initialValue: initialText ?? block.currentText)
        if let preferences {
            _fontFamily = State(initialValue: preferences.font.flatMap(ReplacementFontFamily.init(rawValue:)) ?? .system)
            _analyzeStyle = State(initialValue: preferences.analyzeStyle ?? false)
            _autoMatchStyle = State(initialValue: preferences.autoMatchStyle ?? true)
            if initialText == nil && preferences.preferAI == true && !aiStore.apiKey(for: preferences.provider ?? aiStore.selectedProvider).isEmpty {
                _engineMode = State(initialValue: .ai)
            }
        }
    }

    private var activeProvider: AIProviderKind {
        preferences?.provider ?? aiStore.selectedProvider
    }

    private var activeEditConfig: AIProviderConfig {
        var config = aiStore.config(for: activeProvider)
        if let model = preferences?.model, !model.isEmpty { config.imageEditModel = model }
        return config
    }

    private var hasActiveAPIKey: Bool {
        !aiStore.apiKey(for: activeProvider).isEmpty
    }

    private var fallbackOptions: [AIProviderKind] {
        AIProviderKind.allCases.filter {
            $0 != activeProvider && $0.supportsImageEditing && !aiStore.apiKey(for: $0).isEmpty
        }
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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Top Live Real-Time Preview Canvas (Tap to Full-Screen Pinch Zoom!)
                livePreviewCanvas
                    .frame(height: 245)
                    .background(Color(.systemGroupedBackground))

                Divider()

                // Bottom Interactive Controls
                Form {
                    Section("文字替换") {
                        LabeledContent("原文字") {
                            Text(block.originalText)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        TextField("输入要替换的新文字", text: $newText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        if engineMode == .local && !block.charBoxes.isEmpty {
                            Toggle("仅替换改动的字（保留未改动原图字体）", isOn: $onlyReplaceChangedPart)
                                .font(.subheadline)
                        }
                    }

                    Section("修图方式") {
                        Picker("修图引擎", selection: $engineMode) {
                            ForEach(ImageEditEngineMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        if engineMode == .local {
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
            .navigationTitle("原位改字（实时预览）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        previewTask?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("预览结果") {
                        previewTask?.cancel()
                        let backup = fallbackProvider.flatMap { fallbackOptions.contains($0) ? $0 : nil }
                        onApply(newText, currentStyle, engineMode, analyzeStyle, backup, activeEditConfig)
                        dismiss()
                    }
                    .disabled(newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $showAISettings) {
                AISettingsView(store: aiStore)
            }
            .sheet(isPresented: $showAPIKeyGuide) {
                APIKeyGuideView(initialProvider: activeProvider)
            }
            .fullScreenCover(isPresented: $showFullScreenPreview) {
                FullScreenImagePreview(
                    originalImage: sourceImage,
                    editedImage: previewImage ?? sourceImage
                )
            }
            .onChange(of: newText) { _ in triggerUserEditPreview() }
            .onChange(of: autoMatchStyle) { _ in triggerUserEditPreview() }
            .onChange(of: engineMode) { _ in if hasUserEdited { scheduleLivePreview() } }
            .onChange(of: onlyReplaceChangedPart) { _ in triggerUserEditPreview() }
            .onChange(of: fontSizeScale) { _ in triggerUserEditPreview() }
            .onChange(of: fontWeight) { _ in triggerUserEditPreview() }
            .onChange(of: fontFamily) { _ in triggerUserEditPreview() }
            .onChange(of: alignment) { _ in triggerUserEditPreview() }
            .onChange(of: letterSpacing) { _ in triggerUserEditPreview() }
            .onChange(of: rotationDegrees) { _ in triggerUserEditPreview() }
            .onChange(of: italicSkew) { _ in triggerUserEditPreview() }
            .onChange(of: blendSoftness) { _ in triggerUserEditPreview() }
            .onChange(of: textOpacity) { _ in triggerUserEditPreview() }
            .onChange(of: useCustomColor) { _ in triggerUserEditPreview() }
            .onChange(of: pickedColor) { _ in triggerUserEditPreview() }
            .onChange(of: gradientEnabled) { _ in triggerUserEditPreview() }
            .onChange(of: gradientEndColor) { _ in triggerUserEditPreview() }
            .onChange(of: strokeEnabled) { _ in triggerUserEditPreview() }
            .onChange(of: strokeColor) { _ in triggerUserEditPreview() }
            .onChange(of: strokeWidth) { _ in triggerUserEditPreview() }
            .onChange(of: shadowEnabled) { _ in triggerUserEditPreview() }
            .onChange(of: neonGlowEnabled) { _ in triggerUserEditPreview() }
            .onChange(of: offsetX) { _ in triggerUserEditPreview() }
            .onChange(of: offsetY) { _ in triggerUserEditPreview() }
            .onDisappear {
                previewTask?.cancel()
            }
        }
    }

    // MARK: - Live Preview Canvas (Tap to Full-Screen Zoom + Close-Up + Before/After)

    private var livePreviewCanvas: some View {
        ZStack {
            let fullImage = showOriginalCompare ? sourceImage : (previewImage ?? sourceImage)
            let displayImage = zoomToTarget ? croppedTargetPreview(from: fullImage) : fullImage

            Image(uiImage: displayImage)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .onTapGesture {
                    showFullScreenPreview = true
                }

            VStack {
                HStack(spacing: 8) {
                    Text(showOriginalCompare ? "原图对比" : (hasUserEdited ? "实时预览" : "原图（点图全屏）"))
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

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            zoomToTarget.toggle()
                        }
                    } label: {
                        Label(zoomToTarget ? "看全图" : "局部放大", systemImage: zoomToTarget ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
                            .font(.caption2)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)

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

    private var aiEngineStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(activeProvider.supportsImageEditing && hasActiveAPIKey ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("当前服务商：\(activeProvider.displayName)")
                    .font(.subheadline)
                    .fontWeight(.medium)
            }

            if !activeProvider.supportsImageEditing {
                Text("\(activeProvider.displayName) 暂不支持直接修图，请切换至「豆包（火山引擎）」或「ChatGPT」。")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            } else if !hasActiveAPIKey {
                Text("尚未填写 \(activeProvider.displayName) 的 API Key，请先配置后再使用。")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            } else {
                Text("点击「预览结果」会调用 \(activeProvider.displayName) 重绘局部图。")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }

            Toggle("视觉风格诊断（额外调用模型）", isOn: $analyzeStyle)
                .disabled(!activeProvider.supportsImageEditing || !hasActiveAPIKey)
            Text("应用前核对重绘文字，最多调用两次图像模型。")
                .font(.caption)
                .foregroundStyle(Color.secondary)

            if !fallbackOptions.isEmpty && activeProvider.supportsImageEditing && hasActiveAPIKey {
                Picker("重试时使用", selection: $fallbackProvider) {
                    Text("当前服务商").tag(nil as AIProviderKind?)
                    ForEach(fallbackOptions) { provider in
                        Text(provider.displayName).tag(Optional(provider))
                    }
                }
                if let fallbackProvider, fallbackOptions.contains(fallbackProvider) {
                    Text("首次重绘失败或核验未通过时，局部图会发送至 \(fallbackProvider.displayName)。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    showAISettings = true
                } label: {
                    Label("配置 / 切换 AI", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    showAPIKeyGuide = true
                } label: {
                    Label("获取教程", systemImage: "play.rectangle")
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

        previewTask = Task {
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                isRenderingPreview = true
            }

            let editor = LocalImageTextEditor()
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
