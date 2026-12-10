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
    @State private var fontWeight: ReplacementFontWeight = .regular
    @State private var alignment: ReplacementTextAlignment = .left
    @State private var blendSoftness: Double = 0.45
    @State private var useCustomColor: Bool = false
    @State private var pickedColor: Color = .black
    @State private var offsetX: Double = 0.0
    @State private var offsetY: Double = 0.0

    @State private var previewImage: UIImage?
    @State private var isRenderingPreview: Bool = false
    @State private var showOriginalCompare: Bool = false
    @State private var previewTask: Task<Void, Never>?
    @State private var showAISettings: Bool = false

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
            alignment: alignment,
            customColor: useCustomColor ? UIColor(pickedColor) : nil,
            offsetX: CGFloat(offsetX),
            offsetY: CGFloat(offsetY),
            blendSoftness: CGFloat(blendSoftness)
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Top Live Real-Time Preview Canvas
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
                            Text("调整下方任意参数，上方画布会实时预览效果。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            aiEngineStatusCard
                        }
                    }

                    if engineMode == .local {
                        Section("实时微调") {
                            Picker("对齐方式", selection: $alignment) {
                                ForEach(ReplacementTextAlignment.allCases) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)

                            sliderRow(
                                title: "自然柔和度",
                                valueText: "\(Int(blendSoftness * 100))%",
                                value: $blendSoftness,
                                range: 0.0...1.0,
                                step: 0.05
                            )

                            sliderRow(
                                title: "字号缩放",
                                valueText: "\(Int(fontSizeScale * 100))%",
                                value: $fontSizeScale,
                                range: 0.6...1.6,
                                step: 0.05
                            )

                            Picker("字体粗细", selection: $fontWeight) {
                                ForEach(ReplacementFontWeight.allCases) { weight in
                                    Text(weight.rawValue).tag(weight)
                                }
                            }

                            Toggle("自定义文字颜色", isOn: $useCustomColor)
                            if useCustomColor {
                                ColorPicker("选择颜色", selection: $pickedColor, supportsOpacity: false)
                            }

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
            .onAppear {
                scheduleLivePreview()
            }
            .onChange(of: newText) { _ in scheduleLivePreview() }
            .onChange(of: engineMode) { _ in scheduleLivePreview() }
            .onChange(of: fontSizeScale) { _ in scheduleLivePreview() }
            .onChange(of: fontWeight) { _ in scheduleLivePreview() }
            .onChange(of: alignment) { _ in scheduleLivePreview() }
            .onChange(of: blendSoftness) { _ in scheduleLivePreview() }
            .onChange(of: useCustomColor) { _ in scheduleLivePreview() }
            .onChange(of: pickedColor) { _ in scheduleLivePreview() }
            .onChange(of: offsetX) { _ in scheduleLivePreview() }
            .onChange(of: offsetY) { _ in scheduleLivePreview() }
            .onDisappear {
                previewTask?.cancel()
            }
        }
    }

    // MARK: - Live Preview Canvas

    private var livePreviewCanvas: some View {
        ZStack {
            let displayImage = showOriginalCompare ? sourceImage : (previewImage ?? sourceImage)
            Image(uiImage: displayImage)
                .resizable()
                .scaledToFit()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

            VStack {
                HStack {
                    Text(showOriginalCompare ? "原图对比" : (engineMode == .local ? "实时预览" : "AI 精修需点击应用后生成"))
                        .font(.caption2)
                        .fontWeight(.medium)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())

                    Spacer()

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
                Text("\(activeProvider.displayName) 暂不支持直接修图，请点击下方按钮切换至「豆包（火山引擎）」或「ChatGPT」。")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            } else if !hasActiveAPIKey {
                Text("尚未填写 \(activeProvider.displayName) 的 API Key，请先配置后再使用。")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            } else {
                Text("已就绪，点击右上角「应用保存」将调用 \(activeProvider.displayName) 进行云端局部重绘。")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }

            Button {
                showAISettings = true
            } label: {
                Label("配置 / 切换 AI 服务商", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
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
            // 100ms debounce so slider drags stay silky smooth
            try? await Task.sleep(nanoseconds: 100_000_000)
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
