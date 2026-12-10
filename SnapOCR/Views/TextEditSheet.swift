import SwiftUI
import UIKit

struct TextEditSheet: View {
    let sourceImage: UIImage
    let block: RecognizedTextBlock
    @ObservedObject var aiStore: AIProviderStore
    let onApply: (String, TextReplacementStyle, ImageEditEngineMode) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var newText: String
    @State private var engineMode: ImageEditEngineMode = .local
    @State private var fontSizeScale: Double = 1.0
    @State private var fontWeight: ReplacementFontWeight = .semibold
    @State private var fontFamily: ReplacementFontFamily = .system
    @State private var alignment: ReplacementTextAlignment = .center
    @State private var letterSpacing: Double = 0.0
    @State private var rotationDegrees: Double = 0.0
    @State private var blendSoftness: Double = 0.35
    @State private var textOpacity: Double = 0.94
    @State private var useCustomColor: Bool = false
    @State private var pickedColor: Color = .white
    @State private var strokeEnabled: Bool = false
    @State private var strokeColor: Color = .black
    @State private var strokeWidth: Double = 2.0
    @State private var shadowEnabled: Bool = false
    @State private var offsetX: Double = 0.0
    @State private var offsetY: Double = 0.0

    @State private var previewImage: UIImage?
    @State private var isRenderingPreview: Bool = false
    @State private var showOriginalCompare: Bool = false
    @State private var zoomToTarget: Bool = true
    @State private var previewTask: Task<Void, Never>?
    @State private var showAISettings: Bool = false
    @State private var showAPIKeyGuide: Bool = false

    init(
        sourceImage: UIImage,
        block: RecognizedTextBlock,
        aiStore: AIProviderStore,
        onApply: @escaping (String, TextReplacementStyle, ImageEditEngineMode) -> Void
    ) {
        self.sourceImage = sourceImage
        self.block = block
        self.aiStore = aiStore
        self.onApply = onApply
        _newText = State(initialValue: block.currentText)
    }

    private var activeProvider: AIProviderKind {
        aiStore.selectedProvider
    }

    private var hasActiveAPIKey: Bool {
        !aiStore.apiKey(for: activeProvider).isEmpty
    }

    private var currentStyle: TextReplacementStyle {
        TextReplacementStyle(
            fontSizeScale: CGFloat(fontSizeScale),
            fontWeight: fontWeight,
            fontFamily: fontFamily,
            alignment: alignment,
            letterSpacing: CGFloat(letterSpacing),
            rotationDegrees: CGFloat(rotationDegrees),
            customColor: useCustomColor ? UIColor(pickedColor) : nil,
            strokeEnabled: strokeEnabled,
            strokeColor: UIColor(strokeColor),
            strokeWidth: CGFloat(strokeWidth),
            shadowEnabled: shadowEnabled,
            offsetX: CGFloat(offsetX),
            offsetY: CGFloat(offsetY),
            blendSoftness: CGFloat(blendSoftness),
            textOpacity: CGFloat(textOpacity)
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Top Live Real-Time Preview Canvas (supports Zoomed Close-Up vs Full View)
                livePreviewCanvas
                    .frame(height: 250)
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
                    }

                    Section("修图方式") {
                        Picker("修图引擎", selection: $engineMode) {
                            ForEach(ImageEditEngineMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        if engineMode == .local {
                            Text("适合快速调整与实时微调；复杂曲面/艺术字包装可切换「AI 无痕精修」获得最佳融合效果。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            aiEngineStatusCard
                        }
                    }

                    if engineMode == .local {
                        Section("字体与排版") {
                            Picker("字体风格", selection: $fontFamily) {
                                ForEach(ReplacementFontFamily.allCases) { family in
                                    Text(family.rawValue).tag(family)
                                }
                            }
                            .pickerStyle(.segmented)

                            Picker("字体粗细", selection: $fontWeight) {
                                ForEach(ReplacementFontWeight.allCases) { weight in
                                    Text(weight.rawValue).tag(weight)
                                }
                            }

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
                        }

                        Section("角度与位置微调") {
                            sliderRow(
                                title: "倾斜角度微调",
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

                        Section("颜色、描边与自然融合") {
                            Toggle("自定义文字颜色", isOn: $useCustomColor)
                            if useCustomColor {
                                ColorPicker("文字颜色", selection: $pickedColor, supportsOpacity: false)
                            }

                            Toggle("文字描边（适配包装 / 海报）", isOn: $strokeEnabled)
                            if strokeEnabled {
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
                    Button("应用保存") {
                        previewTask?.cancel()
                        onApply(newText, currentStyle, engineMode)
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
            .onAppear {
                scheduleLivePreview()
            }
            .onChange(of: newText) { _ in scheduleLivePreview() }
            .onChange(of: engineMode) { _ in scheduleLivePreview() }
            .onChange(of: fontSizeScale) { _ in scheduleLivePreview() }
            .onChange(of: fontWeight) { _ in scheduleLivePreview() }
            .onChange(of: fontFamily) { _ in scheduleLivePreview() }
            .onChange(of: alignment) { _ in scheduleLivePreview() }
            .onChange(of: letterSpacing) { _ in scheduleLivePreview() }
            .onChange(of: rotationDegrees) { _ in scheduleLivePreview() }
            .onChange(of: blendSoftness) { _ in scheduleLivePreview() }
            .onChange(of: textOpacity) { _ in scheduleLivePreview() }
            .onChange(of: useCustomColor) { _ in scheduleLivePreview() }
            .onChange(of: pickedColor) { _ in scheduleLivePreview() }
            .onChange(of: strokeEnabled) { _ in scheduleLivePreview() }
            .onChange(of: strokeColor) { _ in scheduleLivePreview() }
            .onChange(of: strokeWidth) { _ in scheduleLivePreview() }
            .onChange(of: shadowEnabled) { _ in scheduleLivePreview() }
            .onChange(of: offsetX) { _ in scheduleLivePreview() }
            .onChange(of: offsetY) { _ in scheduleLivePreview() }
            .onDisappear {
                previewTask?.cancel()
            }
        }
    }

    // MARK: - Live Preview Canvas (Close-Up Zoom + Before/After Toggle)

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

            VStack {
                HStack(spacing: 8) {
                    Text(showOriginalCompare ? "原图对比" : (engineMode == .local ? "实时预览" : "AI 精修"))
                        .font(.caption2)
                        .fontWeight(.medium)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())

                    Spacer()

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

                    if engineMode == .local {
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
                Text("已就绪，点击右上角「应用保存」将调用 \(activeProvider.displayName) 进行云端无痕局部重绘。")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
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

    // MARK: - Debounced Live Rendering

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
