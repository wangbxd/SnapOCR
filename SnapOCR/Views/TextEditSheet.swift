import SwiftUI
import UIKit

struct TextEditSheet: View {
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
    @State private var showAISettings: Bool = false

    init(
        block: RecognizedTextBlock,
        aiStore: AIProviderStore,
        onApply: @escaping (String, TextReplacementStyle, ImageEditEngineMode) -> Void
    ) {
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

    var body: some View {
        NavigationStack {
            Form {
                Section("文字替换") {
                    LabeledContent("原文字") {
                        Text(block.originalText)
                            .foregroundStyle(.secondary)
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
                        Text("离线像素级背景融合 + 噪点匹配：自动保留原图反光与渐变，零费用、秒级出图。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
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
                                Text("\(activeProvider.displayName) 暂不支持直接修图，请点击下方按钮切换至「豆包（火山引擎）」或「ChatGPT」并填入 API Key。")
                                    .font(.caption)
                                    .foregroundStyle(Color.orange)
                            } else if !hasActiveAPIKey {
                                Text("尚未填写 \(activeProvider.displayName) 的 API Key，请先配置后再使用 AI 无痕精修。")
                                    .font(.caption)
                                    .foregroundStyle(Color.orange)
                            } else {
                                Text("已就绪，将调用 \(activeProvider.displayName) 进行云端局部重绘，适合复杂光影与真实拍照背景。")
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
                }

                if engineMode == .local {
                    Section("自然度与样式微调") {
                        Picker("对齐方式", selection: $alignment) {
                            ForEach(ReplacementTextAlignment.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)

                        VStack(alignment: .leading) {
                            HStack {
                                Text("自然柔和度（匹配拍照虚焦）")
                                Spacer()
                                Text("\(Int(blendSoftness * 100))%")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $blendSoftness, in: 0.0...1.0, step: 0.05)
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("字号缩放")
                                Spacer()
                                Text("\(Int(fontSizeScale * 100))%")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $fontSizeScale, in: 0.6...1.6, step: 0.05)
                        }

                        Picker("字体粗细", selection: $fontWeight) {
                            ForEach(ReplacementFontWeight.allCases) { weight in
                                Text(weight.rawValue).tag(weight)
                            }
                        }

                        Toggle("自定义文字颜色", isOn: $useCustomColor)
                        if useCustomColor {
                            ColorPicker("选择颜色", selection: $pickedColor, supportsOpacity: false)
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("水平微调")
                                Spacer()
                                Text(String(format: "%.0f%%", offsetX * 100))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $offsetX, in: -0.4...0.4, step: 0.02)
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("垂直微调")
                                Spacer()
                                Text(String(format: "%.0f%%", offsetY * 100))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $offsetY, in: -0.4...0.4, step: 0.02)
                        }
                    }
                }
            }
            .navigationTitle("原位改字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用修改") {
                        let style = TextReplacementStyle(
                            fontSizeScale: CGFloat(fontSizeScale),
                            fontWeight: fontWeight,
                            alignment: alignment,
                            customColor: useCustomColor ? UIColor(pickedColor) : nil,
                            offsetX: CGFloat(offsetX),
                            offsetY: CGFloat(offsetY),
                            blendSoftness: CGFloat(blendSoftness)
                        )
                        onApply(newText, style, engineMode)
                        dismiss()
                    }
                    .disabled(newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $showAISettings) {
                AISettingsView(store: aiStore)
            }
        }
    }
}
